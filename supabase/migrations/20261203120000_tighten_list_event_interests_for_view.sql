-- Tighten public.list_event_interests_for_view (security review lalo-ec0.7, 3 Dec 2026).
-- Closes ONLY the extra exposure the review found versus fix8; signature and grants are unchanged.
--   1. Public (not-named-viewer) branch returned every interest row with its per-row
--      visibility_mode, created_at and updated_at. It now returns one blank count-only row per
--      interest (no identity, no mode, no timing) so the client's count still works.
--   2. A proxy-only link (event_attendees.added_by_attendee_profile_id) no longer opens
--      named-viewer access to interest rows. Direct attendance, host, shared, approved-access,
--      own-interest and a matching access code still do.
--   3. v_can_view_named is coalesced to false. With a NULL events.access_code and a non-matching
--      code the OR chain evaluated to NULL, so both IF guards were skipped and the function fell
--      through to the named-row branch, bypassing item 1 for the common client call that always
--      sends the event slug as p_access_code.
-- Independent of Fix B and the other definer fixes. Rollback restores the d3c23a61 body.
CREATE OR REPLACE FUNCTION public.list_event_interests_for_view(p_event_id uuid, p_access_code text DEFAULT NULL::text, p_session_token text DEFAULT NULL::text)
 RETURNS SETOF event_interests
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v_visibility TEXT;
    v_event_access_code TEXT;
    v_private_slug TEXT;
    v_guest_profile_id UUID := NULL;
    v_has_profile_approved_access BOOLEAN := false;
    v_can_view_named BOOLEAN := false;
    v_is_shared BOOLEAN := false;
    v_is_attendee BOOLEAN := false;
    v_is_host BOOLEAN := false;
    v_owns_interest BOOLEAN := false;
BEGIN
    SELECT
        COALESCE(e.visibility, CASE WHEN e.is_public THEN 'public' ELSE 'private' END),
        e.access_code,
        COALESCE(nullif(trim(e.private_slug), ''), nullif(trim(e.join_code), ''))
    INTO
        v_visibility,
        v_event_access_code,
        v_private_slug
    FROM public.events e
    WHERE e.id = p_event_id;

    IF v_visibility IS NULL THEN
        RETURN;
    END IF;

    v_is_host := auth.uid() IS NOT NULL AND public.is_event_host(p_event_id, auth.uid());

    IF nullif(trim(coalesce(p_session_token, '')), '') IS NOT NULL THEN
        SELECT s.attendee_profile_id
        INTO v_guest_profile_id
        FROM public.attendee_sessions s
        JOIN public.attendee_profiles ap ON ap.id = s.attendee_profile_id
        WHERE s.token = trim(p_session_token)
          AND s.expires_at > now()
          AND ap.user_id IS NULL
          AND ap.lalo_user_id IS NULL
          AND ap.whatsapp_verified_at IS NULL
        LIMIT 1;
    END IF;

    v_is_shared := auth.uid() IS NOT NULL AND public.is_event_shared_with_user_active(p_event_id, auth.uid());

    v_is_attendee := EXISTS (
        SELECT 1
        FROM public.event_attendees ea
        LEFT JOIN public.attendee_profiles ap ON ap.id = ea.attendee_profile_id
        WHERE ea.event_id = p_event_id
          AND ea.status IN ('confirmed', 'waitlist', 'pending_approval')
          AND (
              (auth.uid() IS NOT NULL AND (ea.user_id = auth.uid() OR ap.user_id = auth.uid()))
              OR (v_guest_profile_id IS NOT NULL AND ea.attendee_profile_id = v_guest_profile_id)
          )
    );

    v_has_profile_approved_access := v_guest_profile_id IS NOT NULL AND EXISTS (
        SELECT 1
        FROM public.event_access_requests ear
        WHERE ear.event_id = p_event_id
          AND ear.status = 'approved'
          AND ear.requester_attendee_profile_id = v_guest_profile_id
    );

    v_owns_interest := EXISTS (
        SELECT 1
        FROM public.event_interests ei
        WHERE ei.event_id = p_event_id
          AND ((auth.uid() IS NOT NULL AND ei.user_id = auth.uid())
            OR (v_guest_profile_id IS NOT NULL AND ei.attendee_profile_id = v_guest_profile_id))
    );

    v_can_view_named := coalesce(
        v_is_host
        OR v_is_shared
        OR v_is_attendee
        OR v_has_profile_approved_access
        OR v_owns_interest
        OR (
            nullif(trim(coalesce(p_access_code, '')), '') IS NOT NULL
            AND (p_access_code = v_event_access_code OR p_access_code = coalesce(v_private_slug, ''))
        ),
        false
    );

    IF v_visibility = 'public' AND NOT v_can_view_named THEN
        -- Count-only: one blank row per interest, so the row count is the only thing disclosed.
        RETURN QUERY
        SELECT (jsonb_populate_record(NULL::public.event_interests, jsonb_build_object(
            'event_id', p_event_id, 'guest_name', '', 'visibility_mode', 'count_only'
        ))).*
        FROM public.event_interests ei
        WHERE ei.event_id = p_event_id
        ORDER BY ei.created_at ASC;
        RETURN;
    END IF;

    IF NOT v_can_view_named THEN
        RETURN;
    END IF;

    RETURN QUERY
    SELECT (CASE
        WHEN v_is_host
          OR (auth.uid() IS NOT NULL AND (ei.user_id = auth.uid() OR EXISTS (
              SELECT 1 FROM public.attendee_profiles ap
              WHERE ap.id = ei.attendee_profile_id AND ap.user_id = auth.uid()
          )))
          OR (v_guest_profile_id IS NOT NULL AND ei.attendee_profile_id = v_guest_profile_id)
        THEN ei
        WHEN auth.uid() IS NOT NULL AND ei.visibility_mode = 'named' THEN jsonb_populate_record(NULL::public.event_interests, to_jsonb(ei) || jsonb_build_object(
            'id', NULL, 'user_id', NULL, 'attendee_profile_id', NULL, 'guest_email', NULL,
            'whatsapp_number', NULL, 'resolved_user_id', NULL
        ))
        ELSE jsonb_populate_record(NULL::public.event_interests, to_jsonb(ei) || jsonb_build_object(
            'id', NULL, 'user_id', NULL, 'attendee_profile_id', NULL, 'guest_email', NULL,
            'whatsapp_number', NULL, 'resolved_user_id', NULL, 'guest_name', ''
        ))
    END).*
    FROM public.event_interests ei
    WHERE ei.event_id = p_event_id
    ORDER BY ei.created_at ASC;
END;
$function$;

REVOKE ALL ON FUNCTION public.list_event_interests_for_view(uuid, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.list_event_interests_for_view(uuid, text, text) TO anon, authenticated, service_role;
