-- Guest data access hardening: token-scoped access to a guest's own profile.
-- These additive functions precede the separately coordinated anonymous ACL
-- lock-down. They intentionally do not expose profile lookup by email or id.

CREATE OR REPLACE FUNCTION public.get_guest_profile_by_session(
  p_session_token text
) RETURNS SETOF public.attendee_profiles
LANGUAGE sql
SECURITY DEFINER
VOLATILE
SET search_path = pg_catalog, public
AS $function$
  SELECT ap.*
  FROM public.attendee_sessions AS s
  JOIN public.attendee_profiles AS ap ON ap.id = s.attendee_profile_id
  WHERE s.token = nullif(trim(p_session_token), '')
    AND s.expires_at > pg_catalog.clock_timestamp()
  LIMIT 1;
$function$;

CREATE OR REPLACE FUNCTION public.create_guest_session(
  p_first_name text,
  p_last_name text DEFAULT NULL,
  p_email text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_profile public.attendee_profiles%ROWTYPE;
  v_email text := nullif(lower(trim(coalesce(p_email, ''))), '');
  v_session_token text := pg_catalog.replace(
    pg_catalog.gen_random_uuid()::text || pg_catalog.gen_random_uuid()::text,
    '-', ''
  );
  v_expires_at timestamptz := pg_catalog.clock_timestamp() + interval '30 days';
BEGIN
  IF nullif(trim(coalesce(p_first_name, '')), '') IS NULL THEN
    RAISE EXCEPTION 'First name is required';
  END IF;
  IF length(trim(p_first_name)) > 120 OR length(trim(coalesce(p_last_name, ''))) > 120 THEN
    RAISE EXCEPTION 'Name is too long';
  END IF;

  -- Never attach an unauthenticated caller to an existing profile by email.
  -- If the requested address is already in use, keep booking available with a
  -- synthetic profile address; the RSVP's submitted email remains separate.
  IF v_email IS NOT NULL AND NOT EXISTS (
    SELECT 1
    FROM public.attendee_profiles AS existing
    WHERE lower(existing.email) = v_email
  ) THEN
    INSERT INTO public.attendee_profiles (email, first_name, last_name, user_id)
    VALUES (v_email, trim(p_first_name), nullif(trim(coalesce(p_last_name, '')), ''), NULL)
    ON CONFLICT (email) DO NOTHING
    RETURNING * INTO v_profile;
  END IF;

  IF v_profile.id IS NULL THEN
    INSERT INTO public.attendee_profiles (email, first_name, last_name, user_id)
    VALUES (
      'guest+' || pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', '') || '@guest.im-in.local',
      trim(p_first_name),
      nullif(trim(coalesce(p_last_name, '')), ''),
      NULL
    )
    RETURNING * INTO v_profile;
  END IF;

  INSERT INTO public.attendee_sessions (attendee_profile_id, token, expires_at)
  VALUES (v_profile.id, v_session_token, v_expires_at);

  RETURN pg_catalog.jsonb_build_object(
    'token', v_session_token,
    'profile', pg_catalog.to_jsonb(v_profile)
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.update_guest_profile_by_session(
  p_session_token text,
  p_first_name text DEFAULT NULL,
  p_last_name text DEFAULT NULL,
  p_email text DEFAULT NULL
) RETURNS public.attendee_profiles
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_profile_id uuid;
  v_profile public.attendee_profiles%ROWTYPE;
  v_email text := nullif(lower(trim(coalesce(p_email, ''))), '');
BEGIN
  SELECT s.attendee_profile_id
  INTO v_profile_id
  FROM public.attendee_sessions AS s
  WHERE s.token = nullif(trim(p_session_token), '')
    AND s.expires_at > pg_catalog.clock_timestamp()
  LIMIT 1
  FOR UPDATE;

  IF v_profile_id IS NULL THEN
    RAISE EXCEPTION 'Guest session is invalid or expired';
  END IF;

  IF nullif(trim(coalesce(p_first_name, '')), '') IS NOT NULL
     AND length(trim(p_first_name)) > 120 THEN
    RAISE EXCEPTION 'First name is too long';
  END IF;
  IF p_last_name IS NOT NULL AND length(trim(p_last_name)) > 120 THEN
    RAISE EXCEPTION 'Last name is too long';
  END IF;

  IF v_email IS NOT NULL AND EXISTS (
    SELECT 1
    FROM public.attendee_profiles AS other_profile
    WHERE lower(other_profile.email) = v_email
      AND other_profile.id <> v_profile_id
  ) THEN
    RAISE EXCEPTION 'Email is already associated with another profile';
  END IF;

  UPDATE public.attendee_profiles AS ap
  SET first_name = coalesce(nullif(trim(coalesce(p_first_name, '')), ''), ap.first_name),
      last_name = CASE WHEN p_last_name IS NULL THEN ap.last_name ELSE nullif(trim(p_last_name), '') END,
      email = coalesce(v_email, ap.email),
      updated_at = pg_catalog.clock_timestamp()
  WHERE ap.id = v_profile_id
    AND ap.user_id IS NULL
  RETURNING ap.* INTO v_profile;

  IF v_profile.id IS NULL THEN
    RAISE EXCEPTION 'Guest profile is no longer unclaimed';
  END IF;
  RETURN v_profile;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_guest_profile_by_session(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.create_guest_session(text, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.update_guest_profile_by_session(text, text, text, text) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.get_guest_profile_by_session(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_guest_session(text, text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.update_guest_profile_by_session(text, text, text, text) TO anon, authenticated;
