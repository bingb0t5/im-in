-- Post-rollback assertions for 20261129120000_guest_preserving_access_hardening.sql
\set ON_ERROR_STOP on
DO $rollback_check$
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
END;
$rollback_check$;
