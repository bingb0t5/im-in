\set ON_ERROR_STOP on
DO $rollback_check$
DECLARE
    v_source text;
BEGIN
    IF to_regprocedure('public.get_event_for_view(text,text)') IS NOT NULL THEN
        RAISE EXCEPTION 'Rollback left the compatibility overload installed';
    END IF;
    IF pg_get_function_result('public.get_guest_profile_by_session(text)'::regprocedure)
       <> 'SETOF attendee_profiles' THEN
        RAISE EXCEPTION 'Guest lookup return type was not restored';
    END IF;

    SELECT upper(prosrc) INTO v_source
    FROM pg_proc
    WHERE oid = 'public.get_event_for_view(text,text,text)'::regprocedure;
    IF position('V_VISIBILITY = ''SEMI_PUBLIC'' AND NOT V_CAN_VIEW_FULL' IN v_source) = 0 THEN
        RAISE EXCEPTION 'Integration event function body was not restored';
    END IF;

    SELECT upper(prosrc) INTO v_source
    FROM pg_proc
    WHERE oid = 'public.get_guest_profile_by_session(text)'::regprocedure;
    IF position('SELECT AP.*' IN v_source) = 0 OR position('AP.USER_ID IS NULL' IN v_source) > 0 THEN
        RAISE EXCEPTION 'Integration guest lookup body was not restored';
    END IF;

    IF has_function_privilege('anon', 'public.merge_attendee_profiles(uuid,uuid,text)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.merge_attendee_profiles(uuid,uuid,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Integration merge grants were not restored';
    END IF;
    IF NOT has_function_privilege('anon', 'public.cancel_attendee_with_promotion(uuid,text)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.cancel_attendee_with_promotion(uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Baseline cancellation grants changed';
    END IF;
END;
$rollback_check$;
