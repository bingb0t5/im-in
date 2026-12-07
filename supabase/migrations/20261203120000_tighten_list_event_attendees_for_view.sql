-- Close the extra exposure in list_event_attendees_for_view found in the 3 Dec review:
-- (1) a guest's added_by_attendee_profile_id no longer opens the event attendee list on its own;
-- (2) the access gate fails closed when a nullable access-code comparison is NULL.
-- Same signature and grants as 20261129120000.
CREATE OR REPLACE FUNCTION public.list_event_attendees_for_view(p_event_id uuid, p_access_code text DEFAULT NULL::text, p_session_token text DEFAULT NULL::text)
 RETURNS SETOF event_attendees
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
    v_has_access_secret BOOLEAN := false;
    v_can_view BOOLEAN := false;
    v_is_shared BOOLEAN := false;
    v_is_attendee BOOLEAN := false;
    v_is_host BOOLEAN := false;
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

    v_is_host := auth.uid() IS NOT NULL AND public.is_event_host(p_event_id, auth.uid());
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

    v_has_access_secret := coalesce(
        nullif(trim(coalesce(p_access_code, '')), '') IS NOT NULL
        AND (
            p_access_code = v_event_access_code
            OR p_access_code = coalesce(v_private_slug, '')
        ),
        false
    );

    v_can_view := v_visibility = 'public'
        OR v_is_host
        OR v_is_shared
        OR v_is_attendee
        OR v_has_profile_approved_access
        OR v_has_access_secret;

    IF NOT coalesce(v_can_view, false) THEN
        RETURN;
    END IF;

    -- The event-level gate opens only for a guest's own attendee row; proxy rows a guest added
    -- stay visible to that guest through the row-level projection below once the gate is open.
    -- Hosts see all attendees; callers see only their own rows (and proxies they added);
    -- anonymous/guest callers receive count-only projections (no names, emails, or IDs) for others.
    RETURN QUERY
    SELECT (CASE
        WHEN v_is_host
          OR (auth.uid() IS NOT NULL AND (ea.user_id = auth.uid() OR EXISTS (
              SELECT 1 FROM public.attendee_profiles ap
              WHERE ap.id = ea.attendee_profile_id AND ap.user_id = auth.uid()
          )))
          OR (v_guest_profile_id IS NOT NULL AND (ea.attendee_profile_id = v_guest_profile_id OR ea.added_by_attendee_profile_id = v_guest_profile_id))
        THEN ea
        WHEN auth.uid() IS NOT NULL AND (v_is_shared OR v_is_attendee OR v_has_access_secret)
        THEN jsonb_populate_record(NULL::public.event_attendees, to_jsonb(ea) || jsonb_build_object(
            'id', NULL, 'user_id', NULL, 'attendee_profile_id', NULL, 'guest_email', NULL,
            'whatsapp_number', NULL, 'resolved_user_id', NULL, 'added_by_attendee_profile_id', NULL
        ))
        ELSE jsonb_populate_record(NULL::public.event_attendees, to_jsonb(ea) || jsonb_build_object(
            'id', NULL, 'user_id', NULL, 'attendee_profile_id', NULL, 'guest_name', '',
            'guest_email', NULL, 'whatsapp_number', NULL, 'resolved_user_id', NULL,
            'added_by_type', NULL, 'added_by_attendee_profile_id', NULL
        ))
    END).*
    FROM public.event_attendees ea
    WHERE ea.event_id = p_event_id
      AND ea.status <> 'cancelled'
    ORDER BY ea.joined_at ASC;
END;
$function$;

REVOKE ALL ON FUNCTION public.list_event_attendees_for_view(uuid, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.list_event_attendees_for_view(uuid, text, text) TO anon, authenticated, service_role;
