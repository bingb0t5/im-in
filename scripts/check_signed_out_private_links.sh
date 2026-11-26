#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
migration="$repo_root/supabase/migrations/20261126140000_infra_private_link_slug.sql"
container="im-in-private-link-check-$$"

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
CREATE SCHEMA auth;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;
GRANT USAGE ON SCHEMA auth TO anon;
GRANT EXECUTE ON FUNCTION auth.uid() TO anon;

CREATE TABLE public.events (
  id uuid PRIMARY KEY, slug text, public_slug text, private_slug text, join_code text,
  legacy_slug text, title text, description text, public_summary text, location_text text,
  public_location_text text, google_maps_url text, starts_at timestamptz, timezone text,
  duration_minutes integer, ends_at timestamptz, capacity integer, host_user_id uuid,
  host_name text, host_contact_text text, show_host_publicly boolean, access_code text,
  visibility text, allow_waitlist boolean, require_host_approval_for_join boolean,
  require_guest_email_for_join boolean, participation_mode text, interest_visibility text,
  origin_type text, source_attribution_label text, source_url text,
  source_last_checked_at timestamptz, trust_badge text, external_contact_mode text,
  external_contact_value text, is_public boolean, public_discovery_enabled boolean,
  moderation_status text, moderation_risk_level text, moderation_action text,
  moderation_confidence numeric, moderation_reasons text[], moderation_input_hash text,
  moderated_at timestamptz, moderation_archived_at timestamptz, moderation_override text,
  status text, created_at timestamptz, updated_at timestamptz, activity_type text
);
CREATE TABLE public.attendee_profiles (id uuid PRIMARY KEY, user_id uuid);
CREATE TABLE public.attendee_sessions (
  attendee_profile_id uuid, token text, expires_at timestamptz
);
CREATE TABLE public.event_attendees (
  event_id uuid, user_id uuid, attendee_profile_id uuid, status text
);
CREATE TABLE public.event_access_requests (
  event_id uuid, status text, requester_attendee_profile_id uuid
);
CREATE FUNCTION public.is_event_host(uuid, uuid) RETURNS boolean
  LANGUAGE sql STABLE AS $$ SELECT false $$;
CREATE FUNCTION public.is_event_shared_with_user_active(uuid, uuid) RETURNS boolean
  LANGUAGE sql STABLE AS $$ SELECT false $$;
CREATE FUNCTION public.mark_event_shared_with_me(uuid, text) RETURNS void
  LANGUAGE sql AS $$ SELECT NULL::void $$;
CREATE FUNCTION public.record_event_private_view(uuid, uuid) RETURNS void
  LANGUAGE sql AS $$ SELECT NULL::void $$;

INSERT INTO public.events (id, slug, public_slug, private_slug, join_code, legacy_slug,
                           title, description, location_text, visibility, is_public)
VALUES
  ('10000000-0000-0000-0000-000000000001', 'j967-1', 'j967pub1', 'j967pri1', 'j967pri1', 'j967leg1',
   'Semi event', 'Semi description', 'Semi secret', 'semi_public', false),
  ('20000000-0000-0000-0000-000000000002', 'j967-2', 'j967pub2', 'j967pri2', 'j967pri2', 'j967leg2',
   'Private event', 'Private description', 'Private secret', 'private', false);
SQL

docker exec -i "$container" psql -v ON_ERROR_STOP=1 -U postgres < "$migration"

docker exec -i "$container" psql -v ON_ERROR_STOP=1 -U postgres <<'SQL'
GRANT USAGE ON SCHEMA public TO anon;
GRANT EXECUTE ON FUNCTION public.get_event_for_view(text, text, text) TO anon;
SET ROLE anon;
DO $$
DECLARE
  v_can_view boolean;
  v_private_slug text;
BEGIN
  SELECT can_view_full_details, private_slug
  INTO v_can_view, v_private_slug
  FROM public.get_event_for_view('j967pri1');
  IF v_can_view IS DISTINCT FROM true OR v_private_slug IS DISTINCT FROM 'j967pri1' THEN
    RAISE EXCEPTION 'signed-out semi-public private link did not retain full access and its private slug';
  END IF;

  SELECT can_view_full_details, private_slug
  INTO v_can_view, v_private_slug
  FROM public.get_event_for_view('j967pri2');
  IF v_can_view IS DISTINCT FROM true OR v_private_slug IS DISTINCT FROM 'j967pri2' THEN
    RAISE EXCEPTION 'signed-out private link did not retain full access and its private slug';
  END IF;

  SELECT can_view_full_details
  INTO v_can_view
  FROM public.get_event_for_view('j967pub1');
  IF v_can_view IS DISTINCT FROM false THEN
    RAISE EXCEPTION 'signed-out public slug unexpectedly granted semi-public full access';
  END IF;

  SELECT can_view_full_details
  INTO v_can_view
  FROM public.get_event_for_view('j967pub1', 'j967pri1');
  IF v_can_view IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'signed-out private-link access query did not grant full access';
  END IF;
END;
$$;
RESET ROLE;
\echo 'PASS: signed-out private links retain access and public slugs do not unlock semi-public details'
SQL
