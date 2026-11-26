-- guest data access hardening
CREATE OR REPLACE FUNCTION public.add_proxy_attendee_with_custom_answer(
    p_event_id uuid, p_proxy_name text, p_attendee_profile_id uuid,
    p_user_id uuid DEFAULT NULL, p_owner_email text DEFAULT NULL,
    p_session_token text DEFAULT NULL, p_custom_join_answer text DEFAULT NULL
) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_is_host boolean := false;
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
        v_is_host := public.is_event_host(p_event_id, v_user_id);
        IF v_is_host THEN
            SELECT ap.* INTO v_profile
            FROM public.attendee_profiles ap
            WHERE ap.id = p_attendee_profile_id;
        ELSE
            SELECT ap.* INTO v_profile
            FROM public.attendee_profiles ap
            WHERE ap.id = p_attendee_profile_id
              AND ap.user_id = v_user_id;
        END IF;
        v_profile_id := v_profile.id;
        IF v_profile_id IS NULL THEN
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
    IF nullif(trim(coalesce(p_proxy_name, '')), '') IS NULL THEN
        RETURN json_build_object('error', 'Missing required proxy RSVP input');
    END IF;
    SELECT e.custom_join_field_config INTO v_field_config
    FROM public.events e
    WHERE e.id = p_event_id AND e.status = 'scheduled'
      AND coalesce(e.participation_mode, 'rsvp') = 'rsvp';
    IF NOT FOUND THEN RETURN json_build_object('error', 'Event not found'); END IF;
    IF jsonb_typeof(v_field_config) = 'object' THEN
        v_field_enabled := coalesce((v_field_config ->> 'enabled')::boolean, false);
        v_field_required := coalesce((v_field_config ->> 'required')::boolean, false);
        v_field_type := lower(coalesce(v_field_config ->> 'type', 'text'));
        v_field_label := nullif(trim(coalesce(v_field_config ->> 'label', '')), '');
    END IF;
    IF v_field_enabled THEN
        IF v_field_required AND v_answer IS NULL THEN
            RETURN json_build_object('error', coalesce(v_field_label, 'This field') || ' is required');
        END IF;
        IF v_answer IS NOT NULL AND v_field_type = 'number'
           AND v_answer !~ '^-?[0-9]+(\.[0-9]+)?$' THEN
            RETURN json_build_object('error', 'Please enter a valid number');
        END IF;
        IF v_answer IS NOT NULL AND v_field_type = 'select' AND NOT EXISTS (
            SELECT 1
            FROM jsonb_array_elements_text(coalesce(v_field_config -> 'options', '[]'::jsonb)) o(value)
            WHERE lower(trim(o.value)) = lower(v_answer)
        ) THEN
            RETURN json_build_object('error', 'Please choose one of the provided options');
        END IF;
    ELSE
        v_answer := NULL;
    END IF;
    v_result := public.add_proxy_attendee(
        p_event_id, p_proxy_name, v_profile_id,
        CASE WHEN v_user_id IS NOT NULL THEN v_user_id ELSE NULL END,
        v_owner_email, p_session_token
    );
    IF coalesce(v_result ->> 'error', '') <> '' OR v_answer IS NULL THEN RETURN v_result; END IF;
    BEGIN
        v_attendee_id := nullif(v_result ->> 'attendee_id', '')::uuid;
    EXCEPTION WHEN OTHERS THEN
        v_attendee_id := NULL;
    END;
    BEGIN
        v_request_id := nullif(v_result ->> 'request_id', '')::uuid;
    EXCEPTION WHEN OTHERS THEN
        v_request_id := NULL;
    END;
    IF v_attendee_id IS NOT NULL THEN
        INSERT INTO public.event_signup_field_answers(event_id, event_attendee_id, answer_value, field_label_snapshot)
        VALUES (p_event_id, v_attendee_id, v_answer, v_field_label)
        ON CONFLICT(event_attendee_id) DO UPDATE
        SET answer_value = EXCLUDED.answer_value,
            field_label_snapshot = EXCLUDED.field_label_snapshot,
            updated_at = now();
    END IF;
    IF v_request_id IS NOT NULL THEN
        INSERT INTO public.event_signup_field_answers(event_id, event_join_request_id, answer_value, field_label_snapshot)
        VALUES (p_event_id, v_request_id, v_answer, v_field_label)
        ON CONFLICT(event_join_request_id) DO UPDATE
        SET answer_value = EXCLUDED.answer_value,
            field_label_snapshot = EXCLUDED.field_label_snapshot,
            updated_at = now();
    END IF;
    RETURN v_result;
EXCEPTION WHEN OTHERS THEN
    RETURN json_build_object('error', SQLERRM);
END;
$function$;

REVOKE ALL ON FUNCTION public.add_proxy_attendee_with_custom_answer(uuid, text, uuid, uuid, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.add_proxy_attendee_with_custom_answer(uuid, text, uuid, uuid, text, text, text) TO anon, authenticated, service_role;
