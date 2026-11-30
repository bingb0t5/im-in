-- Post-rollback assertions for 20261129120000_guest_preserving_access_hardening.sql
\set ON_ERROR_STOP on
DO $rollback_check$
DECLARE
    v_signature text;
    v_table text;
    v_proc oid;
    v_args text;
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
        'public.cancel_attendee_with_promotion(uuid,text)'
    ];
    v_restored_anon_tables text[] := ARRAY[
        'public.event_access_requests',
        'public.event_gallery_images',
        'public.event_hosts',
        'public.event_interests',
        'public.event_join_requests',
        'public.event_signup_field_answers',
        'public.event_waitlist_positions'
    ];
    v_locked_anon_tables text[] := ARRAY[
        'public.attendee_profiles',
        'public.attendee_sessions',
        'public.events',
        'public.event_attendees'
    ];
BEGIN
    IF to_regprocedure('public.reissue_guest_session(text)') IS NOT NULL THEN
        RAISE EXCEPTION 'Rollback left reissue_guest_session installed';
    END IF;
    IF to_regprocedure('public.submit_event_access_request(uuid,text,text,text,text)') IS NOT NULL THEN
        RAISE EXCEPTION 'Rollback left submit_event_access_request installed';
    END IF;
    IF to_regprocedure('public.expire_guest_sessions_on_profile_claim()') IS NOT NULL
       OR to_regprocedure('public.guard_claimed_profile_session_expiry()') IS NOT NULL THEN
        RAISE EXCEPTION 'Rollback left claim-expiry trigger functions installed';
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_trigger
        WHERE tgname IN ('expire_guest_sessions_on_profile_claim', 'guard_claimed_profile_session_expiry')
          AND NOT tgisinternal
    ) THEN
        RAISE EXCEPTION 'Rollback left claim-expiry triggers installed';
    END IF;
    IF NOT has_function_privilege('anon', 'public.create_guest_session(text,text,text)', 'EXECUTE')
       OR NOT has_function_privilege('anon', 'public.get_guest_profile_by_session(text)', 'EXECUTE')
       OR NOT has_function_privilege('anon', 'public.update_guest_profile_by_session(text,text,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Rollback did not preserve guest lifecycle RPC grants';
    END IF;
    IF has_function_privilege('anon', 'public.merge_attendee_profiles(uuid,uuid,text)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.merge_attendee_profiles(uuid,uuid,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Rollback did not preserve authenticated-only merge grants';
    END IF;
    IF has_function_privilege('anon', 'public.cancel_attendee_with_promotion(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.cancel_attendee_with_promotion(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('anon', 'public.cancel_attendee_with_promotion(uuid,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Rollback did not preserve cancellation RPC grants';
    END IF;

    v_args := pg_get_function_arguments(to_regprocedure('public.cancel_attendee_with_promotion(uuid,text)'));
    IF position('DEFAULT NULL' IN upper(coalesce(v_args, ''))) = 0 THEN
        RAISE EXCEPTION 'Rollback did not restore DEFAULT NULL on cancel_attendee_with_promotion(uuid,text): %', v_args;
    END IF;

    FOREACH v_signature IN ARRAY v_service_role_rpcs LOOP
        v_proc := to_regprocedure(v_signature);
        IF v_proc IS NULL OR NOT has_function_privilege('service_role', v_proc, 'EXECUTE') THEN
            RAISE EXCEPTION 'Rollback lost service_role EXECUTE privilege on %', v_signature;
        END IF;
    END LOOP;

    FOREACH v_table IN ARRAY v_restored_anon_tables LOOP
        IF NOT (
            has_table_privilege('anon', v_table, 'SELECT')
            AND has_table_privilege('anon', v_table, 'INSERT')
            AND has_table_privilege('anon', v_table, 'UPDATE')
            AND has_table_privilege('anon', v_table, 'DELETE')
        ) THEN
            RAISE EXCEPTION 'Rollback did not restore pre-20261129120000 anon table privileges on %', v_table;
        END IF;
    END LOOP;

    FOREACH v_table IN ARRAY v_locked_anon_tables LOOP
        IF has_table_privilege('anon', v_table, 'SELECT')
           OR has_table_privilege('anon', v_table, 'INSERT')
           OR has_table_privilege('anon', v_table, 'UPDATE')
           OR has_table_privilege('anon', v_table, 'DELETE') THEN
            RAISE EXCEPTION 'Rollback unexpectedly granted anon table privileges on %', v_table;
        END IF;
    END LOOP;
END;
$rollback_check$;
