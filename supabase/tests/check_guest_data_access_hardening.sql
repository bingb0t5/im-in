-- guest-preserving data access hardening assertions
\set ON_ERROR_STOP on
DO $check$
DECLARE
    v_signature text;
    v_table text;
    v_proc oid;
    v_source text;
    v_expected text[] := ARRAY[
        'public.get_event_for_view(text,text,text)',
        'public.list_event_attendees_for_view(uuid,text,text)',
        'public.list_event_interests_for_view(uuid,text,text)',
        'public.list_event_gallery_for_view(text,text,text)',
        'public.toggle_event_interest(uuid,text,text,text,uuid,uuid,text)',
        'public.get_my_join_request_for_event(uuid,text,uuid,text)',
        'public.request_or_submit_rsvp_with_custom_answer(uuid,text,text,uuid,text,text)',
        'public.add_proxy_attendee_with_custom_answer(uuid,text,uuid,uuid,text,text,text)',
        'public.submit_event_access_request(uuid,text,text,text,text)',
        'public.list_public_calendar_events(timestamp with time zone)',
        'public.get_guest_bookings(text)',
        'public.get_guest_interests(text)',
        'public.create_guest_session(text,text,text)',
        'public.get_guest_profile_by_session(text)',
        'public.reissue_guest_session(text)',
        'public.update_guest_profile_by_session(text,text,text,text)',
        'public.cancel_attendee_with_promotion(uuid)',
        'public.cancel_attendee_with_promotion(uuid,text)',
        'public.add_proxy_attendee(uuid,text,uuid,uuid,text,text)'
    ];
    v_guarded text[] := ARRAY[
        'public.cancel_attendee_with_promotion(uuid)',
        'public.cancel_attendee_with_promotion(uuid,text)',
        'public.add_proxy_attendee(uuid,text,uuid,uuid,text,text)'
    ];
    v_no_anon_tables text[] := ARRAY[
        'public.attendee_profiles',
        'public.attendee_sessions',
        'public.events',
        'public.event_attendees',
        'public.event_interests',
        'public.event_join_requests',
        'public.event_access_requests',
        'public.event_waitlist_positions',
        'public.event_signup_field_answers',
        'public.event_hosts',
        'public.event_gallery_images'
    ];
    v_service_role_rpcs text[] := ARRAY[
        'public.create_guest_session(text,text,text)',
        'public.get_event_for_view(text,text)',
        'public.get_event_for_view(text,text,text)',
        'public.get_guest_bookings(text)',
        'public.get_guest_interests(text)',
        'public.get_guest_profile_by_session(text)',
        'public.list_public_calendar_events(timestamp with time zone)',
        'public.merge_attendee_profiles(uuid,uuid,text)',
        'public.update_guest_profile_by_session(text,text,text,text)',
        'public.cancel_attendee_with_promotion(uuid)',
        'public.cancel_attendee_with_promotion(uuid,text)',
        'public.reissue_guest_session(text)',
        'public.submit_event_access_request(uuid,text,text,text,text)',
        'public.list_event_attendees_for_view(uuid,text,text)',
        'public.list_event_interests_for_view(uuid,text,text)',
        'public.list_event_gallery_for_view(text,text,text)',
        'public.toggle_event_interest(uuid,text,text,text,uuid,uuid,text)',
        'public.get_my_join_request_for_event(uuid,text,uuid,text)',
        'public.request_or_submit_rsvp_with_custom_answer(uuid,text,text,uuid,text,text)',
        'public.add_proxy_attendee_with_custom_answer(uuid,text,uuid,uuid,text,text,text)'
    ];
