#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
migration="$repo_root/supabase/migrations/20261126095226_scope_signed_in_guest_data_access.sql"
merge_revoke_migration="$repo_root/supabase/migrations/20261126130000_infra_merge_anon_revoke.sql"
container="im-in-guest-access-check-$$"

command -v docker >/dev/null || { echo "docker is required" >&2; exit 2; }
docker image inspect postgres:16 >/dev/null 2>&1 || {
  echo "postgres:16 image is required locally; this check does not pull images" >&2
  exit 2
}

cleanup() {
  docker rm -f "$container" >/dev/null 2>&1 || true
}
trap cleanup EXIT

docker run --rm -d --name "$container" \
  -e POSTGRES_PASSWORD=local-only \
  postgres:16 >/dev/null

ready=0
for _ in $(seq 1 30); do
  if docker exec "$container" pg_isready -U postgres >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 1
done
if [[ "$ready" != 1 ]]; then
  echo "disposable postgres did not become ready" >&2
  exit 1
fi

docker exec -i "$container" psql -v ON_ERROR_STOP=1 -U postgres <<'SQL'
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE SCHEMA auth;
CREATE TABLE auth.users (id uuid PRIMARY KEY, email text NOT NULL, email_confirmed_at timestamptz);
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;
CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object('email', current_setting('request.jwt.claim.email', true))
$$;
GRANT USAGE ON SCHEMA auth TO authenticated;
GRANT EXECUTE ON FUNCTION auth.uid(), auth.jwt() TO authenticated;

