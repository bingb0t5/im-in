-- Guest data access hardening: bound guest actions to sessions and limit public RPC fields.

-- public.get_event_for_view(p_slug text, p_access_code text, p_session_token text)
-- owner=postgres acl={=X/postgres,postgres=X/postgres,anon=X/postgres,authenticated=X/postgres,service_role=X/postgres}
CREATE OR REPLACE FUNCTION public.get_event_for_view(p_slug text, p_access_code text DEFAULT NULL::text, p_session_token text DEFAULT NULL::text)
 RETURNS TABLE(id uuid, slug text, public_slug text, private_slug text, join_code text, title text, description text, public_summary text, location_text text, public_location_text text, google_maps_url text, starts_at timestamp with time zone, timezone text, duration_minutes integer, ends_at timestamp with time zone, capacity integer, host_user_id uuid, host_name text, host_contact_text text, show_host_publicly boolean, access_code text, visibility text, allow_waitlist boolean, require_host_approval_for_join boolean, require_guest_email_for_join boolean, participation_mode text, interest_visibility text, origin_type text, source_attribution_label text, source_url text, source_last_checked_at timestamp with time zone, trust_badge text, external_contact_mode text, external_contact_value text, is_public boolean, public_discovery_enabled boolean, moderation_status text, moderation_risk_level text, moderation_action text, moderation_confidence numeric, moderation_reasons text[], moderation_input_hash text, moderated_at timestamp with time zone, moderation_archived_at timestamp with time zone, moderation_override text, status text, created_at timestamp with time zone, updated_at timestamp with time zone, can_view_full_details boolean, activity_type text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v_event public.events%ROWTYPE;
    v_requested_slug TEXT := trim(coalesce(p_slug, ''));
    v_private_slug TEXT;
    v_visibility TEXT;
    v_is_host BOOLEAN := false;
    v_has_access_code BOOLEAN := false;
    v_is_shared BOOLEAN := false;
    v_is_attendee BOOLEAN := false;
    v_is_private_slug BOOLEAN := false;
    v_has_legacy_private_token BOOLEAN := false;
    v_guest_profile_id UUID := NULL;
    v_has_profile_approved_access BOOLEAN := false;
    v_can_view_full BOOLEAN := false;
BEGIN
    SELECT *
    INTO v_event
    FROM public.events e
    WHERE e.slug = v_requested_slug
       OR e.public_slug = v_requested_slug
       OR e.private_slug = v_requested_slug
       OR e.legacy_slug = v_requested_slug
    LIMIT 1;

    IF NOT FOUND THEN
        RETURN;
    END IF;

    IF nullif(trim(coalesce(p_session_token, '')), '') IS NOT NULL THEN
        SELECT s.attendee_profile_id
        INTO v_guest_profile_id
        FROM public.attendee_sessions s
        WHERE s.token = trim(p_session_token)
          AND s.expires_at > now()
        LIMIT 1;
    END IF;

    v_private_slug := COALESCE(nullif(trim(v_event.private_slug), ''), nullif(trim(v_event.join_code), ''));
    v_is_private_slug := v_private_slug IS NOT NULL AND v_requested_slug = v_private_slug;
    v_has_legacy_private_token := nullif(trim(coalesce(p_access_code, '')), '') IS NOT NULL
        AND p_access_code = v_private_slug;
    v_visibility := COALESCE(v_event.visibility, CASE WHEN v_event.is_public THEN 'public' ELSE 'private' END);
    v_is_host := auth.uid() IS NOT NULL AND public.is_event_host(v_event.id, auth.uid());
    v_has_access_code := nullif(trim(coalesce(p_access_code, '')), '') IS NOT NULL
        AND p_access_code = v_event.access_code;
    v_is_shared := auth.uid() IS NOT NULL AND public.is_event_shared_with_user_active(v_event.id, auth.uid());
    v_is_attendee := EXISTS (
        SELECT 1
        FROM public.event_attendees ea
        LEFT JOIN public.attendee_profiles ap ON ap.id = ea.attendee_profile_id
        WHERE ea.event_id = v_event.id
          AND ea.status IN ('confirmed', 'waitlist', 'pending_approval')
          AND (
              (auth.uid() IS NOT NULL AND (ea.user_id = auth.uid() OR ap.user_id = auth.uid()))
              OR (v_guest_profile_id IS NOT NULL AND ea.attendee_profile_id = v_guest_profile_id)
          )
    );
    v_has_profile_approved_access := v_guest_profile_id IS NOT NULL AND EXISTS (
        SELECT 1
        FROM public.event_access_requests ear
        WHERE ear.event_id = v_event.id
          AND ear.status = 'approved'
          AND ear.requester_attendee_profile_id = v_guest_profile_id
    );

    v_can_view_full := (
        v_visibility = 'public'
        OR v_is_host
        OR v_is_shared
        OR v_is_attendee
        OR v_has_profile_approved_access
        OR v_is_private_slug
        OR v_has_legacy_private_token
        OR v_has_access_code
    );

    IF v_can_view_full
       AND auth.uid() IS NOT NULL
       AND NOT v_is_host
       AND (v_is_private_slug OR v_has_legacy_private_token) THEN
        BEGIN
            PERFORM public.mark_event_shared_with_me(v_event.id, 'link');
        EXCEPTION
            WHEN OTHERS THEN
                NULL;
        END;

        BEGIN
            PERFORM public.record_event_private_view(v_event.id, auth.uid());
        EXCEPTION
            WHEN OTHERS THEN
                NULL;
        END;
    END IF;

    RETURN QUERY
    SELECT
        coalesce(v_event.id, NULL),
        coalesce(v_event.public_slug, v_event.slug),
        coalesce(v_event.public_slug, v_event.slug),
        CASE WHEN v_is_host THEN v_event.private_slug END,
        CASE WHEN v_is_host THEN v_event.join_code END,
        v_event.title,
        CASE
            WHEN v_visibility = 'semi_public' AND NOT v_can_view_full THEN NULL
            ELSE v_event.description
        END,
        v_event.public_summary,
        CASE
            WHEN v_visibility = 'semi_public' AND NOT v_can_view_full THEN NULL
            ELSE v_event.location_text
        END,
        v_event.public_location_text,
        CASE
            WHEN v_visibility = 'semi_public' AND NOT v_can_view_full THEN NULL
            ELSE v_event.google_maps_url
        END,
        v_event.starts_at,
        v_event.timezone,
        v_event.duration_minutes,
        v_event.ends_at,
        v_event.capacity,
        CASE WHEN v_is_host THEN v_event.host_user_id END,
        CASE
            WHEN v_visibility = 'semi_public' AND NOT v_can_view_full AND NOT coalesce(v_event.show_host_publicly, false) THEN NULL
            ELSE v_event.host_name
        END,
        CASE WHEN v_is_host THEN v_event.host_contact_text END,
        v_event.show_host_publicly,
        CASE WHEN v_is_host THEN v_event.access_code END,
        v_event.visibility,
        v_event.allow_waitlist,
        coalesce(v_event.require_host_approval_for_join, false),
        coalesce(v_event.require_guest_email_for_join, false),
        coalesce(v_event.participation_mode, 'rsvp'),
        coalesce(v_event.interest_visibility, 'count_only'),
        coalesce(v_event.origin_type, 'host_created'),
        v_event.source_attribution_label,
        v_event.source_url,
        v_event.source_last_checked_at,
        v_event.trust_badge,
        CASE WHEN v_is_host THEN v_event.external_contact_mode END,
        CASE WHEN v_is_host THEN v_event.external_contact_value END,
        v_event.is_public,
        v_event.public_discovery_enabled,
        CASE
            WHEN v_is_host THEN v_event.moderation_status
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderation_risk_level
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderation_action
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderation_confidence
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderation_reasons
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderation_input_hash
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderated_at
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderation_archived_at
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderation_override
            ELSE NULL
        END,
        v_event.status,
        v_event.created_at,
        v_event.updated_at,
        v_can_view_full,
        coalesce(v_event.activity_type, 'kids');
END;
$function$;


-- public.list_event_attendees_for_view(p_event_id uuid, p_access_code text, p_session_token text)
-- owner=postgres acl={=X/postgres,postgres=X/postgres,anon=X/postgres,authenticated=X/postgres,service_role=X/postgres}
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
        WHERE s.token = trim(p_session_token)
          AND s.expires_at > now()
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

    v_can_view := v_visibility = 'public'
        OR (auth.uid() IS NOT NULL AND public.is_event_host(p_event_id, auth.uid()))
        OR v_is_shared
        OR v_is_attendee
        OR v_has_profile_approved_access
        OR (
            nullif(trim(coalesce(p_access_code, '')), '') IS NOT NULL
            AND (
                p_access_code = v_event_access_code
                OR p_access_code = coalesce(v_private_slug, '')
            )
        );

    IF NOT v_can_view THEN
        RETURN;
    END IF;

    RETURN QUERY
    SELECT (CASE
        WHEN v_is_host
          OR (auth.uid() IS NOT NULL AND (ea.user_id = auth.uid() OR EXISTS (
              SELECT 1 FROM public.attendee_profiles ap
              WHERE ap.id = ea.attendee_profile_id AND ap.user_id = auth.uid()
          )))
          OR (v_guest_profile_id IS NOT NULL AND (ea.attendee_profile_id = v_guest_profile_id OR ea.added_by_attendee_profile_id = v_guest_profile_id))
        THEN ea
        ELSE jsonb_populate_record(NULL::public.event_attendees, to_jsonb(ea) || jsonb_build_object(
            'id', NULL, 'user_id', NULL, 'attendee_profile_id', NULL, 'guest_email', NULL,
            'whatsapp_number', NULL, 'resolved_user_id', NULL, 'added_by_attendee_profile_id', NULL
        ))
    END).*
    FROM public.event_attendees ea
    WHERE ea.event_id = p_event_id
      AND ea.status <> 'cancelled'
    ORDER BY ea.joined_at ASC;
END;
$function$;


-- public.list_event_gallery_for_view(p_slug text, p_access_code text, p_session_token text)
-- owner=postgres acl={=X/postgres,postgres=X/postgres,anon=X/postgres,authenticated=X/postgres,service_role=X/postgres}
CREATE OR REPLACE FUNCTION public.list_event_gallery_for_view(p_slug text, p_access_code text DEFAULT NULL::text, p_session_token text DEFAULT NULL::text)
 RETURNS TABLE(id uuid, event_id uuid, storage_bucket text, storage_path text, original_file_name text, content_type text, file_size_bytes integer, width integer, height integer, sort_order integer, public_visibility_status text, public_moderation_reasons text[], public_moderation_confidence numeric, public_moderated_at timestamp with time zone, public_hidden_at timestamp with time zone, public_hidden_reason text, review_requested_at timestamp with time zone, report_count integer, is_public_preview_visible boolean, can_report boolean, created_at timestamp with time zone, updated_at timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v_event RECORD;
    v_visibility TEXT;
    v_gallery_visibility TEXT;
    v_can_view_full BOOLEAN := false;
    v_host_viewer BOOLEAN := false;
BEGIN
    SELECT *
    INTO v_event
    FROM public.get_event_for_view(p_slug, p_access_code, p_session_token)
    LIMIT 1;

    IF NOT FOUND OR v_event.id IS NULL THEN
        RETURN;
    END IF;

    SELECT
        COALESCE(e.visibility, CASE WHEN e.is_public THEN 'public' ELSE 'private' END),
        COALESCE(e.gallery_visibility, 'private_only')
    INTO
        v_visibility,
        v_gallery_visibility
    FROM public.events e
    WHERE e.id = v_event.id;

    v_can_view_full := COALESCE(v_event.can_view_full_details, false);
    v_host_viewer := auth.uid() IS NOT NULL AND public.is_event_host(v_event.id, auth.uid());

    RETURN QUERY
    SELECT
        img.id,
        img.event_id,
        img.storage_bucket,
        img.storage_path,
        img.original_file_name,
        img.content_type,
        img.file_size_bytes,
        img.width,
        img.height,
        img.sort_order,
        img.public_visibility_status,
        img.public_moderation_reasons,
        img.public_moderation_confidence,
        img.public_moderated_at,
        img.public_hidden_at,
        img.public_hidden_reason,
        img.review_requested_at,
        img.report_count,
        (
            v_visibility <> 'private'
            AND v_gallery_visibility = 'public_preview'
            AND img.public_visibility_status = 'approved'
            AND img.public_hidden_at IS NULL
        ) AS is_public_preview_visible,
        (
            auth.uid() IS NOT NULL
            AND NOT v_host_viewer
            AND v_visibility <> 'private'
            AND v_gallery_visibility = 'public_preview'
            AND img.public_visibility_status = 'approved'
            AND img.public_hidden_at IS NULL
        ) AS can_report,
        img.created_at,
        img.updated_at
    FROM public.event_gallery_images img
    WHERE img.event_id = v_event.id
      AND v_visibility <> 'private'
      AND (
          v_host_viewer
          OR (
              v_gallery_visibility = 'public_preview'
              AND img.public_visibility_status = 'approved'
              AND img.public_hidden_at IS NULL
          )
      )
    ORDER BY img.sort_order ASC, img.created_at ASC;
END;
$function$;


-- public.list_event_interests_for_view(p_event_id uuid, p_access_code text, p_session_token text)
-- owner=postgres acl={=X/postgres,postgres=X/postgres,anon=X/postgres,authenticated=X/postgres,service_role=X/postgres}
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
        WHERE s.token = trim(p_session_token)
          AND s.expires_at > now()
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

    v_can_view_named := v_is_host
        OR v_is_shared
        OR v_is_attendee
        OR v_has_profile_approved_access
        OR v_owns_interest
        OR (
            nullif(trim(coalesce(p_access_code, '')), '') IS NOT NULL
            AND (p_access_code = v_event_access_code OR p_access_code = coalesce(v_private_slug, ''))
        );

    IF v_visibility = 'public' AND NOT v_can_view_named THEN
        RETURN QUERY
        SELECT (jsonb_populate_record(NULL::public.event_interests, to_jsonb(ei) || jsonb_build_object(
            'id', NULL, 'user_id', NULL, 'attendee_profile_id', NULL, 'guest_email', NULL,
            'whatsapp_number', NULL, 'resolved_user_id', NULL, 'guest_name', ''
        ))).*
        FROM public.event_interests ei
        WHERE ei.event_id = p_event_id
          AND ei.visibility_mode = 'count_only'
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
        WHEN ei.visibility_mode = 'named' THEN jsonb_populate_record(NULL::public.event_interests, to_jsonb(ei) || jsonb_build_object(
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

DROP FUNCTION public.toggle_event_interest(uuid, text, text, text, uuid, uuid);
CREATE FUNCTION public.toggle_event_interest(
    p_event_id uuid,
    p_guest_name text,
    p_guest_email text,
    p_visibility_mode text DEFAULT 'named',
    p_user_id uuid DEFAULT NULL,
    p_attendee_profile_id uuid DEFAULT NULL,
    p_session_token text DEFAULT NULL
) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_profile_id uuid;
    v_profile public.attendee_profiles%ROWTYPE;
    v_name text;
    v_email text := lower(trim(coalesce(p_guest_email, '')));
    v_existing_id uuid;
    v_existing_visibility text;
    v_interest_id uuid;
BEGIN
    IF v_user_id IS NOT NULL THEN
        SELECT ap.* INTO v_profile FROM public.attendee_profiles ap WHERE ap.user_id = v_user_id LIMIT 1;
        v_profile_id := v_profile.id;
        v_email := lower(trim(coalesce(auth.jwt() ->> 'email', v_email)));
    ELSE
        SELECT ap.* INTO v_profile
        FROM public.attendee_sessions s
        JOIN public.attendee_profiles ap ON ap.id = s.attendee_profile_id
        WHERE s.token = p_session_token AND s.expires_at > now()
        LIMIT 1;
        v_profile_id := v_profile.id;
    END IF;
    IF v_profile_id IS NULL THEN
        RETURN json_build_object('error', 'A valid guest session or signed-in account is required');
    END IF;
    v_name := nullif(trim(concat_ws(' ', v_profile.first_name, v_profile.last_name)), '');
    v_name := coalesce(v_name, nullif(trim(coalesce(p_guest_name, '')), ''));
    IF p_event_id IS NULL OR v_name IS NULL OR v_email = '' THEN
        RETURN json_build_object('error', 'Missing interest details');
    END IF;
    IF p_visibility_mode NOT IN ('count_only', 'named') THEN
        RETURN json_build_object('error', 'Invalid visibility mode');
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.event_attendees ea
        WHERE ea.event_id = p_event_id AND ea.status <> 'cancelled'
          AND coalesce(ea.added_by_type, 'self') <> 'proxy'
          AND ((v_user_id IS NOT NULL AND ea.user_id = v_user_id)
            OR (v_profile_id IS NOT NULL AND ea.attendee_profile_id = v_profile_id))
    ) THEN
        RETURN json_build_object('error', 'You are already in this activity');
    END IF;
    SELECT ei.id, ei.visibility_mode INTO v_existing_id, v_existing_visibility
    FROM public.event_interests ei
    WHERE ei.event_id = p_event_id
      AND ((v_user_id IS NOT NULL AND ei.user_id = v_user_id)
        OR ei.attendee_profile_id = v_profile_id)
    ORDER BY ei.created_at DESC LIMIT 1;
    IF v_existing_id IS NOT NULL THEN
        IF v_existing_visibility = p_visibility_mode THEN
            DELETE FROM public.event_interests WHERE id = v_existing_id;
            RETURN json_build_object('success', true, 'removed', true);
        END IF;
        UPDATE public.event_interests
        SET guest_name = v_name, guest_email = v_email, user_id = v_user_id,
            attendee_profile_id = v_profile_id, visibility_mode = p_visibility_mode, updated_at = now()
        WHERE id = v_existing_id;
        RETURN json_build_object('success', true, 'removed', false);
    END IF;
    INSERT INTO public.event_interests(event_id, user_id, attendee_profile_id, guest_name, guest_email, visibility_mode)
    VALUES (p_event_id, v_user_id, v_profile_id, v_name, v_email, p_visibility_mode)
    RETURNING id INTO v_interest_id;
    RETURN json_build_object('success', true, 'removed', false, 'interest_id', v_interest_id);
EXCEPTION WHEN unique_violation THEN
    RETURN json_build_object('error', 'Interest already exists for this activity');
WHEN OTHERS THEN
    RETURN json_build_object('error', SQLERRM);
END;
$function$;
GRANT EXECUTE ON FUNCTION public.toggle_event_interest(uuid, text, text, text, uuid, uuid, text) TO anon, authenticated, service_role;

DROP FUNCTION public.get_my_join_request_for_event(uuid, text, uuid);
CREATE FUNCTION public.get_my_join_request_for_event(
    p_event_id uuid,
    p_guest_email text DEFAULT NULL,
    p_attendee_profile_id uuid DEFAULT NULL,
    p_session_token text DEFAULT NULL
) RETURNS json
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_profile_id uuid;
    v_row public.event_join_requests%ROWTYPE;
BEGIN
    IF v_user_id IS NOT NULL THEN
        SELECT ap.id INTO v_profile_id
        FROM public.attendee_profiles ap
        WHERE ap.user_id = v_user_id
        LIMIT 1;
    END IF;
    IF v_user_id IS NULL THEN
        SELECT ap.id INTO v_profile_id
        FROM public.attendee_sessions s
        JOIN public.attendee_profiles ap ON ap.id = s.attendee_profile_id
        WHERE s.token = p_session_token AND s.expires_at > now()
        LIMIT 1;
        IF v_profile_id IS NULL THEN RETURN json_build_object('status', NULL); END IF;
    END IF;
    IF p_event_id IS NULL THEN RETURN json_build_object('error', 'Missing event'); END IF;
    SELECT jr.* INTO v_row FROM public.event_join_requests jr
    WHERE jr.event_id = p_event_id
      AND ((v_user_id IS NOT NULL AND jr.user_id = v_user_id)
        OR (v_profile_id IS NOT NULL AND jr.attendee_profile_id = v_profile_id))
    ORDER BY jr.created_at DESC LIMIT 1;
    IF NOT FOUND THEN RETURN json_build_object('status', NULL); END IF;
    RETURN json_build_object('id', v_row.id, 'status', v_row.status,
        'reviewed_at', v_row.reviewed_at, 'created_at', v_row.created_at);
END;
$function$;
GRANT EXECUTE ON FUNCTION public.get_my_join_request_for_event(uuid, text, uuid, text) TO anon, authenticated, service_role;

DROP FUNCTION public.request_or_submit_rsvp_with_custom_answer(uuid, text, text, uuid, text);
CREATE FUNCTION public.request_or_submit_rsvp_with_custom_answer(
    p_event_id uuid, p_guest_name text, p_guest_email text,
    p_attendee_profile_id uuid DEFAULT NULL, p_custom_join_answer text DEFAULT NULL,
    p_session_token text DEFAULT NULL
) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_profile_id uuid;
    v_profile public.attendee_profiles%ROWTYPE;
    v_email text := lower(trim(coalesce(p_guest_email, '')));
    v_name text;
    v_result json;
    v_answer text := nullif(trim(coalesce(p_custom_join_answer, '')), '');
    v_field_config jsonb;
    v_field_enabled boolean := false;
    v_field_required boolean := false;
    v_field_type text := 'text';
    v_field_label text;
    v_attendee_id uuid;
    v_request_id uuid;
BEGIN
    IF v_user_id IS NOT NULL THEN
        SELECT ap.* INTO v_profile FROM public.attendee_profiles ap WHERE ap.user_id = v_user_id LIMIT 1;
        v_profile_id := v_profile.id;
        v_email := lower(trim(coalesce(auth.jwt() ->> 'email', v_email)));
    ELSE
        SELECT ap.* INTO v_profile
        FROM public.attendee_sessions s
        JOIN public.attendee_profiles ap ON ap.id = s.attendee_profile_id
        WHERE s.token = p_session_token AND s.expires_at > now()
        LIMIT 1;
        v_profile_id := v_profile.id;
    END IF;
    IF v_profile_id IS NULL THEN RETURN json_build_object('error', 'A valid guest session or signed-in account is required'); END IF;
    v_name := coalesce(nullif(trim(concat_ws(' ', v_profile.first_name, v_profile.last_name)), ''), nullif(trim(coalesce(p_guest_name, '')), ''));
    IF p_event_id IS NULL OR v_name IS NULL OR v_email = '' THEN RETURN json_build_object('error', 'Missing RSVP details'); END IF;
    -- The submitted contact email is stored on this booking, but may not identify or select another person's row.
    IF EXISTS (SELECT 1 FROM public.event_attendees ea WHERE ea.event_id = p_event_id AND lower(ea.guest_email) = v_email
        AND NOT ((v_user_id IS NOT NULL AND ea.user_id = v_user_id) OR ea.attendee_profile_id = v_profile_id))
       OR EXISTS (SELECT 1 FROM public.event_join_requests jr WHERE jr.event_id = p_event_id AND lower(jr.guest_email) = v_email
        AND NOT ((v_user_id IS NOT NULL AND jr.user_id = v_user_id) OR jr.attendee_profile_id = v_profile_id)) THEN
        RETURN json_build_object('error', 'That contact email is already used for this activity');
    END IF;
    SELECT e.custom_join_field_config INTO v_field_config FROM public.events e
    WHERE e.id = p_event_id AND e.status = 'scheduled' AND coalesce(e.participation_mode, 'rsvp') = 'rsvp';
    IF NOT FOUND THEN RETURN json_build_object('error', 'Event not found'); END IF;
    IF jsonb_typeof(v_field_config) = 'object' THEN
        v_field_enabled := coalesce((v_field_config ->> 'enabled')::boolean, false);
        v_field_required := coalesce((v_field_config ->> 'required')::boolean, false);
        v_field_type := lower(coalesce(v_field_config ->> 'type', 'text'));
        v_field_label := nullif(trim(coalesce(v_field_config ->> 'label', '')), '');
    END IF;
    IF v_field_enabled THEN
        IF v_field_required AND v_answer IS NULL THEN RETURN json_build_object('error', coalesce(v_field_label, 'This field') || ' is required'); END IF;
        IF v_answer IS NOT NULL AND v_field_type = 'number' AND v_answer !~ '^-?[0-9]+(\.[0-9]+)?$' THEN RETURN json_build_object('error', 'Please enter a valid number'); END IF;
        IF v_answer IS NOT NULL AND v_field_type = 'select' AND NOT EXISTS (
            SELECT 1 FROM jsonb_array_elements_text(coalesce(v_field_config -> 'options', '[]'::jsonb)) o(value)
            WHERE lower(trim(o.value)) = lower(v_answer)) THEN RETURN json_build_object('error', 'Please choose one of the provided options'); END IF;
    ELSE v_answer := NULL;
    END IF;
    v_result := public.request_or_submit_rsvp(p_event_id, v_name, v_email, v_profile_id);
    IF coalesce(v_result ->> 'error', '') <> '' OR v_answer IS NULL THEN RETURN v_result; END IF;
    BEGIN v_attendee_id := nullif(v_result ->> 'attendee_id', '')::uuid; EXCEPTION WHEN OTHERS THEN v_attendee_id := NULL; END;
    BEGIN v_request_id := nullif(v_result ->> 'request_id', '')::uuid; EXCEPTION WHEN OTHERS THEN v_request_id := NULL; END;
    IF v_attendee_id IS NOT NULL THEN
        INSERT INTO public.event_signup_field_answers(event_id, event_attendee_id, answer_value, field_label_snapshot)
        VALUES (p_event_id, v_attendee_id, v_answer, v_field_label)
        ON CONFLICT(event_attendee_id) DO UPDATE SET answer_value=EXCLUDED.answer_value, field_label_snapshot=EXCLUDED.field_label_snapshot, updated_at=now();
    END IF;
    IF v_request_id IS NOT NULL THEN
        INSERT INTO public.event_signup_field_answers(event_id, event_join_request_id, answer_value, field_label_snapshot)
        VALUES (p_event_id, v_request_id, v_answer, v_field_label)
        ON CONFLICT(event_join_request_id) DO UPDATE SET answer_value=EXCLUDED.answer_value, field_label_snapshot=EXCLUDED.field_label_snapshot, updated_at=now();
    END IF;
    RETURN v_result;
EXCEPTION WHEN OTHERS THEN RETURN json_build_object('error', SQLERRM);
END;
$function$;
GRANT EXECUTE ON FUNCTION public.request_or_submit_rsvp_with_custom_answer(uuid, text, text, uuid, text, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.add_proxy_attendee_with_custom_answer(
    p_event_id uuid, p_proxy_name text, p_attendee_profile_id uuid,
    p_user_id uuid DEFAULT NULL, p_owner_email text DEFAULT NULL,
    p_session_token text DEFAULT NULL, p_custom_join_answer text DEFAULT NULL
) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_profile public.attendee_profiles%ROWTYPE;
    v_profile_id uuid;
    v_owner_email text := lower(trim(coalesce(p_owner_email, '')));
    v_result json;
    v_answer text := nullif(trim(coalesce(p_custom_join_answer, '')), '');
    v_field_config jsonb;
    v_field_enabled boolean := false;
    v_field_required boolean := false;
    v_field_type text := 'text';
    v_field_label text;
    v_attendee_id uuid;
    v_request_id uuid;
BEGIN
    IF v_user_id IS NOT NULL THEN
        SELECT ap.* INTO v_profile FROM public.attendee_profiles ap WHERE ap.user_id = v_user_id LIMIT 1;
        v_profile_id := v_profile.id;
        IF NOT public.is_event_host(p_event_id, v_user_id) AND v_profile_id IS DISTINCT FROM p_attendee_profile_id THEN
            RETURN json_build_object('error', 'Not authorized to add someone for this RSVP');
        END IF;
        v_owner_email := lower(trim(coalesce(auth.jwt() ->> 'email', v_owner_email)));
    ELSE
        SELECT ap.* INTO v_profile
        FROM public.attendee_sessions s
        JOIN public.attendee_profiles ap ON ap.id = s.attendee_profile_id
        WHERE s.token = p_session_token AND s.expires_at > now()
        LIMIT 1;
        v_profile_id := v_profile.id;
        IF v_profile_id IS NULL OR v_profile_id IS DISTINCT FROM p_attendee_profile_id THEN
            RETURN json_build_object('error', 'A valid guest session for this profile is required');
        END IF;
    END IF;
    IF v_profile_id IS NULL OR nullif(trim(coalesce(p_proxy_name, '')), '') IS NULL THEN RETURN json_build_object('error', 'Missing required proxy RSVP input'); END IF;
    SELECT e.custom_join_field_config INTO v_field_config FROM public.events e
    WHERE e.id = p_event_id AND e.status = 'scheduled' AND coalesce(e.participation_mode, 'rsvp') = 'rsvp';
    IF NOT FOUND THEN RETURN json_build_object('error', 'Event not found'); END IF;
    IF jsonb_typeof(v_field_config) = 'object' THEN
        v_field_enabled := coalesce((v_field_config ->> 'enabled')::boolean, false);
        v_field_required := coalesce((v_field_config ->> 'required')::boolean, false);
        v_field_type := lower(coalesce(v_field_config ->> 'type', 'text'));
        v_field_label := nullif(trim(coalesce(v_field_config ->> 'label', '')), '');
    END IF;
    IF v_field_enabled THEN
        IF v_field_required AND v_answer IS NULL THEN RETURN json_build_object('error', coalesce(v_field_label, 'This field') || ' is required'); END IF;
        IF v_answer IS NOT NULL AND v_field_type = 'number' AND v_answer !~ '^-?[0-9]+(\.[0-9]+)?$' THEN RETURN json_build_object('error', 'Please enter a valid number'); END IF;
        IF v_answer IS NOT NULL AND v_field_type = 'select' AND NOT EXISTS (
            SELECT 1 FROM jsonb_array_elements_text(coalesce(v_field_config -> 'options', '[]'::jsonb)) o(value)
            WHERE lower(trim(o.value)) = lower(v_answer)) THEN RETURN json_build_object('error', 'Please choose one of the provided options'); END IF;
    ELSE v_answer := NULL;
    END IF;
    v_result := public.add_proxy_attendee(p_event_id, p_proxy_name, v_profile_id,
        CASE WHEN v_user_id IS NOT NULL THEN v_user_id ELSE NULL END, v_owner_email, p_session_token);
    IF coalesce(v_result ->> 'error', '') <> '' OR v_answer IS NULL THEN RETURN v_result; END IF;
    BEGIN v_attendee_id := nullif(v_result ->> 'attendee_id', '')::uuid; EXCEPTION WHEN OTHERS THEN v_attendee_id := NULL; END;
    BEGIN v_request_id := nullif(v_result ->> 'request_id', '')::uuid; EXCEPTION WHEN OTHERS THEN v_request_id := NULL; END;
    IF v_attendee_id IS NOT NULL THEN
        INSERT INTO public.event_signup_field_answers(event_id, event_attendee_id, answer_value, field_label_snapshot)
        VALUES (p_event_id, v_attendee_id, v_answer, v_field_label)
        ON CONFLICT(event_attendee_id) DO UPDATE SET answer_value=EXCLUDED.answer_value, field_label_snapshot=EXCLUDED.field_label_snapshot, updated_at=now();
    END IF;
    IF v_request_id IS NOT NULL THEN
        INSERT INTO public.event_signup_field_answers(event_id, event_join_request_id, answer_value, field_label_snapshot)
        VALUES (p_event_id, v_request_id, v_answer, v_field_label)
        ON CONFLICT(event_join_request_id) DO UPDATE SET answer_value=EXCLUDED.answer_value, field_label_snapshot=EXCLUDED.field_label_snapshot, updated_at=now();
    END IF;
    RETURN v_result;
EXCEPTION WHEN OTHERS THEN RETURN json_build_object('error', SQLERRM);
END;
$function$;
GRANT EXECUTE ON FUNCTION public.add_proxy_attendee_with_custom_answer(uuid, text, uuid, uuid, text, text, text) TO anon, authenticated, service_role;

-- These helpers are callable only through the session-bound SECURITY DEFINER wrappers above.
REVOKE ALL ON FUNCTION public.request_or_submit_rsvp(uuid, text, text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.submit_rsvp(uuid, text, text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.add_proxy_attendee(uuid, text, uuid, uuid, text, text) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.get_event_for_view(text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.list_event_attendees_for_view(uuid, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.list_event_interests_for_view(uuid, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.list_event_gallery_for_view(text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.toggle_event_interest(uuid, text, text, text, uuid, uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_my_join_request_for_event(uuid, text, uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.request_or_submit_rsvp_with_custom_answer(uuid, text, text, uuid, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.add_proxy_attendee_with_custom_answer(uuid, text, uuid, uuid, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_event_for_view(text, text, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_event_attendees_for_view(uuid, text, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_event_interests_for_view(uuid, text, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_event_gallery_for_view(text, text, text) TO anon, authenticated, service_role;
-- Guest data access hardening: make authorization decisions explicitly false when nullable identity checks are unknown.
CREATE OR REPLACE FUNCTION public.add_proxy_attendee(p_event_id uuid, p_proxy_name text, p_attendee_profile_id uuid, p_user_id uuid DEFAULT NULL::uuid, p_owner_email text DEFAULT NULL::text, p_session_token text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v_actor_uid UUID;
    v_profile_user_id UUID;
    v_host_user_id UUID;
    v_require_approval BOOLEAN;
    v_allow_waitlist BOOLEAN;
    v_capacity INTEGER;
    v_confirmed_count INTEGER;
    v_status TEXT;
    v_existing_cancelled_id UUID;
    v_attendee_id UUID;
    v_existing_request_id UUID;
    v_session_profile_id UUID;
    v_guest_email TEXT;
BEGIN
    IF p_event_id IS NULL OR p_proxy_name IS NULL OR trim(p_proxy_name) = '' OR p_attendee_profile_id IS NULL THEN
        RETURN json_build_object('error', 'Missing required proxy RSVP input');
    END IF;

    v_actor_uid := auth.uid();

    -- Load event and profile ownership
    SELECT e.host_user_id, coalesce(e.require_host_approval_for_join, false), e.allow_waitlist, e.capacity
    INTO v_host_user_id, v_require_approval, v_allow_waitlist, v_capacity
    FROM public.events e
    WHERE e.id = p_event_id;

    IF v_capacity IS NULL THEN
        RETURN json_build_object('error', 'Event not found');
    END IF;

    SELECT ap.user_id
    INTO v_profile_user_id
    FROM public.attendee_profiles ap
    WHERE ap.id = p_attendee_profile_id;

    IF p_session_token IS NOT NULL THEN
        SELECT s.attendee_profile_id
        INTO v_session_profile_id
        FROM public.attendee_sessions s
        WHERE s.token = p_session_token
          AND s.expires_at > now()
        LIMIT 1;
    END IF;

    -- Authorization: host, profile owner, or valid guest session
    IF NOT COALESCE((
        (v_actor_uid IS NOT NULL AND v_actor_uid = v_host_user_id) OR
        (v_actor_uid IS NOT NULL AND v_actor_uid IN (
            SELECT eh.user_id
            FROM public.event_hosts eh
            WHERE eh.event_id = p_event_id
        )) OR
        (v_actor_uid IS NOT NULL AND v_actor_uid = v_profile_user_id) OR
        (v_session_profile_id IS NOT NULL AND v_session_profile_id = p_attendee_profile_id)
    ), false) THEN
        RETURN json_build_object('error', 'Not authorized to add someone for this RSVP');
    END IF;

    v_guest_email := lower(trim(coalesce(p_owner_email, '')));
    IF v_guest_email = '' THEN
        v_guest_email := concat(
            'proxy+',
            substr(p_attendee_profile_id::text, 1, 8),
            '-',
            substr(md5(clock_timestamp()::text || random()::text), 1, 10),
            '@proxy.im-in.local'
        );
    END IF;

    -- Capacity decision
    IF v_require_approval THEN
        v_status := 'pending_approval';
    ELSE
        SELECT count(*) INTO v_confirmed_count
        FROM public.event_attendees ea
        WHERE ea.event_id = p_event_id
          AND ea.status = 'confirmed';

        IF v_confirmed_count < v_capacity THEN
            v_status := 'confirmed';
        ELSIF v_allow_waitlist THEN
            v_status := 'waitlist';
        ELSE
            RETURN json_build_object('error', 'Event is full and waitlist is disabled');
        END IF;
    END IF;

    -- Try revive cancelled row by profile+name (case-insensitive)
    SELECT ea.id
    INTO v_existing_cancelled_id
    FROM public.event_attendees ea
    WHERE ea.event_id = p_event_id
      AND ea.attendee_profile_id = p_attendee_profile_id
      AND lower(ea.guest_name) = lower(trim(p_proxy_name))
      AND ea.status = 'cancelled'
    ORDER BY ea.cancelled_at DESC NULLS LAST
    LIMIT 1;

    IF v_existing_cancelled_id IS NOT NULL THEN
        UPDATE public.event_attendees
        SET
            status = v_status,
            user_id = p_user_id,
            attendee_profile_id = p_attendee_profile_id,
            added_by_type = 'proxy',
            added_by_attendee_profile_id = p_attendee_profile_id,
            guest_name = trim(p_proxy_name),
            guest_email = v_guest_email,
            joined_at = now(),
            promoted_at = null,
            cancelled_at = null
        WHERE id = v_existing_cancelled_id
        RETURNING id INTO v_attendee_id;
    ELSE
        BEGIN
            INSERT INTO public.event_attendees (
                event_id,
                user_id,
                attendee_profile_id,
                guest_name,
                guest_email,
                status,
                added_by_type,
                added_by_attendee_profile_id
            )
            VALUES (
                p_event_id,
                p_user_id,
                p_attendee_profile_id,
                trim(p_proxy_name),
                v_guest_email,
                v_status,
                'proxy',
                p_attendee_profile_id
            )
            RETURNING id INTO v_attendee_id;
        EXCEPTION
            WHEN unique_violation THEN
                v_guest_email := concat(
                    'proxy+',
                    substr(p_attendee_profile_id::text, 1, 8),
                    '-',
                    substr(md5(clock_timestamp()::text || random()::text), 1, 12),
                    '@proxy.im-in.local'
                );

                INSERT INTO public.event_attendees (
                    event_id,
                    user_id,
                    attendee_profile_id,
                    guest_name,
                    guest_email,
                    status,
                    added_by_type,
                    added_by_attendee_profile_id
                )
                VALUES (
                    p_event_id,
                    p_user_id,
                    p_attendee_profile_id,
                    trim(p_proxy_name),
                    v_guest_email,
                    v_status,
                    'proxy',
                    p_attendee_profile_id
                )
                RETURNING id INTO v_attendee_id;
        END;
    END IF;

    IF v_require_approval THEN
        SELECT jr.id
        INTO v_existing_request_id
        FROM public.event_join_requests jr
        WHERE jr.event_id = p_event_id
          AND jr.status = 'pending'
          AND lower(jr.guest_email) = v_guest_email
        ORDER BY jr.created_at DESC
        LIMIT 1;

        IF v_existing_request_id IS NULL THEN
            INSERT INTO public.event_join_requests (
                event_id,
                user_id,
                attendee_profile_id,
                guest_name,
                guest_email,
                status
            )
            VALUES (
                p_event_id,
                p_user_id,
                NULL,
                trim(p_proxy_name),
                v_guest_email,
                'pending'
            )
            RETURNING id INTO v_existing_request_id;
        END IF;

        RETURN json_build_object(
            'success', true,
            'status', 'pending_approval',
            'result', 'request_pending',
            'request_id', v_existing_request_id,
            'attendee_id', v_attendee_id
        );
    END IF;

    RETURN json_build_object(
        'success', true,
        'status', v_status,
        'attendee_id', v_attendee_id
    );
EXCEPTION
    WHEN OTHERS THEN
        RETURN json_build_object('error', SQLERRM);
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_attendee_with_promotion(p_attendee_id uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v_actor_uid UUID;
    v_actor_email TEXT;
    v_event_id UUID;
    v_status TEXT;
    v_user_id UUID;
    v_attendee_profile_id UUID;
    v_guest_email TEXT;
    v_host_user_id UUID;
    v_next_waitlist_id UUID;
BEGIN
    v_actor_uid := auth.uid();
    v_actor_email := lower(coalesce(auth.jwt() ->> 'email', ''));

    SELECT
        ea.event_id,
        ea.status,
        ea.user_id,
        ea.attendee_profile_id,
        lower(ea.guest_email)
    INTO
        v_event_id,
        v_status,
        v_user_id,
        v_attendee_profile_id,
        v_guest_email
    FROM public.event_attendees ea
    WHERE ea.id = p_attendee_id;

    IF v_event_id IS NULL THEN
        RETURN json_build_object('error', 'Attendee not found');
    END IF;

    SELECT e.host_user_id
    INTO v_host_user_id
    FROM public.events e
    WHERE e.id = v_event_id;

    IF NOT COALESCE((
        (v_actor_uid IS NOT NULL AND v_actor_uid = v_host_user_id) OR
        (v_actor_uid IS NOT NULL AND v_actor_uid = v_user_id) OR
        (v_actor_uid IS NOT NULL AND EXISTS (
            SELECT 1
            FROM public.attendee_profiles ap
            WHERE ap.id = v_attendee_profile_id
              AND ap.user_id = v_actor_uid
        )) OR
        (v_actor_email <> '' AND v_actor_email = v_guest_email)
    ), false) THEN
        RETURN json_build_object('error', 'Not authorized to cancel this RSVP');
    END IF;

    UPDATE public.event_attendees
    SET
        status = 'cancelled',
        cancelled_at = now()
    WHERE id = p_attendee_id;

    IF v_status = 'confirmed' THEN
        SELECT ea.id
        INTO v_next_waitlist_id
        FROM public.event_attendees ea
        WHERE ea.event_id = v_event_id
          AND ea.status = 'waitlist'
          AND ea.id <> p_attendee_id
        ORDER BY ea.joined_at ASC
        LIMIT 1;

        IF v_next_waitlist_id IS NOT NULL THEN
            UPDATE public.event_attendees
            SET
                status = 'confirmed',
                promoted_at = now()
            WHERE id = v_next_waitlist_id;
        END IF;
    END IF;

    RETURN json_build_object('success', true);
EXCEPTION
    WHEN OTHERS THEN
        RETURN json_build_object('error', SQLERRM);
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_attendee_with_promotion(p_attendee_id uuid, p_session_token text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v_actor_uid UUID;
    v_actor_email TEXT;
    v_event_id UUID;
    v_status TEXT;
    v_user_id UUID;
    v_attendee_profile_id UUID;
    v_guest_email TEXT;
    v_host_user_id UUID;
    v_next_waitlist_id UUID;
    v_session_profile_id UUID;
BEGIN
    v_actor_uid := auth.uid();
    v_actor_email := lower(coalesce(auth.jwt() ->> 'email', ''));

    -- Load target attendee row
    SELECT
        ea.event_id,
        ea.status,
        ea.user_id,
        ea.attendee_profile_id,
        lower(ea.guest_email)
    INTO
        v_event_id,
        v_status,
        v_user_id,
        v_attendee_profile_id,
        v_guest_email
    FROM public.event_attendees ea
    WHERE ea.id = p_attendee_id;

    IF v_event_id IS NULL THEN
        RETURN json_build_object('error', 'Attendee not found');
    END IF;

    -- Load event host
    SELECT e.host_user_id
    INTO v_host_user_id
    FROM public.events e
    WHERE e.id = v_event_id;

    -- Optional guest-session authorization path
    IF p_session_token IS NOT NULL THEN
        SELECT s.attendee_profile_id
        INTO v_session_profile_id
        FROM public.attendee_sessions s
        WHERE s.token = p_session_token
          AND s.expires_at > now()
        LIMIT 1;
    END IF;

    -- Authorization checks
    IF NOT COALESCE((
        (v_actor_uid IS NOT NULL AND v_actor_uid = v_host_user_id) OR
        (v_actor_uid IS NOT NULL AND v_actor_uid IN (
            SELECT eh.user_id
            FROM public.event_hosts eh
            WHERE eh.event_id = v_event_id
        )) OR
        (v_actor_uid IS NOT NULL AND v_actor_uid = v_user_id) OR
        (v_actor_uid IS NOT NULL AND EXISTS (
            SELECT 1
            FROM public.attendee_profiles ap
            WHERE ap.id = v_attendee_profile_id
              AND ap.user_id = v_actor_uid
        )) OR
        (v_actor_email <> '' AND v_actor_email = v_guest_email) OR
        (v_session_profile_id IS NOT NULL AND v_session_profile_id = v_attendee_profile_id)
    ), false) THEN
        RETURN json_build_object('error', 'Not authorized to cancel this RSVP');
    END IF;

    -- Cancel target row
    UPDATE public.event_attendees
    SET
        status = 'cancelled',
        cancelled_at = now()
    WHERE id = p_attendee_id;

    IF v_status = 'pending_approval' THEN
        UPDATE public.event_join_requests jr
        SET status = 'cancelled',
            reviewed_by_user_id = COALESCE(jr.reviewed_by_user_id, v_actor_uid),
            reviewed_at = COALESCE(jr.reviewed_at, now())
        WHERE jr.event_id = v_event_id
          AND jr.status = 'pending'
          AND (
            (v_attendee_profile_id IS NOT NULL AND jr.attendee_profile_id = v_attendee_profile_id)
            OR lower(jr.guest_email) = v_guest_email
          );
    END IF;

    -- Promote next waitlist person when a confirmed attendee cancels
    IF v_status = 'confirmed' THEN
        SELECT ea.id
        INTO v_next_waitlist_id
        FROM public.event_attendees ea
        WHERE ea.event_id = v_event_id
          AND ea.status = 'waitlist'
          AND ea.id <> p_attendee_id
        ORDER BY ea.joined_at ASC
        LIMIT 1;

        IF v_next_waitlist_id IS NOT NULL THEN
            UPDATE public.event_attendees
            SET
                status = 'confirmed',
                promoted_at = now()
            WHERE id = v_next_waitlist_id;
        END IF;
    END IF;

    RETURN json_build_object('success', true);
EXCEPTION
    WHEN OTHERS THEN
        RETURN json_build_object('error', SQLERRM);
END;
$function$;

-- Guest data access hardening: bind relationship helpers to the caller or their hosted event.
CREATE OR REPLACE FUNCTION public.is_event_host(p_event_id uuid, p_user_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $function$
    SELECT p_event_id IS NOT NULL
       AND p_user_id IS NOT NULL
       AND (
            p_user_id = auth.uid()
            OR (
                auth.uid() IS NOT NULL
                AND (
                    EXISTS (SELECT 1 FROM public.events e WHERE e.id = p_event_id AND e.host_user_id = auth.uid())
                    OR EXISTS (SELECT 1 FROM public.event_hosts eh WHERE eh.event_id = p_event_id AND eh.user_id = auth.uid())
                )
            )
       )
       AND (
            EXISTS (SELECT 1 FROM public.events e WHERE e.id = p_event_id AND e.host_user_id = p_user_id)
            OR EXISTS (SELECT 1 FROM public.event_hosts eh WHERE eh.event_id = p_event_id AND eh.user_id = p_user_id)
       );
$function$;

CREATE OR REPLACE FUNCTION public.is_event_shared_with_user_active(p_event_id uuid, p_user_id uuid)
RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $function$
DECLARE
    v_private_slug text;
    v_join_code text;
BEGIN
    IF p_event_id IS NULL OR p_user_id IS NULL THEN RETURN false; END IF;
    IF p_user_id IS DISTINCT FROM auth.uid()
       AND (auth.uid() IS NULL OR NOT public.is_event_host(p_event_id, auth.uid())) THEN
        RETURN false;
    END IF;
    SELECT nullif(trim(coalesce(e.private_slug, '')), ''), nullif(trim(coalesce(e.join_code, '')), '')
      INTO v_private_slug, v_join_code
      FROM public.events e WHERE e.id = p_event_id;
    RETURN EXISTS (
        SELECT 1 FROM public.event_shared_with_users es
        WHERE es.event_id = p_event_id AND es.user_id = p_user_id
          AND ((es.unlock_private_slug IS NULL AND es.unlock_join_code IS NULL)
            OR (coalesce(es.unlock_private_slug, '') = coalesce(v_private_slug, '')
                AND coalesce(es.unlock_join_code, '') = coalesce(v_join_code, '')))
    );
END;
$function$;

-- Direct callers must not choose the identity whose private-view record is written.
CREATE OR REPLACE FUNCTION public.record_event_private_view(p_event_id uuid, p_viewer_user_id uuid DEFAULT auth.uid())
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $function$
BEGIN
    IF p_event_id IS NULL OR auth.uid() IS NULL OR p_viewer_user_id IS DISTINCT FROM auth.uid() THEN RETURN; END IF;
    IF public.is_event_host(p_event_id, auth.uid()) THEN RETURN; END IF;
    INSERT INTO public.event_private_audience_log(event_id, viewer_user_id, first_seen_at, last_seen_at, view_count)
    VALUES (p_event_id, auth.uid(), now(), now(), 1)
    ON CONFLICT (event_id, viewer_user_id) DO UPDATE
    SET last_seen_at = now(), view_count = public.event_private_audience_log.view_count + 1;
END;
$function$;

-- The private-view wrapper calls this after validating the event secret. Keep the helper internal.
REVOKE ALL ON FUNCTION public.mark_event_shared_with_me(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.mark_event_shared_with_me(uuid, text) TO service_role;

-- These are internal checks; definer callers retain access while API callers cannot probe arbitrary profiles.
REVOKE ALL ON FUNCTION public.assert_user_has_whatsapp_link(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.assert_user_has_whatsapp_link(uuid) TO service_role;

-- Guest merge eligibility now requires both a caller-owned target and a valid guest-session token.
CREATE OR REPLACE FUNCTION public.get_guest_merge_eligibility(
    p_guest_profile_id uuid,
    p_target_profile_id uuid,
    p_session_token text
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $function$
DECLARE
    v_uid uuid := auth.uid();
    v_guest_attendee_count integer := 0;
    v_guest_interest_count integer := 0;
    v_guest_join_request_count integer := 0;
    v_target_attendee_count integer := 0;
    v_target_interest_count integer := 0;
    v_target_join_request_count integer := 0;
    v_attendee_overlap boolean := false;
    v_session_profile_id uuid;
BEGIN
    IF v_uid IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
    IF p_guest_profile_id IS NULL OR p_target_profile_id IS NULL OR nullif(p_session_token, '') IS NULL THEN
        RAISE EXCEPTION 'Guest session and profile ids are required';
    END IF;
    SELECT s.attendee_profile_id INTO v_session_profile_id
      FROM public.attendee_sessions s
     WHERE s.token = p_session_token AND s.expires_at > now()
     LIMIT 1;
    IF v_session_profile_id IS DISTINCT FROM p_guest_profile_id OR NOT EXISTS (
        SELECT 1 FROM public.attendee_profiles ap
         WHERE ap.id = p_target_profile_id AND ap.user_id = v_uid
    ) THEN
        RAISE EXCEPTION 'Not authorized to evaluate merge eligibility';
    END IF;
    IF p_guest_profile_id = p_target_profile_id THEN
        RETURN jsonb_build_object('guest_attendee_count',0,'guest_interest_count',0,'guest_join_request_count',0,
                                  'target_attendee_count',0,'target_interest_count',0,'target_join_request_count',0,
                                  'attendee_overlap',false);
    END IF;
    SELECT count(*)::integer INTO v_guest_attendee_count FROM public.event_attendees ea
     WHERE ea.attendee_profile_id = p_guest_profile_id AND ea.status <> 'cancelled';
    SELECT count(*)::integer INTO v_guest_interest_count FROM public.event_interests ei
     WHERE ei.attendee_profile_id = p_guest_profile_id;
    SELECT count(*)::integer INTO v_guest_join_request_count FROM public.event_join_requests jr
     WHERE jr.attendee_profile_id = p_guest_profile_id AND jr.status <> 'cancelled';
    SELECT count(*)::integer INTO v_target_attendee_count FROM public.event_attendees ea
     WHERE ea.status <> 'cancelled' AND (ea.attendee_profile_id = p_target_profile_id OR ea.user_id = v_uid);
    SELECT count(*)::integer INTO v_target_interest_count FROM public.event_interests ei
     WHERE ei.attendee_profile_id = p_target_profile_id OR ei.user_id = v_uid;
    SELECT count(*)::integer INTO v_target_join_request_count FROM public.event_join_requests jr
     WHERE jr.status <> 'cancelled' AND (jr.attendee_profile_id = p_target_profile_id OR jr.user_id = v_uid);
    SELECT EXISTS (
        SELECT 1 FROM public.event_attendees src JOIN public.event_attendees tgt ON tgt.event_id = src.event_id
         WHERE src.attendee_profile_id = p_guest_profile_id AND src.status <> 'cancelled'
           AND tgt.status <> 'cancelled' AND (tgt.attendee_profile_id = p_target_profile_id OR tgt.user_id = v_uid)
    ) INTO v_attendee_overlap;
    RETURN jsonb_build_object('guest_attendee_count',v_guest_attendee_count,'guest_interest_count',v_guest_interest_count,
                              'guest_join_request_count',v_guest_join_request_count,'target_attendee_count',v_target_attendee_count,
                              'target_interest_count',v_target_interest_count,'target_join_request_count',v_target_join_request_count,
                              'attendee_overlap',v_attendee_overlap);
END;
$function$;
REVOKE ALL ON FUNCTION public.get_guest_merge_eligibility(uuid, uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_guest_merge_eligibility(uuid, uuid, uuid) TO service_role;
REVOKE ALL ON FUNCTION public.get_guest_merge_eligibility(uuid, uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_guest_merge_eligibility(uuid, uuid, text) TO authenticated, service_role;

-- Notification writers are internal helpers; callers cannot choose another recipient identity.
REVOKE ALL ON FUNCTION public.create_notification(uuid,text,text,text,uuid,uuid,jsonb,text,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_notification(uuid,text,text,text,uuid,uuid,jsonb,text,text) TO service_role;
REVOKE ALL ON FUNCTION public.enqueue_host_join_notification_batch(uuid,uuid,uuid,text,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.enqueue_host_join_notification_batch(uuid,uuid,uuid,text,text) TO service_role;