BEGIN
    FOREACH v_signature IN ARRAY v_expected LOOP
        v_proc := to_regprocedure(v_signature);
        IF v_proc IS NULL THEN
            RAISE EXCEPTION 'Missing hardened function: %', v_signature;
        END IF;
        IF EXISTS (
            SELECT 1 FROM pg_proc p
            CROSS JOIN LATERAL aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) acl
            WHERE p.oid = v_proc AND acl.grantee = 0 AND acl.privilege_type = 'EXECUTE'
        ) THEN
            RAISE EXCEPTION 'Unexpected PUBLIC execute grant remains: %', v_signature;
        END IF;
    END LOOP;

    FOREACH v_signature IN ARRAY v_guarded LOOP
        v_proc := to_regprocedure(v_signature);
        SELECT upper(p.prosrc) INTO v_source FROM pg_proc p WHERE p.oid = v_proc;
        IF position('IF NOT COALESCE((' IN v_source) = 0 THEN
            RAISE EXCEPTION 'Nullable authorization guard is not fail-closed: %', v_signature;
        END IF;
    END LOOP;

    FOREACH v_signature IN ARRAY v_expected[1:12] LOOP
        v_proc := to_regprocedure(v_signature);
        IF NOT has_function_privilege('anon', v_proc, 'EXECUTE')
           OR NOT has_function_privilege('authenticated', v_proc, 'EXECUTE') THEN
            RAISE EXCEPTION 'Public page or guest RPC lost its execute grant: %', v_signature;
        END IF;
    END LOOP;

    FOREACH v_signature IN ARRAY v_service_role_rpcs LOOP
        v_proc := to_regprocedure(v_signature);
        IF v_proc IS NULL THEN
            RAISE EXCEPTION 'Missing service_role RPC: %', v_signature;
        END IF;
        IF NOT has_function_privilege('service_role', v_proc, 'EXECUTE') THEN
            RAISE EXCEPTION 'service_role lost EXECUTE privilege on %', v_signature;
        END IF;
    END LOOP;

    FOREACH v_table IN ARRAY v_no_anon_tables LOOP
        IF has_table_privilege('anon', v_table, 'SELECT')
           OR has_table_privilege('anon', v_table, 'INSERT')
           OR has_table_privilege('anon', v_table, 'UPDATE')
           OR has_table_privilege('anon', v_table, 'DELETE') THEN
            RAISE EXCEPTION 'Direct anonymous table privilege remains on %', v_table;
        END IF;
    END LOOP;

    IF has_function_privilege('anon', 'public.add_proxy_attendee(uuid,text,uuid,uuid,text,text)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.add_proxy_attendee(uuid,text,uuid,uuid,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Internal proxy helper is directly executable by API roles';
    END IF;

    IF has_function_privilege('anon', 'public.expire_guest_sessions_on_profile_claim()', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.expire_guest_sessions_on_profile_claim()', 'EXECUTE')
       OR has_function_privilege('anon', 'public.guard_claimed_profile_session_expiry()', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.guard_claimed_profile_session_expiry()', 'EXECUTE') THEN
        RAISE EXCEPTION 'Claim-expiry trigger function is directly executable by API roles';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_trigger
        WHERE tgname = 'expire_guest_sessions_on_profile_claim' AND NOT tgisinternal
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_trigger
        WHERE tgname = 'guard_claimed_profile_session_expiry' AND NOT tgisinternal
    ) THEN
        RAISE EXCEPTION 'Claim-expiry triggers are missing';
    END IF;

    SELECT upper(p.prosrc) INTO v_source
    FROM pg_proc p WHERE p.oid = to_regprocedure('public.add_proxy_attendee(uuid,text,uuid,uuid,text,text)');
    IF position('V_ACTOR_EMAIL' IN v_source) > 0 THEN
        RAISE EXCEPTION 'Proxy helper authorization still depends on JWT email';
    END IF;
    SELECT upper(p.prosrc) INTO v_source
    FROM pg_proc p WHERE p.oid = to_regprocedure('public.add_proxy_attendee_with_custom_answer(uuid,text,uuid,uuid,text,text,text)');
    IF position('V_USER_ID UUID := AUTH.UID()' IN v_source) = 0
       OR position('V_PROFILE_ID IS DISTINCT FROM P_ATTENDEE_PROFILE_ID' IN v_source) = 0 THEN
        RAISE EXCEPTION 'Proxy wrapper does not bind signed-in identity to its profile';
    END IF;

    IF has_function_privilege('anon', 'public.assert_user_has_whatsapp_link(uuid)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.assert_user_has_whatsapp_link(uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.mark_event_shared_with_me(uuid,text)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.mark_event_shared_with_me(uuid,text)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.create_notification(uuid,text,text,text,uuid,uuid,jsonb,text,text)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.create_notification(uuid,text,text,text,uuid,uuid,jsonb,text,text)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.enqueue_host_join_notification_batch(uuid,uuid,uuid,text,text)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.enqueue_host_join_notification_batch(uuid,uuid,uuid,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Internal identity helper remains directly executable by API roles';
    END IF;
    IF has_function_privilege('authenticated', 'public.get_guest_merge_eligibility(uuid,uuid,uuid)', 'EXECUTE')
       OR to_regprocedure('public.get_guest_merge_eligibility(uuid,uuid,text)') IS NULL
       OR has_function_privilege('anon', 'public.get_guest_merge_eligibility(uuid,uuid,text)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.get_guest_merge_eligibility(uuid,uuid,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Guest merge eligibility is not bound to a guest session token';
    END IF;
    IF has_function_privilege('anon', 'public.merge_attendee_profiles(uuid,uuid,text)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.merge_attendee_profiles(uuid,uuid,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Guest merge RPC is not restricted to authenticated callers';
    END IF;

    IF NOT has_function_privilege('anon', 'public.get_event_for_view(text,text)', 'EXECUTE')
       OR NOT has_function_privilege('anon', 'public.get_event_for_view(text,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Legacy or token-aware event view RPC is unavailable to public event clients';
    END IF;
    IF has_function_privilege('anon', 'public.cancel_attendee_with_promotion(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.cancel_attendee_with_promotion(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('anon', 'public.cancel_attendee_with_promotion(uuid,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Cancellation RPC grants are not limited to identity-aware callers';
    END IF;

    IF NOT has_function_privilege('anon', 'public.create_guest_session(text,text,text)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.create_guest_session(text,text,text)', 'EXECUTE')
       OR NOT has_function_privilege('anon', 'public.reissue_guest_session(text)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.reissue_guest_session(text)', 'EXECUTE')
       OR NOT has_function_privilege('anon', 'public.get_guest_profile_by_session(text)', 'EXECUTE')
       OR NOT has_function_privilege('anon', 'public.update_guest_profile_by_session(text,text,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Token-scoped guest lifecycle RPCs do not have expected guest grants';
    END IF;

    IF (SELECT p.proargnames[p.pronargs + 1:array_length(p.proargnames, 1)]
        FROM pg_proc p
        WHERE p.oid = to_regprocedure('public.get_guest_profile_by_session(text)'))
       IS DISTINCT FROM ARRAY['id', 'email', 'first_name', 'last_name', 'full_name']::text[] THEN
        RAISE EXCEPTION 'Guest profile lookup returns fields outside the safe profile allowlist';
    END IF;

    IF (SELECT p.proargnames[p.pronargs + 1:array_length(p.proargnames, 1)]
        FROM pg_proc p
        WHERE p.oid = to_regprocedure('public.update_guest_profile_by_session(text,text,text,text)'))
       IS DISTINCT FROM ARRAY['id', 'email', 'first_name', 'last_name', 'full_name']::text[] THEN
        RAISE EXCEPTION 'Guest profile update returns fields outside the safe profile allowlist';
    END IF;

    SELECT upper(p.prosrc) INTO v_source
    FROM pg_proc p WHERE p.oid = to_regprocedure('public.is_event_host(uuid,uuid)');
    IF position('P_USER_ID = AUTH.UID()' IN v_source) = 0 THEN
        RAISE EXCEPTION 'Event-host relationship helper does not constrain caller-supplied user id';
    END IF;
    SELECT upper(p.prosrc) INTO v_source
    FROM pg_proc p WHERE p.oid = to_regprocedure('public.is_event_shared_with_user_active(uuid,uuid)');
    IF position('P_USER_ID IS DISTINCT FROM AUTH.UID()' IN v_source) = 0 THEN
        RAISE EXCEPTION 'Event-share relationship helper does not constrain caller-supplied user id';
    END IF;

    SELECT upper(p.prosrc) INTO v_source
    FROM pg_proc p WHERE p.oid = to_regprocedure('public.get_event_for_view(text,text,text)');
    IF position('CASE WHEN V_IS_HOST THEN V_EVENT.ACCESS_CODE END' IN v_source) = 0
       OR position('CASE WHEN V_IS_HOST THEN V_EVENT.HOST_USER_ID END' IN v_source) = 0
       OR position('V_CAN_VIEW_EXACT_LOCATION' IN v_source) = 0 THEN
        RAISE EXCEPTION 'Public event RPC does not gate exact location, access code, and host identity';
    END IF;
    SELECT upper(p.prosrc) INTO v_source
    FROM pg_proc p WHERE p.oid = to_regprocedure('public.list_public_calendar_events(timestamp with time zone)');
    IF position('NULL::TEXT AS LOCATION_TEXT' IN v_source) = 0
       OR position('NULL::TEXT AS ACCESS_CODE' IN v_source) = 0 THEN
        RAISE EXCEPTION 'Public calendar RPC does not redact exact location and access code';
    END IF;
    SELECT upper(p.prosrc) INTO v_source
    FROM pg_proc p WHERE p.oid = to_regprocedure('public.get_event_for_view(text,text)');
    IF position('PUBLIC.GET_EVENT_FOR_VIEW(P_SLUG, P_ACCESS_CODE, NULL::TEXT)' IN v_source) = 0 THEN
        RAISE EXCEPTION 'Legacy event view RPC does not use the hardened projection';
    END IF;
END;
$check$;