CREATE TABLE public.events (
  id uuid PRIMARY KEY,
  host_user_id uuid,
  host_name text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.event_hosts (
  id uuid PRIMARY KEY,
  event_id uuid NOT NULL,
  user_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.attendee_profiles (
  id uuid PRIMARY KEY,
  email text NOT NULL,
  first_name text NOT NULL DEFAULT '',
  last_name text NOT NULL DEFAULT '',
  full_name text GENERATED ALWAYS AS (
    CASE WHEN trim(first_name || ' ' || last_name) = '' THEN email
         ELSE trim(first_name || ' ' || last_name) END
  ) STORED,
  user_id uuid,
  whatsapp_number text,
  whatsapp_verified_at timestamptz,
  auth_provider text,
  lalo_user_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.attendee_sessions (
  id uuid PRIMARY KEY,
  attendee_profile_id uuid NOT NULL,
  token text NOT NULL,
  expires_at timestamptz NOT NULL
);
CREATE TABLE public.event_attendees (
  id uuid PRIMARY KEY,
  event_id uuid NOT NULL,
  attendee_profile_id uuid,
  added_by_attendee_profile_id uuid,
  status text NOT NULL
);
CREATE TABLE public.event_interests (event_id uuid NOT NULL, attendee_profile_id uuid);
CREATE TABLE public.event_join_requests (event_id uuid NOT NULL, attendee_profile_id uuid, status text NOT NULL);
CREATE TABLE public.event_access_requests (event_id uuid NOT NULL, requester_attendee_profile_id uuid);

CREATE FUNCTION public.is_event_host(p_event_id uuid, p_user_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT EXISTS (SELECT 1 FROM public.events e WHERE e.id = p_event_id AND e.host_user_id = p_user_id)
      OR EXISTS (SELECT 1 FROM public.event_hosts h WHERE h.event_id = p_event_id AND h.user_id = p_user_id)
$$;

ALTER TABLE public.attendee_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendee_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.event_attendees ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Allow profile lookup by email" ON public.attendee_profiles FOR SELECT USING (true);
CREATE POLICY "Allow profile management" ON public.attendee_profiles FOR ALL USING (true) WITH CHECK (true);
CREATE POLICY "Profiles updatable by anyone" ON public.attendee_profiles FOR UPDATE USING (true) WITH CHECK (true);
CREATE POLICY "Profiles viewable by anyone" ON public.attendee_profiles FOR SELECT USING (true);
CREATE POLICY "Public can create profiles" ON public.attendee_profiles FOR INSERT WITH CHECK (true);
CREATE POLICY "Allow session creation" ON public.attendee_sessions FOR INSERT WITH CHECK (true);
CREATE POLICY "Allow session lookup" ON public.attendee_sessions FOR SELECT USING (true);
CREATE POLICY "Public can create sessions" ON public.attendee_sessions FOR INSERT WITH CHECK (true);
CREATE POLICY "Sessions viewable by anyone" ON public.attendee_sessions FOR SELECT USING (true);
CREATE POLICY "Attendees visible through profile" ON public.event_attendees FOR SELECT USING (
  EXISTS (SELECT 1 FROM public.attendee_profiles ap WHERE ap.id = event_attendees.attendee_profile_id)
);
GRANT ALL ON public.attendee_profiles, public.attendee_sessions TO authenticated;
GRANT SELECT ON public.event_attendees TO authenticated;

INSERT INTO public.events (id, host_user_id, host_name) VALUES
  ('10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 'Host One'),
  ('20000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000003', 'Host Three');
INSERT INTO public.event_hosts (id, event_id, user_id) VALUES
  ('30000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000002');
INSERT INTO auth.users (id, email, email_confirmed_at) VALUES
  ('00000000-0000-0000-0000-000000000001', 'host@example.test', now()),
  ('00000000-0000-0000-0000-000000000002', 'cohost@example.test', now()),
  ('00000000-0000-0000-0000-000000000003', 'outsider@example.test', now()),
  ('00000000-0000-0000-0000-000000000004', 'claim@example.test', now()),
  ('00000000-0000-0000-0000-000000000005', 'member@example.test', now());
INSERT INTO public.attendee_profiles (id, email, first_name, last_name, user_id, whatsapp_number) VALUES
  ('40000000-0000-0000-0000-000000000001', 'host@example.test', 'Host', 'One', '00000000-0000-0000-0000-000000000001', '+111'),
  ('40000000-0000-0000-0000-000000000002', 'cohost@example.test', 'Co', 'Host', '00000000-0000-0000-0000-000000000002', '+222'),
  ('40000000-0000-0000-0000-000000000003', 'outsider@example.test', 'Host', 'Three', '00000000-0000-0000-0000-000000000003', '+333'),
  ('40000000-0000-0000-0000-000000000004', 'guest@example.test', 'Guest', 'Four', NULL, '+444'),
  ('40000000-0000-0000-0000-000000000005', 'other-guest@example.test', 'Guest', 'Five', NULL, '+555'),
  ('40000000-0000-0000-0000-000000000008', 'claim@example.test', 'Claim', 'Me', NULL, '+888'),
  ('40000000-0000-0000-0000-000000000009', 'member-source@example.test', 'Member', 'Source', '00000000-0000-0000-0000-000000000005', '+999'),
  ('40000000-0000-0000-0000-000000000010', 'member-target@example.test', 'Member', 'Target', '00000000-0000-0000-0000-000000000005', NULL),
  ('40000000-0000-0000-0000-000000000011', 'victim@example.test', 'Victim', 'Profile', '00000000-0000-0000-0000-000000000003', '+1111'),
  ('40000000-0000-0000-0000-000000000012', 'merge-guest@example.test', 'Merge', 'Guest', NULL, NULL),
  ('40000000-0000-0000-0000-000000000013', 'claim@example.test', 'Claimed', 'Email', NULL, NULL);
INSERT INTO public.event_attendees (id, event_id, attendee_profile_id, status) VALUES
  ('50000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', '40000000-0000-0000-0000-000000000004', 'confirmed'),
  ('50000000-0000-0000-0000-000000000002', '20000000-0000-0000-0000-000000000002', '40000000-0000-0000-0000-000000000005', 'confirmed');
INSERT INTO public.attendee_sessions (id, attendee_profile_id, token, expires_at) VALUES
  ('60000000-0000-0000-0000-000000000001', '40000000-0000-0000-0000-000000000001', 'host-token', now() + interval '1 day'),
  ('60000000-0000-0000-0000-000000000002', '40000000-0000-0000-0000-000000000004', 'guest-token', now() + interval '1 day'),
  ('60000000-0000-0000-0000-000000000005', '40000000-0000-0000-0000-000000000008', 'claim-token', now() + interval '1 day'),
  ('60000000-0000-0000-0000-000000000006', '40000000-0000-0000-0000-000000000012', 'merge-guest-token', now() + interval '1 day'),
  ('60000000-0000-0000-0000-000000000007', '40000000-0000-0000-0000-000000000011', 'victim-token', now() + interval '1 day');
SQL

docker exec -i "$container" psql -v ON_ERROR_STOP=1 -U postgres < "$migration"
docker exec -i "$container" psql -v ON_ERROR_STOP=1 -U postgres < "$merge_revoke_migration"

docker exec -i "$container" psql -v ON_ERROR_STOP=1 -U postgres <<'SQL'
SET ROLE authenticated;
SET request.jwt.claim.sub = '00000000-0000-0000-0000-000000000001';
SET request.jwt.claim.email = 'host@example.test';
DO $$
DECLARE n integer; result record;
BEGIN
  IF has_function_privilege('anon', 'public.merge_attendee_profiles(uuid,uuid,text)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.merge_attendee_profiles(uuid,uuid,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'merge RPC must be unavailable to anon and remain available to authenticated';
  END IF;
  SELECT count(*) INTO n FROM public.attendee_profiles;
  IF n <> 2 THEN RAISE EXCEPTION 'host should read own and hosted guest profiles; got %', n; END IF;
  SELECT count(*) INTO n FROM public.attendee_profiles WHERE id = '40000000-0000-0000-0000-000000000005';
  IF n <> 0 THEN RAISE EXCEPTION 'host read a profile from an unrelated event'; END IF;
  SELECT count(*) INTO n FROM public.attendee_sessions;
  IF n <> 1 THEN RAISE EXCEPTION 'host should read only own sessions; got %', n; END IF;
  SELECT count(*) INTO n FROM public.host_list_event_cohosts_contact_secure('10000000-0000-0000-0000-000000000001');
  IF n <> 2 THEN RAISE EXCEPTION 'host cohost lookup should return only this event host users; got %', n; END IF;
  IF EXISTS (
    SELECT 1 FROM public.host_list_event_cohosts_contact_secure('10000000-0000-0000-0000-000000000001')
    WHERE whatsapp_number = '+555'
  ) THEN RAISE EXCEPTION 'host cohost lookup exposed an unrelated phone number'; END IF;
  SELECT * INTO result FROM public.host_lookup_user_by_email_secure(
    '10000000-0000-0000-0000-000000000001', 'outsider@example.test'
  );
  IF result.user_id <> '00000000-0000-0000-0000-000000000003' OR result.display_name <> 'Host Three' THEN
    RAISE EXCEPTION 'event host email lookup returned unexpected data';
  END IF;
  UPDATE public.attendee_profiles SET first_name = 'Changed' WHERE id = '40000000-0000-0000-0000-000000000001';
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 1 THEN RAISE EXCEPTION 'owner profile update failed'; END IF;
  UPDATE public.attendee_profiles SET first_name = 'Stolen' WHERE id = '40000000-0000-0000-0000-000000000004';
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 0 THEN RAISE EXCEPTION 'host directly changed guest profile'; END IF;
  UPDATE public.attendee_sessions SET token = 'new-host-token' WHERE id = '60000000-0000-0000-0000-000000000001';
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 1 THEN RAISE EXCEPTION 'owner session update failed'; END IF;
  INSERT INTO public.attendee_profiles (id, email, first_name, user_id)
  VALUES ('40000000-0000-0000-0000-000000000006', 'new-host@example.test', 'New', auth.uid());
  INSERT INTO public.attendee_sessions (id, attendee_profile_id, token, expires_at)
  VALUES ('60000000-0000-0000-0000-000000000003', '40000000-0000-0000-0000-000000000006', 'new-session', now() + interval '1 day');
  DELETE FROM public.attendee_sessions WHERE id = '60000000-0000-0000-0000-000000000003';
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 1 THEN RAISE EXCEPTION 'owner session delete failed'; END IF;

END;
$$;
RESET ROLE;

SET ROLE authenticated;
SET request.jwt.claim.sub = '00000000-0000-0000-0000-000000000005';
SET request.jwt.claim.email = 'member@example.test';
DO $$
BEGIN
  PERFORM public.merge_attendee_profiles(
    '40000000-0000-0000-0000-000000000009', '40000000-0000-0000-0000-000000000010', NULL
  );
  IF EXISTS (SELECT 1 FROM public.attendee_profiles WHERE id = '40000000-0000-0000-0000-000000000009') THEN
    RAISE EXCEPTION 'authorized owned-profile merge did not complete';
  END IF;
  PERFORM public.merge_attendee_profiles(
    '40000000-0000-0000-0000-000000000012', '40000000-0000-0000-0000-000000000010', 'merge-guest-token'
  );
  IF EXISTS (SELECT 1 FROM public.attendee_profiles WHERE id = '40000000-0000-0000-0000-000000000012') THEN
    RAISE EXCEPTION 'authorized guest-to-account merge did not complete';
  END IF;
  BEGIN
    PERFORM public.merge_attendee_profiles(
      '40000000-0000-0000-0000-000000000011', '40000000-0000-0000-0000-000000000010', NULL
    );
    RAISE EXCEPTION 'victim source profile was mergeable';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM = 'victim source profile was mergeable' THEN RAISE; END IF;
    IF SQLERRM <> 'Not authorized to merge these profiles' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM public.merge_attendee_profiles(
      '40000000-0000-0000-0000-000000000010', '40000000-0000-0000-0000-000000000011', NULL
    );
    RAISE EXCEPTION 'victim target profile was mergeable';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM = 'victim target profile was mergeable' THEN RAISE; END IF;
    IF SQLERRM <> 'Not authorized to merge these profiles' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM public.merge_attendee_profiles(
      '40000000-0000-0000-0000-000000000011', '40000000-0000-0000-0000-000000000011', NULL
    );
    RAISE EXCEPTION 'same victim profile bypassed merge authorization';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM = 'same victim profile bypassed merge authorization' THEN RAISE; END IF;
    IF SQLERRM <> 'Not authorized to merge these profiles' THEN RAISE; END IF;
  END;
END;
$$;
RESET ROLE;

SET ROLE authenticated;
SET request.jwt.claim.sub = '00000000-0000-0000-0000-000000000004';
SET request.jwt.claim.email = 'claim@example.test';
DO $$
DECLARE n integer;
BEGIN
  SELECT count(*) INTO n FROM public.attendee_profiles WHERE id = '40000000-0000-0000-0000-000000000008';
  IF n <> 1 THEN RAISE EXCEPTION 'verified email owner could not read an unclaimed profile'; END IF;
  SELECT count(*) INTO n FROM public.attendee_sessions WHERE id = '60000000-0000-0000-0000-000000000005';
  IF n <> 1 THEN RAISE EXCEPTION 'verified email owner could not read an unclaimed profile session'; END IF;
  UPDATE public.attendee_profiles SET user_id = auth.uid() WHERE id = '40000000-0000-0000-0000-000000000008';
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 1 THEN RAISE EXCEPTION 'verified email owner could not claim their profile'; END IF;
  PERFORM public.merge_attendee_profiles(
    '40000000-0000-0000-0000-000000000008', '40000000-0000-0000-0000-000000000013', 'claim-token'
  );
  IF EXISTS (SELECT 1 FROM public.attendee_profiles WHERE id = '40000000-0000-0000-0000-000000000008') THEN
    RAISE EXCEPTION 'verified-email add-to-profile merge did not complete';
  END IF;
  DELETE FROM public.attendee_sessions WHERE id = '60000000-0000-0000-0000-000000000005';
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 1 THEN RAISE EXCEPTION 'verified email owner could not delete the profile session'; END IF;
END;
$$;
RESET ROLE;

SET ROLE authenticated;
SET request.jwt.claim.sub = '00000000-0000-0000-0000-000000000005';
SET request.jwt.claim.email = 'member@example.test';
DO $$
DECLARE n integer;
BEGIN
  SELECT count(*) INTO n FROM public.attendee_profiles;
  IF n <> 1 THEN RAISE EXCEPTION 'account should read only own profile; got %', n; END IF;
  SELECT count(*) INTO n FROM public.attendee_profiles WHERE id = '40000000-0000-0000-0000-000000000004';
  IF n <> 0 THEN RAISE EXCEPTION 'unrelated account read another event guest profile'; END IF;
  SELECT count(*) INTO n FROM public.attendee_sessions WHERE id = '60000000-0000-0000-0000-000000000002';
  IF n <> 0 THEN RAISE EXCEPTION 'unrelated account read a guest session'; END IF;
  UPDATE public.attendee_profiles SET first_name = 'Stolen' WHERE id = '40000000-0000-0000-0000-000000000004';
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 0 THEN RAISE EXCEPTION 'unrelated account changed another event guest profile'; END IF;
  SELECT count(*) INTO n FROM public.attendee_profiles WHERE id = '40000000-0000-0000-0000-000000000011';
  IF n <> 0 THEN RAISE EXCEPTION 'account read another user profile'; END IF;
  UPDATE public.attendee_profiles SET first_name = 'Stolen' WHERE id = '40000000-0000-0000-0000-000000000011';
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 0 THEN RAISE EXCEPTION 'account changed another user profile'; END IF;
  BEGIN
    DELETE FROM public.attendee_profiles WHERE id = '40000000-0000-0000-0000-000000000011';
    RAISE EXCEPTION 'account had direct delete privilege on another user profile';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  SELECT count(*) INTO n FROM public.attendee_sessions WHERE id = '60000000-0000-0000-0000-000000000007';
  IF n <> 0 THEN RAISE EXCEPTION 'account read another user guest session'; END IF;
  UPDATE public.attendee_sessions SET token = 'stolen-token' WHERE id = '60000000-0000-0000-0000-000000000007';
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 0 THEN RAISE EXCEPTION 'account changed another user guest session'; END IF;
  DELETE FROM public.attendee_sessions WHERE id = '60000000-0000-0000-0000-000000000007';
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 0 THEN RAISE EXCEPTION 'account deleted another user guest session'; END IF;
  BEGIN
    INSERT INTO public.attendee_profiles (id, email, user_id)
    VALUES ('40000000-0000-0000-0000-000000000007', 'victim@example.test', '00000000-0000-0000-0000-000000000001');
    RAISE EXCEPTION 'account inserted a profile owned by another user';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    INSERT INTO public.attendee_sessions (id, attendee_profile_id, token, expires_at)
    VALUES ('60000000-0000-0000-0000-000000000004', '40000000-0000-0000-0000-000000000004', 'foreign-session', now() + interval '1 day');
    RAISE EXCEPTION 'account inserted a session for another profile';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  SELECT count(*) INTO n FROM public.host_list_event_cohosts_contact_secure('10000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'non-host cohost lookup unexpectedly returned % rows', n;
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM = 'non-host cohost lookup unexpectedly returned 0 rows' THEN RAISE; END IF;
  IF SQLERRM <> 'Not authorized to list event co-host contact details' THEN RAISE; END IF;
END;
$$;
DO $$
BEGIN
  PERFORM * FROM public.host_lookup_user_by_email_secure(
    '10000000-0000-0000-0000-000000000001', 'outsider@example.test'
  );
  RAISE EXCEPTION 'non-host email lookup unexpectedly succeeded';
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM = 'non-host email lookup unexpectedly succeeded' THEN RAISE; END IF;
  IF SQLERRM <> 'Not authorized to look up users' THEN RAISE; END IF;
END;
$$;
RESET ROLE;

\echo 'PASS: signed-in profile/session policies and host-only lookups enforced against synthetic rows'
SQL
