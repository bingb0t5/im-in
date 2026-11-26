-- Run with psql against a disposable database after applying
-- 20261126110000_guest_data_access_hardening.sql.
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
    FROM pg_proc p WHERE p.oid = to_regprocedure('public.get_event_for_view(text,text,text)');
    IF position('CASE WHEN V_IS_HOST THEN V_EVENT.ACCESS_CODE END' IN v_source) = 0
       OR position('CASE WHEN V_IS_HOST THEN V_EVENT.HOST_USER_ID END' IN v_source) = 0 THEN
        RAISE EXCEPTION 'Public event RPC does not host-gate access code and host identity';
    END IF;
END;
$check$;
