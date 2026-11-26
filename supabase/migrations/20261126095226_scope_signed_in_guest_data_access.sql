-- guest data access hardening

BEGIN;

DROP POLICY IF EXISTS "Allow profile lookup by email" ON public.attendee_profiles;
DROP POLICY IF EXISTS "Allow profile management" ON public.attendee_profiles;
DROP POLICY IF EXISTS "Profiles updatable by anyone" ON public.attendee_profiles;
DROP POLICY IF EXISTS "Profiles viewable by anyone" ON public.attendee_profiles;
DROP POLICY IF EXISTS "Public can create profiles" ON public.attendee_profiles;
DROP POLICY IF EXISTS "Allow session creation" ON public.attendee_sessions;
DROP POLICY IF EXISTS "Allow session lookup" ON public.attendee_sessions;
DROP POLICY IF EXISTS "Public can create sessions" ON public.attendee_sessions;
DROP POLICY IF EXISTS "Sessions viewable by anyone" ON public.attendee_sessions;

ALTER TABLE public.attendee_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendee_sessions ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.attendee_profiles FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.attendee_sessions FROM PUBLIC, anon, authenticated;

GRANT SELECT, INSERT, UPDATE ON TABLE public.attendee_profiles TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.attendee_sessions TO authenticated;

CREATE OR REPLACE FUNCTION public.user_hosts_attendee_profile(p_profile_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
    SELECT auth.uid() IS NOT NULL AND EXISTS (
        SELECT 1
        FROM public.event_attendees ea
        WHERE ea.attendee_profile_id = p_profile_id
          AND public.is_event_host(ea.event_id, auth.uid())
    );
$function$;

REVOKE ALL ON FUNCTION public.user_hosts_attendee_profile(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.user_hosts_attendee_profile(UUID) TO authenticated;

CREATE POLICY "Signed-in users read own and hosted guest profiles"
ON public.attendee_profiles
FOR SELECT TO authenticated
USING (
    user_id = (SELECT auth.uid())
    OR (
        user_id IS NULL
        AND lower(email) = lower(COALESCE((SELECT auth.jwt() ->> 'email'), ''))
    )
    OR (SELECT public.user_hosts_attendee_profile(attendee_profiles.id))
);

CREATE POLICY "Signed-in users insert own profiles"
ON public.attendee_profiles
FOR INSERT TO authenticated
WITH CHECK (user_id = (SELECT auth.uid()));

CREATE POLICY "Signed-in users update own profiles"
ON public.attendee_profiles
FOR UPDATE TO authenticated
USING (
    user_id = (SELECT auth.uid())
    OR (
        user_id IS NULL
        AND lower(email) = lower(COALESCE((SELECT auth.jwt() ->> 'email'), ''))
    )
)
WITH CHECK (user_id = (SELECT auth.uid()));

CREATE POLICY "Signed-in users read own sessions"
ON public.attendee_sessions
FOR SELECT TO authenticated
USING (
    EXISTS (
        SELECT 1
        FROM public.attendee_profiles ap
        WHERE ap.id = attendee_sessions.attendee_profile_id
          AND (
              ap.user_id = (SELECT auth.uid())
              OR (
                  ap.user_id IS NULL
                  AND lower(ap.email) = lower(COALESCE((SELECT auth.jwt() ->> 'email'), ''))
              )
          )
    )
);

CREATE POLICY "Signed-in users create own sessions"
ON public.attendee_sessions
FOR INSERT TO authenticated
WITH CHECK (
    EXISTS (
        SELECT 1
        FROM public.attendee_profiles ap
        WHERE ap.id = attendee_sessions.attendee_profile_id
          AND (
              ap.user_id = (SELECT auth.uid())
              OR (
                  ap.user_id IS NULL
                  AND lower(ap.email) = lower(COALESCE((SELECT auth.jwt() ->> 'email'), ''))
              )
          )
    )
);

CREATE POLICY "Signed-in users update own sessions"
ON public.attendee_sessions
FOR UPDATE TO authenticated
USING (
    EXISTS (
        SELECT 1
        FROM public.attendee_profiles ap
        WHERE ap.id = attendee_sessions.attendee_profile_id
          AND (
              ap.user_id = (SELECT auth.uid())
              OR (
                  ap.user_id IS NULL
                  AND lower(ap.email) = lower(COALESCE((SELECT auth.jwt() ->> 'email'), ''))
              )
          )
    )
)
WITH CHECK (
    EXISTS (
        SELECT 1
        FROM public.attendee_profiles ap
        WHERE ap.id = attendee_sessions.attendee_profile_id
          AND (
              ap.user_id = (SELECT auth.uid())
              OR (
                  ap.user_id IS NULL
                  AND lower(ap.email) = lower(COALESCE((SELECT auth.jwt() ->> 'email'), ''))
              )
          )
    )
);

CREATE POLICY "Signed-in users delete own sessions"
ON public.attendee_sessions
FOR DELETE TO authenticated
USING (
    EXISTS (
        SELECT 1
        FROM public.attendee_profiles ap
        WHERE ap.id = attendee_sessions.attendee_profile_id
          AND (
              ap.user_id = (SELECT auth.uid())
              OR (
                  ap.user_id IS NULL
                  AND lower(ap.email) = lower(COALESCE((SELECT auth.jwt() ->> 'email'), ''))
              )
          )
    )
);

CREATE OR REPLACE FUNCTION public.host_lookup_user_by_email_secure(
    p_event_id UUID,
    p_email TEXT
) RETURNS TABLE (user_id UUID, display_name TEXT)
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public
AS $function$
BEGIN
    IF p_event_id IS NULL OR auth.uid() IS NULL
       OR NOT public.is_event_host(p_event_id, auth.uid()) THEN
        RAISE EXCEPTION 'Not authorized to look up users';
    END IF;

    RETURN QUERY
    SELECT ap.user_id,
           COALESCE(NULLIF(trim(ap.full_name), ''), 'Community member')
    FROM public.attendee_profiles ap
    WHERE ap.user_id IS NOT NULL
      AND lower(trim(ap.email)) = lower(trim(COALESCE(p_email, '')))
    LIMIT 1;
END;
$function$;

REVOKE ALL ON FUNCTION public.host_lookup_user_by_email_secure(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.host_lookup_user_by_email_secure(UUID, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.host_list_event_cohosts_contact_secure(
    p_event_id UUID
) RETURNS TABLE (user_id UUID, display_name TEXT, whatsapp_number TEXT)
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public
AS $function$
BEGIN
    IF p_event_id IS NULL OR auth.uid() IS NULL
       OR NOT public.is_event_host(p_event_id, auth.uid()) THEN
        RAISE EXCEPTION 'Not authorized to list event co-host contact details';
    END IF;

    RETURN QUERY
    WITH event_host_users AS (
        SELECT eh.user_id, eh.created_at
        FROM public.event_hosts eh
        WHERE eh.event_id = p_event_id
        UNION
        SELECT e.host_user_id, e.created_at
        FROM public.events e
        WHERE e.id = p_event_id AND e.host_user_id IS NOT NULL
    )
    SELECT ehu.user_id,
           COALESCE(
               NULLIF(trim(ap.full_name), ''),
               NULLIF(trim(concat_ws(' ', ap.first_name, ap.last_name)), ''),
               'Host'
           ),
           ap.whatsapp_number
    FROM event_host_users ehu
    LEFT JOIN public.attendee_profiles ap ON ap.user_id = ehu.user_id
    ORDER BY ehu.created_at, ehu.user_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.host_list_event_cohosts_contact_secure(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.host_list_event_cohosts_contact_secure(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.merge_attendee_profiles(
    p_source_profile_id UUID,
    p_target_profile_id UUID,
    p_session_token TEXT DEFAULT NULL
) RETURNS public.attendee_profiles AS $function$
DECLARE
    v_source public.attendee_profiles%ROWTYPE;
    v_target public.attendee_profiles%ROWTYPE;
    v_source_authorized BOOLEAN := false;
    v_target_authorized BOOLEAN := false;
    v_verified_email TEXT;
    v_source_name TEXT;
    v_target_name TEXT;
BEGIN
    IF p_source_profile_id IS NULL OR p_target_profile_id IS NULL THEN
        RAISE EXCEPTION 'Missing profile ids';
    END IF;

    SELECT * INTO v_source FROM public.attendee_profiles
    WHERE id = p_source_profile_id FOR UPDATE;
    SELECT * INTO v_target FROM public.attendee_profiles
    WHERE id = p_target_profile_id FOR UPDATE;

    IF v_source.id IS NULL OR v_target.id IS NULL THEN
        RAISE EXCEPTION 'Profile not found';
    END IF;

    IF auth.uid() IS NOT NULL THEN
        SELECT u.email INTO v_verified_email
        FROM auth.users u
        WHERE u.id = auth.uid() AND u.email_confirmed_at IS NOT NULL;
    END IF;

    SELECT (
        v_source.user_id = auth.uid()
        OR (v_source.user_id IS NULL AND v_verified_email IS NOT NULL
            AND lower(trim(v_source.email)) = lower(trim(v_verified_email)))
        OR (nullif(trim(coalesce(p_session_token, '')), '') IS NOT NULL AND EXISTS (
            SELECT 1 FROM public.attendee_sessions s
            WHERE s.token = trim(p_session_token) AND s.expires_at > now()
              AND s.attendee_profile_id = p_source_profile_id
        ))
    ) INTO v_source_authorized;

    SELECT (
        v_target.user_id = auth.uid()
        OR (v_target.user_id IS NULL AND v_verified_email IS NOT NULL
            AND lower(trim(v_target.email)) = lower(trim(v_verified_email)))
        OR (nullif(trim(coalesce(p_session_token, '')), '') IS NOT NULL AND EXISTS (
            SELECT 1 FROM public.attendee_sessions s
            WHERE s.token = trim(p_session_token) AND s.expires_at > now()
              AND s.attendee_profile_id = p_target_profile_id
        ))
    ) INTO v_target_authorized;

    IF NOT coalesce(v_source_authorized, false) OR NOT coalesce(v_target_authorized, false) THEN
        RAISE EXCEPTION 'Not authorized to merge these profiles';
    END IF;

    IF p_source_profile_id = p_target_profile_id THEN
        RETURN v_target;
    END IF;

    v_source_name := trim(concat_ws(' ', v_source.first_name, v_source.last_name));
    v_target_name := trim(concat_ws(' ', v_target.first_name, v_target.last_name));

    DELETE FROM public.event_interests src
    WHERE src.attendee_profile_id = p_source_profile_id
      AND EXISTS (
        SELECT 1 FROM public.event_interests tgt
        WHERE tgt.attendee_profile_id = p_target_profile_id AND tgt.event_id = src.event_id
      );

    DELETE FROM public.event_join_requests src
    WHERE src.attendee_profile_id = p_source_profile_id AND src.status = 'pending'
      AND EXISTS (
        SELECT 1 FROM public.event_join_requests tgt
        WHERE tgt.attendee_profile_id = p_target_profile_id
          AND tgt.event_id = src.event_id AND tgt.status = 'pending'
      );

    UPDATE public.event_attendees SET attendee_profile_id = p_target_profile_id
    WHERE attendee_profile_id = p_source_profile_id;
    UPDATE public.event_attendees SET added_by_attendee_profile_id = p_target_profile_id
    WHERE added_by_attendee_profile_id = p_source_profile_id;
    UPDATE public.event_interests SET attendee_profile_id = p_target_profile_id
    WHERE attendee_profile_id = p_source_profile_id;
    UPDATE public.event_join_requests SET attendee_profile_id = p_target_profile_id
    WHERE attendee_profile_id = p_source_profile_id;
    UPDATE public.event_access_requests SET requester_attendee_profile_id = p_target_profile_id
    WHERE requester_attendee_profile_id = p_source_profile_id;
    UPDATE public.attendee_sessions SET attendee_profile_id = p_target_profile_id
    WHERE attendee_profile_id = p_source_profile_id;

    UPDATE public.attendee_profiles
    SET user_id = COALESCE(v_target.user_id, v_source.user_id),
        email = COALESCE(nullif(trim(coalesce(v_target.email, '')), ''), nullif(trim(coalesce(v_source.email, '')), '')),
        first_name = CASE WHEN v_target_name = '' AND v_source_name <> '' THEN v_source.first_name ELSE v_target.first_name END,
        last_name = CASE WHEN v_target_name = '' AND v_source_name <> '' THEN v_source.last_name ELSE v_target.last_name END,
        auth_provider = COALESCE(nullif(trim(coalesce(v_target.auth_provider, '')), ''), nullif(trim(coalesce(v_source.auth_provider, '')), '')),
        lalo_user_id = COALESCE(v_target.lalo_user_id, v_source.lalo_user_id),
        whatsapp_number = COALESCE(nullif(trim(coalesce(v_target.whatsapp_number, '')), ''), nullif(trim(coalesce(v_source.whatsapp_number, '')), '')),
        whatsapp_verified_at = COALESCE(v_target.whatsapp_verified_at, v_source.whatsapp_verified_at),
        updated_at = now()
    WHERE id = p_target_profile_id
    RETURNING * INTO v_target;

    DELETE FROM public.attendee_profiles WHERE id = p_source_profile_id;
    RETURN v_target;
END;
$function$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog;

REVOKE ALL ON FUNCTION public.merge_attendee_profiles(UUID, UUID, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.merge_attendee_profiles(UUID, UUID, TEXT) TO anon, authenticated;

COMMIT;
