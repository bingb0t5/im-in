-- Guest data access hardening: constrain signed-in profile and session access.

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

CREATE POLICY "Signed-in users read own and hosted guest profiles"
ON public.attendee_profiles
FOR SELECT TO authenticated
USING (
    user_id = (SELECT auth.uid())
    OR (
        user_id IS NULL
        AND lower(email) = lower(COALESCE((SELECT auth.jwt() ->> 'email'), ''))
    )
    OR EXISTS (
        SELECT 1
        FROM public.event_attendees ea
        WHERE ea.attendee_profile_id = attendee_profiles.id
          AND public.is_event_host(ea.event_id, (SELECT auth.uid()))
    )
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

COMMIT;
