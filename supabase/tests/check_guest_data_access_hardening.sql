-- guest data access hardening
\set ON_ERROR_STOP on
DO $check$
DECLARE
    v_signature text;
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
        'public.cancel_attendee_with_promotion(uuid)',
        'public.cancel_attendee_with_promotion(uuid,text)',
        'public.add_proxy_attendee(uuid,text,uuid,uuid,text,text)'
    ];
    v_guarded text[] := ARRAY[
        'public.cancel_attendee_with_promotion(uuid)',
        'public.cancel_attendee_with_promotion(uuid,text)',
        'public.add_proxy_attendee(uuid,text,uuid,uuid,text,text)'
    ];
BEGIN
    FOREACH v_signature IN ARRAY v_expected LOOP
        v_proc := to_regprocedure(v_signature);
        IF v_proc IS NULL THEN
            RAISE EXCEPTION 'Missing hardened function: %', v_signature;
        END IF;
    END LOOP;

    FOREACH v_signature IN ARRAY v_guarded LOOP
        v_proc := to_regprocedure(v_signature);
        SELECT upper(p.prosrc) INTO v_source FROM pg_proc p WHERE p.oid = v_proc;
        IF position('IF NOT COALESCE((' IN v_source) = 0 THEN
            RAISE EXCEPTION 'Nullable authorization guard is not fail-closed: %', v_signature;
        END IF;
    END LOOP;

    FOREACH v_signature IN ARRAY v_expected[1:8] LOOP
        v_proc := to_regprocedure(v_signature);
        IF NOT has_function_privilege('anon', v_proc, 'EXECUTE')
           OR NOT has_function_privilege('authenticated', v_proc, 'EXECUTE') THEN
            RAISE EXCEPTION 'Public page or signed-in RPC lost its execute grant: %', v_signature;
        END IF;
        IF EXISTS (
            SELECT 1 FROM pg_proc p
            CROSS JOIN LATERAL aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) acl
            WHERE p.oid = v_proc AND acl.grantee = 0 AND acl.privilege_type = 'EXECUTE'
        ) THEN
            RAISE EXCEPTION 'Unexpected PUBLIC execute grant remains: %', v_signature;
        END IF;
    END LOOP;

    IF has_function_privilege('anon', 'public.add_proxy_attendee(uuid,text,uuid,uuid,text,text)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.add_proxy_attendee(uuid,text,uuid,uuid,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Internal proxy helper is directly executable by API roles';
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
       OR position('CASE WHEN V_IS_HOST THEN V_EVENT.HOST_USER_ID END' IN v_source) = 0 THEN
        RAISE EXCEPTION 'Public event RPC does not host-gate access code and host identity';
    END IF;
END;
$check$;
