-- Restores the 20261129120000 body and grants of cancel_attendee_with_promotion(uuid, text).
CREATE OR REPLACE FUNCTION public.cancel_attendee_with_promotion(p_attendee_id uuid, p_session_token text)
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
    v_added_by_attendee_profile_id UUID;
    v_guest_email TEXT;
    v_host_user_id UUID;
    v_next_waitlist_id UUID;
    v_session_profile_id UUID;
BEGIN
    v_actor_uid := auth.uid();
    v_actor_email := lower(coalesce(auth.jwt() ->> 'email', ''));

    SELECT
        ea.event_id,
        ea.status,
        ea.user_id,
        ea.attendee_profile_id,
        ea.added_by_attendee_profile_id,
        lower(ea.guest_email)
    INTO
        v_event_id,
        v_status,
        v_user_id,
        v_attendee_profile_id,
        v_added_by_attendee_profile_id,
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

    IF nullif(trim(coalesce(p_session_token, '')), '') IS NOT NULL THEN
        SELECT s.attendee_profile_id
        INTO v_session_profile_id
        FROM public.attendee_sessions s
        JOIN public.attendee_profiles ap ON ap.id = s.attendee_profile_id
        WHERE s.token = trim(p_session_token)
          AND s.expires_at > now()
          AND ap.user_id IS NULL
          AND ap.lalo_user_id IS NULL
          AND ap.whatsapp_verified_at IS NULL
        LIMIT 1;
    END IF;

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
        (v_session_profile_id IS NOT NULL AND (
            v_session_profile_id = v_attendee_profile_id
            OR v_session_profile_id = v_added_by_attendee_profile_id
        ))
    ), false) THEN
        RETURN json_build_object('error', 'Not authorized to cancel this RSVP');
    END IF;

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

REVOKE ALL ON FUNCTION public.cancel_attendee_with_promotion(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_attendee_with_promotion(uuid, text) TO anon, authenticated, service_role;
