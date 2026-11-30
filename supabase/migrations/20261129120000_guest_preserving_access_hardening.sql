-- Guest-preserving access hardening:
-- Preserves unsigned guest journeys (join, waitlist, ask/request access, save, proxy, cancel)
-- and existing unclaimed guest sessions while removing direct anonymous table access,
-- scoping every guest read/write strictly to that guest's own token-authorized record,
-- expiring guest tokens upon profile claim, and redacting guest emails, exact locations,
-- and access codes from public event views and queries.

BEGIN;
SET LOCAL lock_timeout = '5s';

-- 1. Defense-in-depth: remove direct anonymous table access.
-- Anonymous and unsigned guest flows must go strictly through bounded SECURITY DEFINER RPCs.
ALTER TABLE public.attendee_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendee_sessions ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.attendee_profiles FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.attendee_sessions FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.events FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.event_attendees FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.event_interests FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.event_join_requests FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.event_access_requests FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.event_waitlist_positions FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.event_signup_field_answers FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.event_hosts FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.event_gallery_images FROM PUBLIC, anon;

-- 2. Expire bearer tokens when a guest profile is claimed by a signed-in account,
-- while leaving all existing unclaimed unsigned guest sessions untouched and active.
CREATE OR REPLACE FUNCTION public.expire_guest_sessions_on_profile_claim()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
BEGIN
  UPDATE public.attendee_sessions
  SET expires_at = '-infinity'::timestamptz
  WHERE attendee_profile_id = NEW.id
    AND expires_at <> '-infinity'::timestamptz;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.expire_guest_sessions_on_profile_claim() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS expire_guest_sessions_on_profile_claim ON public.attendee_profiles;
CREATE TRIGGER expire_guest_sessions_on_profile_claim
AFTER UPDATE OF user_id, lalo_user_id, whatsapp_verified_at ON public.attendee_profiles
FOR EACH ROW
WHEN (
  OLD.user_id IS NULL AND OLD.lalo_user_id IS NULL AND OLD.whatsapp_verified_at IS NULL
  AND (NEW.user_id IS NOT NULL OR NEW.lalo_user_id IS NOT NULL OR NEW.whatsapp_verified_at IS NOT NULL)
)
EXECUTE FUNCTION public.expire_guest_sessions_on_profile_claim();

CREATE OR REPLACE FUNCTION public.guard_claimed_profile_session_expiry()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  profile_is_claimed boolean;
BEGIN
  IF NEW.expires_at = '-infinity'::timestamptz THEN
    RETURN NEW;
  END IF;

  -- Lock the profile through the session write so claiming and issuing a
  -- session cannot interleave and leave a usable token on a claimed profile.
  SELECT p.user_id IS NOT NULL OR p.lalo_user_id IS NOT NULL OR p.whatsapp_verified_at IS NOT NULL
  INTO profile_is_claimed
  FROM public.attendee_profiles AS p
  WHERE p.id = NEW.attendee_profile_id
  FOR SHARE;

  IF profile_is_claimed THEN
    NEW.expires_at := '-infinity'::timestamptz;
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.guard_claimed_profile_session_expiry() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS guard_claimed_profile_session_expiry ON public.attendee_sessions;
CREATE TRIGGER guard_claimed_profile_session_expiry
BEFORE INSERT OR UPDATE OF attendee_profile_id, expires_at, token ON public.attendee_sessions
FOR EACH ROW
EXECUTE FUNCTION public.guard_claimed_profile_session_expiry();

UPDATE public.attendee_sessions AS s
SET expires_at = '-infinity'::timestamptz
FROM public.attendee_profiles AS p
WHERE p.id = s.attendee_profile_id
  AND (p.user_id IS NOT NULL OR p.lalo_user_id IS NOT NULL OR p.whatsapp_verified_at IS NOT NULL)
  AND s.expires_at <> '-infinity'::timestamptz;

-- 3. Bounded unsigned guest session lifecycle RPCs (create, validate/continue, reissue, update).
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
  v_first_name text := nullif(trim(coalesce(p_first_name, '')), '');
  v_last_name text := nullif(trim(coalesce(p_last_name, '')), '');
  v_email text := nullif(lower(trim(coalesce(p_email, ''))), '');
  v_session_token text := pg_catalog.replace(
    pg_catalog.gen_random_uuid()::text || pg_catalog.gen_random_uuid()::text,
    '-', ''
  );
  v_expires_at timestamptz := pg_catalog.clock_timestamp() + interval '30 days';
BEGIN
  IF v_first_name IS NULL THEN
    RAISE EXCEPTION 'First name is required';
  END IF;
  IF length(v_first_name) > 120 OR length(coalesce(v_last_name, '')) > 120 THEN
    RAISE EXCEPTION 'Name is too long';
  END IF;
  IF v_email IS NOT NULL AND length(v_email) > 320 THEN
    RAISE EXCEPTION 'Email is too long';
  END IF;

  -- Never attach to or disclose an existing profile when p_email already exists.
  IF v_email IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.attendee_profiles AS existing WHERE lower(existing.email) = v_email
  ) THEN
    INSERT INTO public.attendee_profiles (email, first_name, last_name, user_id)
    VALUES (v_email, v_first_name, v_last_name, NULL)
    ON CONFLICT (email) DO NOTHING
    RETURNING * INTO v_profile;
  END IF;

  IF v_profile.id IS NULL THEN
    INSERT INTO public.attendee_profiles (email, first_name, last_name, user_id)
    VALUES (
      'guest+' || pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', '') || '@guest.im-in.local',
      v_first_name,
      v_last_name,
      NULL
    )
    RETURNING * INTO v_profile;
  END IF;

  INSERT INTO public.attendee_sessions (attendee_profile_id, token, expires_at)
  VALUES (v_profile.id, v_session_token, v_expires_at);

  RETURN pg_catalog.jsonb_build_object(
    'token', v_session_token,
    'expires_at', v_expires_at,
    'profile', pg_catalog.jsonb_build_object(
      'id', v_profile.id,
      'email', v_profile.email,
      'first_name', v_profile.first_name,
      'last_name', v_profile.last_name,
      'full_name', v_profile.full_name
    )
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_guest_profile_by_session(p_session_token text)
RETURNS TABLE(id uuid, email text, first_name text, last_name text, full_name text)
LANGUAGE plpgsql
SECURITY DEFINER
VOLATILE
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_session_id uuid;
  v_expires_at timestamptz;
  v_profile_id uuid;
  v_email text;
  v_first_name text;
  v_last_name text;
  v_full_name text;
  v_now timestamptz := pg_catalog.clock_timestamp();
BEGIN
  IF nullif(trim(coalesce(p_session_token, '')), '') IS NULL THEN
    RETURN;
  END IF;

  SELECT s.id, s.expires_at, ap.id, ap.email, ap.first_name, ap.last_name, ap.full_name
  INTO v_session_id, v_expires_at, v_profile_id, v_email, v_first_name, v_last_name, v_full_name
  FROM public.attendee_sessions AS s
  JOIN public.attendee_profiles AS ap ON ap.id = s.attendee_profile_id
  WHERE s.token = trim(p_session_token)
    AND s.expires_at > v_now
    AND ap.user_id IS NULL
    AND ap.lalo_user_id IS NULL
    AND ap.whatsapp_verified_at IS NULL
  LIMIT 1;

  IF v_session_id IS NULL THEN
    RETURN;
  END IF;

  -- Seamlessly extend active unsigned guest sessions so returning guests continue without sign-in.
  IF v_expires_at < v_now + interval '15 days' THEN
    UPDATE public.attendee_sessions
    SET expires_at = v_now + interval '30 days'
    WHERE public.attendee_sessions.id = v_session_id
      AND public.attendee_sessions.expires_at > v_now;
  END IF;

  RETURN QUERY
  SELECT v_profile_id, v_email, v_first_name, v_last_name, v_full_name;
END;
$function$;

CREATE OR REPLACE FUNCTION public.reissue_guest_session(p_session_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_old_session_id uuid;
  v_profile_id uuid;
  v_email text;
  v_first_name text;
  v_last_name text;
  v_full_name text;
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_new_token text := pg_catalog.replace(
    pg_catalog.gen_random_uuid()::text || pg_catalog.gen_random_uuid()::text,
    '-', ''
  );
  v_new_expires_at timestamptz := v_now + interval '30 days';
BEGIN
  IF nullif(trim(coalesce(p_session_token, '')), '') IS NULL THEN
    RAISE EXCEPTION 'Guest session is invalid, expired, or no longer unclaimed';
  END IF;

  SELECT s.id, ap.id, ap.email, ap.first_name, ap.last_name, ap.full_name
  INTO v_old_session_id, v_profile_id, v_email, v_first_name, v_last_name, v_full_name
  FROM public.attendee_sessions AS s
  JOIN public.attendee_profiles AS ap ON ap.id = s.attendee_profile_id
  WHERE s.token = trim(p_session_token)
    AND s.expires_at > v_now
    AND ap.user_id IS NULL
    AND ap.lalo_user_id IS NULL
    AND ap.whatsapp_verified_at IS NULL
  LIMIT 1
  FOR UPDATE OF s;

  IF v_old_session_id IS NULL THEN
    RAISE EXCEPTION 'Guest session is invalid, expired, or no longer unclaimed';
  END IF;

  INSERT INTO public.attendee_sessions (attendee_profile_id, token, expires_at)
  VALUES (v_profile_id, v_new_token, v_new_expires_at);

  UPDATE public.attendee_sessions
  SET expires_at = '-infinity'::timestamptz
  WHERE id = v_old_session_id;

  RETURN pg_catalog.jsonb_build_object(
    'token', v_new_token,
    'expires_at', v_new_expires_at,
    'profile', pg_catalog.jsonb_build_object(
      'id', v_profile_id,
      'email', v_email,
      'first_name', v_first_name,
      'last_name', v_last_name,
      'full_name', v_full_name
    )
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.update_guest_profile_by_session(
  p_session_token text,
  p_first_name text DEFAULT NULL,
  p_last_name text DEFAULT NULL,
  p_email text DEFAULT NULL
) RETURNS TABLE(id uuid, email text, first_name text, last_name text, full_name text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_profile_id uuid;
  v_email text := nullif(lower(trim(coalesce(p_email, ''))), '');
BEGIN
  SELECT s.attendee_profile_id
  INTO v_profile_id
  FROM public.attendee_sessions AS s
  JOIN public.attendee_profiles AS ap ON ap.id = s.attendee_profile_id
  WHERE s.token = nullif(trim(p_session_token), '')
    AND s.expires_at > pg_catalog.clock_timestamp()
    AND ap.user_id IS NULL
    AND ap.lalo_user_id IS NULL
    AND ap.whatsapp_verified_at IS NULL
  LIMIT 1
  FOR UPDATE OF s;

  IF v_profile_id IS NULL THEN
    RAISE EXCEPTION 'Guest session is invalid, expired, or no longer unclaimed';
  END IF;
  IF nullif(trim(coalesce(p_first_name, '')), '') IS NOT NULL AND length(trim(p_first_name)) > 120 THEN
    RAISE EXCEPTION 'First name is too long';
  END IF;
  IF p_last_name IS NOT NULL AND length(trim(p_last_name)) > 120 THEN
    RAISE EXCEPTION 'Last name is too long';
  END IF;
  IF v_email IS NOT NULL AND length(v_email) > 320 THEN
    RAISE EXCEPTION 'Email is too long';
  END IF;
  IF v_email IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.attendee_profiles AS other_profile
    WHERE lower(other_profile.email) = v_email AND other_profile.id <> v_profile_id
  ) THEN
    RAISE EXCEPTION 'Email is already associated with another profile';
  END IF;

  RETURN QUERY
  UPDATE public.attendee_profiles AS ap
  SET first_name = coalesce(nullif(trim(coalesce(p_first_name, '')), ''), ap.first_name),
      last_name = CASE WHEN p_last_name IS NULL THEN ap.last_name ELSE nullif(trim(p_last_name), '') END,
      email = coalesce(v_email, ap.email),
      updated_at = pg_catalog.clock_timestamp()
  WHERE ap.id = v_profile_id
    AND ap.user_id IS NULL
    AND ap.lalo_user_id IS NULL
    AND ap.whatsapp_verified_at IS NULL
  RETURNING ap.id, ap.email, ap.first_name, ap.last_name, ap.full_name;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Guest profile is no longer unclaimed';
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.create_guest_session(text, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_guest_profile_by_session(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.reissue_guest_session(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.update_guest_profile_by_session(text, text, text, text) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.create_guest_session(text, text, text) TO anon, service_role;
GRANT EXECUTE ON FUNCTION public.get_guest_profile_by_session(text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.reissue_guest_session(text) TO anon, service_role;
GRANT EXECUTE ON FUNCTION public.update_guest_profile_by_session(text, text, text, text) TO anon, authenticated, service_role;

-- 4. Public event views & queries:
-- Remove guest emails, exact locations (location_text, google_maps_url), and access codes
-- from public views/queries while keeping public display and aggregate counts intact.
CREATE OR REPLACE FUNCTION public.list_public_calendar_events(
    p_now TIMESTAMPTZ DEFAULT now()
) RETURNS TABLE (
    id UUID,
    slug TEXT,
    title TEXT,
    location_text TEXT,
    public_location_text TEXT,
    starts_at TIMESTAMPTZ,
    timezone TEXT,
    duration_minutes INTEGER,
    capacity INTEGER,
    visibility TEXT,
    is_public BOOLEAN,
    public_discovery_enabled BOOLEAN,
    status TEXT,
    access_code TEXT,
    participation_mode TEXT,
    interest_visibility TEXT,
    origin_type TEXT,
    source_attribution_label TEXT,
    trust_badge TEXT,
    confirmed_count INTEGER,
    thinking_count INTEGER
) AS $$
    SELECT
        e.id,
        COALESCE(e.public_slug, e.slug) AS slug,
        e.title,
        NULL::TEXT AS location_text,
        e.public_location_text,
        e.starts_at,
        e.timezone,
        e.duration_minutes,
        e.capacity,
        e.visibility,
        e.is_public,
        e.public_discovery_enabled,
        e.status,
        NULL::TEXT AS access_code,
        COALESCE(e.participation_mode, 'rsvp') AS participation_mode,
        COALESCE(e.interest_visibility, 'count_only') AS interest_visibility,
        COALESCE(e.origin_type, 'host_created') AS origin_type,
        e.source_attribution_label,
        e.trust_badge,
        (
            SELECT count(*)::INTEGER
            FROM public.event_attendees ea
            WHERE ea.event_id = e.id
              AND ea.status = 'confirmed'
        ) AS confirmed_count,
        (
            SELECT count(*)::INTEGER
            FROM public.event_interests ei
            WHERE ei.event_id = e.id
        ) AS thinking_count
    FROM public.events e
    WHERE e.status = 'scheduled'
      AND e.is_public = true
      AND e.public_discovery_enabled = true
      AND COALESCE(e.visibility, CASE WHEN e.is_public THEN 'public' ELSE 'private' END) IN ('public', 'semi_public')
      AND COALESCE(
            e.ends_at,
            CASE
                WHEN COALESCE(e.duration_minutes, 0) > 0
                    THEN e.starts_at + make_interval(mins => e.duration_minutes)
                ELSE e.starts_at
            END
          ) >= COALESCE(p_now, now())
    ORDER BY e.starts_at ASC;
$$ LANGUAGE sql SECURITY DEFINER STABLE SET search_path = public;

REVOKE ALL ON FUNCTION public.list_public_calendar_events(TIMESTAMPTZ) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.list_public_calendar_events(TIMESTAMPTZ) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_event_for_view(p_slug text, p_access_code text, p_session_token text)
 RETURNS TABLE(id uuid, slug text, public_slug text, private_slug text, join_code text, title text, description text, public_summary text, location_text text, public_location_text text, google_maps_url text, starts_at timestamp with time zone, timezone text, duration_minutes integer, ends_at timestamp with time zone, capacity integer, host_user_id uuid, host_name text, host_contact_text text, show_host_publicly boolean, access_code text, visibility text, allow_waitlist boolean, require_host_approval_for_join boolean, require_guest_email_for_join boolean, participation_mode text, interest_visibility text, origin_type text, source_attribution_label text, source_url text, source_last_checked_at timestamp with time zone, trust_badge text, external_contact_mode text, external_contact_value text, is_public boolean, public_discovery_enabled boolean, moderation_status text, moderation_risk_level text, moderation_action text, moderation_confidence numeric, moderation_reasons text[], moderation_input_hash text, moderated_at timestamp with time zone, moderation_archived_at timestamp with time zone, moderation_override text, status text, created_at timestamp with time zone, updated_at timestamp with time zone, can_view_full_details boolean, activity_type text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v_event public.events%ROWTYPE;
    v_requested_slug TEXT := trim(coalesce(p_slug, ''));
    v_private_slug TEXT;
    v_visibility TEXT;
    v_is_host BOOLEAN := false;
    v_has_access_code BOOLEAN := false;
    v_is_shared BOOLEAN := false;
    v_is_attendee BOOLEAN := false;
    v_is_confirmed_or_waitlist_attendee BOOLEAN := false;
    v_is_private_slug BOOLEAN := false;
    v_has_legacy_private_token BOOLEAN := false;
    v_guest_profile_id UUID := NULL;
    v_has_profile_approved_access BOOLEAN := false;
    v_can_view_full BOOLEAN := false;
    v_can_view_exact_location BOOLEAN := false;
BEGIN
    SELECT *
    INTO v_event
    FROM public.events e
    WHERE e.slug = v_requested_slug
       OR e.public_slug = v_requested_slug
       OR e.private_slug = v_requested_slug
       OR e.legacy_slug = v_requested_slug
    LIMIT 1;

    IF NOT FOUND THEN
        RETURN;
    END IF;

    IF nullif(trim(coalesce(p_session_token, '')), '') IS NOT NULL THEN
        SELECT s.attendee_profile_id
        INTO v_guest_profile_id
        FROM public.attendee_sessions s
        JOIN public.attendee_profiles ap ON ap.id = s.attendee_profile_id
        WHERE s.token = trim(p_session_token)
          AND s.expires_at > now()
          AND ap.user_id IS NULL
          AND ap.lalo_user_id IS NULL
          AND ap.whatsapp_verified_at IS NULL
        LIMIT 1;
    END IF;

    v_private_slug := COALESCE(nullif(trim(v_event.private_slug), ''), nullif(trim(v_event.join_code), ''));
    v_is_private_slug := v_private_slug IS NOT NULL AND v_requested_slug = v_private_slug;
    v_has_legacy_private_token := nullif(trim(coalesce(p_access_code, '')), '') IS NOT NULL
        AND p_access_code = v_private_slug;
    v_visibility := COALESCE(v_event.visibility, CASE WHEN v_event.is_public THEN 'public' ELSE 'private' END);
    v_is_host := auth.uid() IS NOT NULL AND public.is_event_host(v_event.id, auth.uid());
    v_has_access_code := nullif(trim(coalesce(p_access_code, '')), '') IS NOT NULL
        AND p_access_code = v_event.access_code;
    v_is_shared := auth.uid() IS NOT NULL AND public.is_event_shared_with_user_active(v_event.id, auth.uid());
    v_is_confirmed_or_waitlist_attendee := EXISTS (
        SELECT 1
        FROM public.event_attendees ea
        LEFT JOIN public.attendee_profiles ap ON ap.id = ea.attendee_profile_id
        WHERE ea.event_id = v_event.id
          AND ea.status IN ('confirmed', 'waitlist')
          AND (
              (auth.uid() IS NOT NULL AND (ea.user_id = auth.uid() OR ap.user_id = auth.uid()))
              OR (v_guest_profile_id IS NOT NULL AND (ea.attendee_profile_id = v_guest_profile_id OR ea.added_by_attendee_profile_id = v_guest_profile_id))
          )
    );
    v_is_attendee := v_is_confirmed_or_waitlist_attendee OR EXISTS (
        SELECT 1
        FROM public.event_attendees ea
        LEFT JOIN public.attendee_profiles ap ON ap.id = ea.attendee_profile_id
        WHERE ea.event_id = v_event.id
          AND ea.status = 'pending_approval'
          AND (
              (auth.uid() IS NOT NULL AND (ea.user_id = auth.uid() OR ap.user_id = auth.uid()))
              OR (v_guest_profile_id IS NOT NULL AND (ea.attendee_profile_id = v_guest_profile_id OR ea.added_by_attendee_profile_id = v_guest_profile_id))
          )
    );
    v_has_profile_approved_access := v_guest_profile_id IS NOT NULL AND EXISTS (
        SELECT 1
        FROM public.event_access_requests ear
        WHERE ear.event_id = v_event.id
          AND ear.status = 'approved'
          AND ear.requester_attendee_profile_id = v_guest_profile_id
    );

    v_can_view_full := (
        v_visibility = 'public'
        OR v_is_host
        OR v_is_shared
        OR v_is_attendee
        OR v_has_profile_approved_access
        OR v_is_private_slug
        OR v_has_legacy_private_token
        OR v_has_access_code
    );

    -- Exact location (location_text, google_maps_url) is never exposed on public unjoined views.
    v_can_view_exact_location := (
        v_is_host
        OR v_is_shared
        OR v_is_confirmed_or_waitlist_attendee
        OR v_has_profile_approved_access
        OR v_is_private_slug
        OR v_has_legacy_private_token
        OR v_has_access_code
    );

    IF v_can_view_full
       AND auth.uid() IS NOT NULL
       AND NOT v_is_host
       AND (v_is_private_slug OR v_has_legacy_private_token) THEN
        BEGIN
            PERFORM public.mark_event_shared_with_me(v_event.id, 'link');
        EXCEPTION
            WHEN OTHERS THEN
                NULL;
        END;

        BEGIN
            PERFORM public.record_event_private_view(v_event.id, auth.uid());
        EXCEPTION
            WHEN OTHERS THEN
                NULL;
        END;
    END IF;

    RETURN QUERY
    SELECT
        coalesce(v_event.id, NULL),
        coalesce(v_event.public_slug, v_event.slug),
        coalesce(v_event.public_slug, v_event.slug),
        CASE WHEN v_is_host THEN v_event.private_slug WHEN v_is_private_slug THEN v_requested_slug END,
        CASE WHEN v_is_host THEN v_event.join_code END,
        v_event.title,
        CASE
            WHEN v_visibility IN ('private', 'semi_public') AND NOT v_can_view_full THEN NULL
            ELSE v_event.description
        END,
        v_event.public_summary,
        CASE
            WHEN v_can_view_exact_location THEN v_event.location_text
            ELSE NULL
        END,
        v_event.public_location_text,
        CASE
            WHEN v_can_view_exact_location THEN v_event.google_maps_url
            ELSE NULL
        END,
        v_event.starts_at,
        v_event.timezone,
        v_event.duration_minutes,
        v_event.ends_at,
        v_event.capacity,
        CASE WHEN v_is_host THEN v_event.host_user_id END,
        CASE
            WHEN v_visibility IN ('private', 'semi_public') AND NOT v_can_view_full AND NOT coalesce(v_event.show_host_publicly, false) THEN NULL
            ELSE v_event.host_name
        END,
        CASE WHEN v_is_host THEN v_event.host_contact_text END,
        v_event.show_host_publicly,
        CASE WHEN v_is_host THEN v_event.access_code END,
        v_event.visibility,
        v_event.allow_waitlist,
        coalesce(v_event.require_host_approval_for_join, false),
        coalesce(v_event.require_guest_email_for_join, false),
        coalesce(v_event.participation_mode, 'rsvp'),
        coalesce(v_event.interest_visibility, 'count_only'),
        coalesce(v_event.origin_type, 'host_created'),
        v_event.source_attribution_label,
        v_event.source_url,
        v_event.source_last_checked_at,
        v_event.trust_badge,
        CASE WHEN v_is_host THEN v_event.external_contact_mode END,
        CASE WHEN v_is_host THEN v_event.external_contact_value END,
        v_event.is_public,
        v_event.public_discovery_enabled,
        CASE WHEN v_is_host THEN v_event.moderation_status ELSE NULL END,
        CASE WHEN v_is_host THEN v_event.moderation_risk_level ELSE NULL END,
        CASE WHEN v_is_host THEN v_event.moderation_action ELSE NULL END,
        CASE WHEN v_is_host THEN v_event.moderation_confidence ELSE NULL END,
        CASE WHEN v_is_host THEN v_event.moderation_reasons ELSE NULL END,
        CASE WHEN v_is_host THEN v_event.moderation_input_hash ELSE NULL END,
        CASE WHEN v_is_host THEN v_event.moderated_at ELSE NULL END,
        CASE WHEN v_is_host THEN v_event.moderation_archived_at ELSE NULL END,
        CASE WHEN v_is_host THEN v_event.moderation_override ELSE NULL END,
        v_event.status,
        v_event.created_at,
        v_event.updated_at,
        v_can_view_full,
        coalesce(v_event.activity_type, 'kids');
END;
$function$;

REVOKE ALL ON FUNCTION public.get_event_for_view(text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_event_for_view(text, text, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_event_for_view(text, text) TO service_role;

CREATE OR REPLACE FUNCTION public.list_event_attendees_for_view(p_event_id uuid, p_access_code text DEFAULT NULL::text, p_session_token text DEFAULT NULL::text)
 RETURNS SETOF event_attendees
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v_visibility TEXT;
    v_event_access_code TEXT;
    v_private_slug TEXT;
    v_guest_profile_id UUID := NULL;
    v_has_profile_approved_access BOOLEAN := false;
    v_has_access_secret BOOLEAN := false;
    v_can_view BOOLEAN := false;
    v_is_shared BOOLEAN := false;
    v_is_attendee BOOLEAN := false;
    v_is_host BOOLEAN := false;
BEGIN
    SELECT
        COALESCE(e.visibility, CASE WHEN e.is_public THEN 'public' ELSE 'private' END),
        e.access_code,
        COALESCE(nullif(trim(e.private_slug), ''), nullif(trim(e.join_code), ''))
    INTO
        v_visibility,
        v_event_access_code,
        v_private_slug
    FROM public.events e
    WHERE e.id = p_event_id;

    IF v_visibility IS NULL THEN
        RETURN;
    END IF;

    IF nullif(trim(coalesce(p_session_token, '')), '') IS NOT NULL THEN
        SELECT s.attendee_profile_id
        INTO v_guest_profile_id
        FROM public.attendee_sessions s
        JOIN public.attendee_profiles ap ON ap.id = s.attendee_profile_id
        WHERE s.token = trim(p_session_token)
          AND s.expires_at > now()
          AND ap.user_id IS NULL
          AND ap.lalo_user_id IS NULL
          AND ap.whatsapp_verified_at IS NULL
        LIMIT 1;
    END IF;

    v_is_host := auth.uid() IS NOT NULL AND public.is_event_host(p_event_id, auth.uid());
    v_is_shared := auth.uid() IS NOT NULL AND public.is_event_shared_with_user_active(p_event_id, auth.uid());

    v_is_attendee := EXISTS (
        SELECT 1
        FROM public.event_attendees ea
        LEFT JOIN public.attendee_profiles ap ON ap.id = ea.attendee_profile_id
        WHERE ea.event_id = p_event_id
          AND ea.status IN ('confirmed', 'waitlist', 'pending_approval')
          AND (
              (auth.uid() IS NOT NULL AND (ea.user_id = auth.uid() OR ap.user_id = auth.uid()))
              OR (v_guest_profile_id IS NOT NULL AND (ea.attendee_profile_id = v_guest_profile_id OR ea.added_by_attendee_profile_id = v_guest_profile_id))
          )
    );

    v_has_profile_approved_access := v_guest_profile_id IS NOT NULL AND EXISTS (
        SELECT 1
        FROM public.event_access_requests ear
        WHERE ear.event_id = p_event_id
          AND ear.status = 'approved'
          AND ear.requester_attendee_profile_id = v_guest_profile_id
    );

    v_has_access_secret := nullif(trim(coalesce(p_access_code, '')), '') IS NOT NULL
        AND (
            p_access_code = v_event_access_code
            OR p_access_code = coalesce(v_private_slug, '')
        );

    v_can_view := v_visibility = 'public'
        OR v_is_host
        OR v_is_shared
        OR v_is_attendee
        OR v_has_profile_approved_access
        OR v_has_access_secret;

    IF NOT v_can_view THEN
        RETURN;
    END IF;

    -- Hosts see all attendees; callers see only their own rows (and proxies they added);
    -- anonymous/guest callers receive count-only projections (no names, emails, or IDs) for others.
    RETURN QUERY
    SELECT (CASE
        WHEN v_is_host
          OR (auth.uid() IS NOT NULL AND (ea.user_id = auth.uid() OR EXISTS (
              SELECT 1 FROM public.attendee_profiles ap
              WHERE ap.id = ea.attendee_profile_id AND ap.user_id = auth.uid()
          )))
          OR (v_guest_profile_id IS NOT NULL AND (ea.attendee_profile_id = v_guest_profile_id OR ea.added_by_attendee_profile_id = v_guest_profile_id))
        THEN ea
        WHEN auth.uid() IS NOT NULL AND (v_is_shared OR v_is_attendee OR v_has_access_secret)
        THEN jsonb_populate_record(NULL::public.event_attendees, to_jsonb(ea) || jsonb_build_object(
            'id', NULL, 'user_id', NULL, 'attendee_profile_id', NULL, 'guest_email', NULL,
            'whatsapp_number', NULL, 'resolved_user_id', NULL, 'added_by_attendee_profile_id', NULL
        ))
        ELSE jsonb_populate_record(NULL::public.event_attendees, to_jsonb(ea) || jsonb_build_object(
            'id', NULL, 'user_id', NULL, 'attendee_profile_id', NULL, 'guest_name', '',
            'guest_email', NULL, 'whatsapp_number', NULL, 'resolved_user_id', NULL,
            'added_by_type', NULL, 'added_by_attendee_profile_id', NULL
        ))
    END).*
    FROM public.event_attendees ea
    WHERE ea.event_id = p_event_id
      AND ea.status <> 'cancelled'
    ORDER BY ea.joined_at ASC;
END;
$function$;

REVOKE ALL ON FUNCTION public.list_event_attendees_for_view(uuid, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.list_event_attendees_for_view(uuid, text, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.list_event_interests_for_view(p_event_id uuid, p_access_code text DEFAULT NULL::text, p_session_token text DEFAULT NULL::text)
 RETURNS SETOF event_interests
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v_visibility TEXT;
    v_event_access_code TEXT;
    v_private_slug TEXT;
    v_guest_profile_id UUID := NULL;
    v_has_profile_approved_access BOOLEAN := false;
    v_can_view_named BOOLEAN := false;
    v_is_shared BOOLEAN := false;
    v_is_attendee BOOLEAN := false;
    v_is_host BOOLEAN := false;
    v_owns_interest BOOLEAN := false;
BEGIN
    SELECT
        COALESCE(e.visibility, CASE WHEN e.is_public THEN 'public' ELSE 'private' END),
        e.access_code,
        COALESCE(nullif(trim(e.private_slug), ''), nullif(trim(e.join_code), ''))
    INTO
        v_visibility,
        v_event_access_code,
        v_private_slug
    FROM public.events e
    WHERE e.id = p_event_id;

    IF v_visibility IS NULL THEN
        RETURN;
    END IF;

    v_is_host := auth.uid() IS NOT NULL AND public.is_event_host(p_event_id, auth.uid());

    IF nullif(trim(coalesce(p_session_token, '')), '') IS NOT NULL THEN
        SELECT s.attendee_profile_id
        INTO v_guest_profile_id
        FROM public.attendee_sessions s
        JOIN public.attendee_profiles ap ON ap.id = s.attendee_profile_id
        WHERE s.token = trim(p_session_token)
          AND s.expires_at > now()
          AND ap.user_id IS NULL
          AND ap.lalo_user_id IS NULL
          AND ap.whatsapp_verified_at IS NULL
        LIMIT 1;
    END IF;

    v_is_shared := auth.uid() IS NOT NULL AND public.is_event_shared_with_user_active(p_event_id, auth.uid());

    v_is_attendee := EXISTS (
        SELECT 1
        FROM public.event_attendees ea
        LEFT JOIN public.attendee_profiles ap ON ap.id = ea.attendee_profile_id
        WHERE ea.event_id = p_event_id
          AND ea.status IN ('confirmed', 'waitlist', 'pending_approval')
          AND (
              (auth.uid() IS NOT NULL AND (ea.user_id = auth.uid() OR ap.user_id = auth.uid()))
              OR (v_guest_profile_id IS NOT NULL AND (ea.attendee_profile_id = v_guest_profile_id OR ea.added_by_attendee_profile_id = v_guest_profile_id))
          )
    );

    v_has_profile_approved_access := v_guest_profile_id IS NOT NULL AND EXISTS (
        SELECT 1
        FROM public.event_access_requests ear
        WHERE ear.event_id = p_event_id
          AND ear.status = 'approved'
          AND ear.requester_attendee_profile_id = v_guest_profile_id
    );

    v_owns_interest := EXISTS (
        SELECT 1
        FROM public.event_interests ei
        WHERE ei.event_id = p_event_id
          AND ((auth.uid() IS NOT NULL AND ei.user_id = auth.uid())
            OR (v_guest_profile_id IS NOT NULL AND ei.attendee_profile_id = v_guest_profile_id))
    );

    v_can_view_named := v_is_host
        OR v_is_shared
        OR v_is_attendee
        OR v_has_profile_approved_access
        OR v_owns_interest
        OR (
            nullif(trim(coalesce(p_access_code, '')), '') IS NOT NULL
            AND (p_access_code = v_event_access_code OR p_access_code = coalesce(v_private_slug, ''))
        );

    IF v_visibility = 'public' AND NOT v_can_view_named THEN
        RETURN QUERY
        SELECT (jsonb_populate_record(NULL::public.event_interests, to_jsonb(ei) || jsonb_build_object(
            'id', NULL, 'user_id', NULL, 'attendee_profile_id', NULL, 'guest_email', NULL,
            'whatsapp_number', NULL, 'resolved_user_id', NULL, 'guest_name', ''
        ))).*
        FROM public.event_interests ei
        WHERE ei.event_id = p_event_id
        ORDER BY ei.created_at ASC;
        RETURN;
    END IF;

    IF NOT v_can_view_named THEN
        RETURN;
    END IF;

    RETURN QUERY
    SELECT (CASE
        WHEN v_is_host
          OR (auth.uid() IS NOT NULL AND (ei.user_id = auth.uid() OR EXISTS (
              SELECT 1 FROM public.attendee_profiles ap
              WHERE ap.id = ei.attendee_profile_id AND ap.user_id = auth.uid()
          )))
          OR (v_guest_profile_id IS NOT NULL AND ei.attendee_profile_id = v_guest_profile_id)
        THEN ei
        WHEN auth.uid() IS NOT NULL AND ei.visibility_mode = 'named' THEN jsonb_populate_record(NULL::public.event_interests, to_jsonb(ei) || jsonb_build_object(
            'id', NULL, 'user_id', NULL, 'attendee_profile_id', NULL, 'guest_email', NULL,
            'whatsapp_number', NULL, 'resolved_user_id', NULL
        ))
        ELSE jsonb_populate_record(NULL::public.event_interests, to_jsonb(ei) || jsonb_build_object(
            'id', NULL, 'user_id', NULL, 'attendee_profile_id', NULL, 'guest_email', NULL,
            'whatsapp_number', NULL, 'resolved_user_id', NULL, 'guest_name', ''
        ))
    END).*
    FROM public.event_interests ei
    WHERE ei.event_id = p_event_id
    ORDER BY ei.created_at ASC;
END;
$function$;

REVOKE ALL ON FUNCTION public.list_event_interests_for_view(uuid, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.list_event_interests_for_view(uuid, text, text) TO anon, authenticated, service_role;

-- 5. Token-scoped guest participation RPCs (strictly unclaimed token & own-profile isolated).
CREATE OR REPLACE FUNCTION public.toggle_event_interest(
    p_event_id uuid,
    p_guest_name text,
    p_guest_email text,
    p_visibility_mode text DEFAULT 'named',
    p_user_id uuid DEFAULT NULL,
    p_attendee_profile_id uuid DEFAULT NULL,
    p_session_token text DEFAULT NULL
) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_profile_id uuid;
    v_profile public.attendee_profiles%ROWTYPE;
    v_name text;
    v_email text := lower(trim(coalesce(p_guest_email, '')));
    v_existing_id uuid;
    v_existing_visibility text;
    v_interest_id uuid;
BEGIN
    IF v_user_id IS NOT NULL THEN
        SELECT ap.* INTO v_profile FROM public.attendee_profiles ap WHERE ap.user_id = v_user_id LIMIT 1;
        v_profile_id := v_profile.id;
        v_email := lower(trim(coalesce(auth.jwt() ->> 'email', v_email)));
    ELSE
        SELECT ap.* INTO v_profile
        FROM public.attendee_sessions s
        JOIN public.attendee_profiles ap ON ap.id = s.attendee_profile_id
        WHERE s.token = nullif(trim(p_session_token), '')
          AND s.expires_at > now()
          AND ap.user_id IS NULL
          AND ap.lalo_user_id IS NULL
          AND ap.whatsapp_verified_at IS NULL
        LIMIT 1;
        v_profile_id := v_profile.id;
        IF v_profile_id IS NOT NULL AND p_attendee_profile_id IS NOT NULL
           AND p_attendee_profile_id IS DISTINCT FROM v_profile_id THEN
            RETURN json_build_object('error', 'A valid guest session for this profile is required');
        END IF;
    END IF;
    IF v_profile_id IS NULL THEN
        RETURN json_build_object('error', 'A valid guest session or signed-in account is required');
    END IF;
    IF v_email = '' THEN
        v_email := lower(trim(coalesce(v_profile.email, '')));
    END IF;
    v_name := nullif(trim(concat_ws(' ', v_profile.first_name, v_profile.last_name)), '');
    v_name := coalesce(v_name, nullif(trim(coalesce(p_guest_name, '')), ''));
    IF p_event_id IS NULL OR v_name IS NULL OR v_email = '' THEN
        RETURN json_build_object('error', 'Missing interest details');
    END IF;
    IF p_visibility_mode NOT IN ('count_only', 'named') THEN
        RETURN json_build_object('error', 'Invalid visibility mode');
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.events e
        WHERE e.id = p_event_id AND e.status = 'scheduled'
    ) THEN
        RETURN json_build_object('error', 'Event not found');
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.event_attendees ea
        WHERE ea.event_id = p_event_id AND ea.status <> 'cancelled'
          AND coalesce(ea.added_by_type, 'self') <> 'proxy'
          AND ((v_user_id IS NOT NULL AND ea.user_id = v_user_id)
            OR (v_profile_id IS NOT NULL AND ea.attendee_profile_id = v_profile_id))
    ) THEN
        RETURN json_build_object('error', 'You are already in this activity');
    END IF;
    SELECT ei.id, ei.visibility_mode INTO v_existing_id, v_existing_visibility
    FROM public.event_interests ei
    WHERE ei.event_id = p_event_id
      AND ((v_user_id IS NOT NULL AND ei.user_id = v_user_id)
        OR ei.attendee_profile_id = v_profile_id)
    ORDER BY ei.created_at DESC LIMIT 1;
    IF v_existing_id IS NOT NULL THEN
        IF v_existing_visibility = p_visibility_mode THEN
            DELETE FROM public.event_interests WHERE id = v_existing_id;
            RETURN json_build_object('success', true, 'removed', true);
        END IF;
        UPDATE public.event_interests
        SET guest_name = v_name, guest_email = v_email, user_id = v_user_id,
            attendee_profile_id = v_profile_id, visibility_mode = p_visibility_mode, updated_at = now()
        WHERE id = v_existing_id;
        RETURN json_build_object('success', true, 'removed', false);
    END IF;
    INSERT INTO public.event_interests(event_id, user_id, attendee_profile_id, guest_name, guest_email, visibility_mode)
    VALUES (p_event_id, v_user_id, v_profile_id, v_name, v_email, p_visibility_mode)
    RETURNING id INTO v_interest_id;
    RETURN json_build_object('success', true, 'removed', false, 'interest_id', v_interest_id);
EXCEPTION WHEN unique_violation THEN
    RETURN json_build_object('error', 'Interest already exists for this activity');
WHEN OTHERS THEN
    RETURN json_build_object('error', SQLERRM);
END;
$function$;

REVOKE ALL ON FUNCTION public.toggle_event_interest(uuid, text, text, text, uuid, uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.toggle_event_interest(uuid, text, text, text, uuid, uuid, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_my_join_request_for_event(
    p_event_id uuid,
    p_guest_email text DEFAULT NULL,
    p_attendee_profile_id uuid DEFAULT NULL,
    p_session_token text DEFAULT NULL
) RETURNS json
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_profile_id uuid;
    v_row public.event_join_requests%ROWTYPE;
BEGIN
    IF v_user_id IS NOT NULL THEN
        SELECT ap.id INTO v_profile_id
        FROM public.attendee_profiles ap
        WHERE ap.user_id = v_user_id
        LIMIT 1;
    ELSE
        SELECT ap.id INTO v_profile_id
        FROM public.attendee_sessions s
        JOIN public.attendee_profiles ap ON ap.id = s.attendee_profile_id
        WHERE s.token = nullif(trim(p_session_token), '')
          AND s.expires_at > now()
          AND ap.user_id IS NULL
          AND ap.lalo_user_id IS NULL
          AND ap.whatsapp_verified_at IS NULL
        LIMIT 1;
        IF v_profile_id IS NULL THEN RETURN json_build_object('status', NULL); END IF;
        IF p_attendee_profile_id IS NOT NULL AND p_attendee_profile_id IS DISTINCT FROM v_profile_id THEN
            RETURN json_build_object('status', NULL);
        END IF;
    END IF;
    IF p_event_id IS NULL THEN RETURN json_build_object('error', 'Missing event'); END IF;
    SELECT jr.* INTO v_row FROM public.event_join_requests jr
    WHERE jr.event_id = p_event_id
      AND ((v_user_id IS NOT NULL AND jr.user_id = v_user_id)
        OR (v_profile_id IS NOT NULL AND jr.attendee_profile_id = v_profile_id))
    ORDER BY jr.created_at DESC LIMIT 1;
    IF NOT FOUND THEN RETURN json_build_object('status', NULL); END IF;
    RETURN json_build_object('id', v_row.id, 'status', v_row.status,
        'reviewed_at', v_row.reviewed_at, 'created_at', v_row.created_at);
END;
$function$;

REVOKE ALL ON FUNCTION public.get_my_join_request_for_event(uuid, text, uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_my_join_request_for_event(uuid, text, uuid, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.request_or_submit_rsvp_with_custom_answer(
    p_event_id uuid, p_guest_name text, p_guest_email text,
    p_attendee_profile_id uuid DEFAULT NULL, p_custom_join_answer text DEFAULT NULL,
    p_session_token text DEFAULT NULL
) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_profile_id uuid;
    v_profile public.attendee_profiles%ROWTYPE;
    v_email text := lower(trim(coalesce(p_guest_email, '')));
    v_name text;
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
        SELECT ap.* INTO v_profile FROM public.attendee_profiles ap WHERE ap.user_id = v_user_id LIMIT 1;
        v_profile_id := v_profile.id;
        v_email := lower(trim(coalesce(auth.jwt() ->> 'email', v_email)));
    ELSE
        SELECT ap.* INTO v_profile
        FROM public.attendee_sessions s
        JOIN public.attendee_profiles ap ON ap.id = s.attendee_profile_id
        WHERE s.token = nullif(trim(p_session_token), '')
          AND s.expires_at > now()
          AND ap.user_id IS NULL
          AND ap.lalo_user_id IS NULL
          AND ap.whatsapp_verified_at IS NULL
        LIMIT 1;
        v_profile_id := v_profile.id;
        IF v_profile_id IS NOT NULL AND p_attendee_profile_id IS NOT NULL
           AND p_attendee_profile_id IS DISTINCT FROM v_profile_id THEN
            RETURN json_build_object('error', 'A valid guest session for this profile is required');
        END IF;
    END IF;
    IF v_profile_id IS NULL THEN RETURN json_build_object('error', 'A valid guest session or signed-in account is required'); END IF;
    IF v_email = '' THEN
        v_email := lower(trim(coalesce(v_profile.email, '')));
    END IF;
    v_name := coalesce(nullif(trim(concat_ws(' ', v_profile.first_name, v_profile.last_name)), ''), nullif(trim(coalesce(p_guest_name, '')), ''));
    IF p_event_id IS NULL OR v_name IS NULL OR v_email = '' THEN RETURN json_build_object('error', 'Missing RSVP details'); END IF;
    IF EXISTS (SELECT 1 FROM public.event_attendees ea WHERE ea.event_id = p_event_id AND lower(ea.guest_email) = v_email
        AND NOT ((v_user_id IS NOT NULL AND ea.user_id = v_user_id) OR ea.attendee_profile_id = v_profile_id))
       OR EXISTS (SELECT 1 FROM public.event_join_requests jr WHERE jr.event_id = p_event_id AND lower(jr.guest_email) = v_email
        AND NOT ((v_user_id IS NOT NULL AND jr.user_id = v_user_id) OR jr.attendee_profile_id = v_profile_id)) THEN
        RETURN json_build_object('error', 'That contact email is already used for this activity');
    END IF;
    SELECT e.custom_join_field_config INTO v_field_config FROM public.events e
    WHERE e.id = p_event_id AND e.status = 'scheduled' AND coalesce(e.participation_mode, 'rsvp') = 'rsvp';
    IF NOT FOUND THEN RETURN json_build_object('error', 'Event not found'); END IF;
    IF jsonb_typeof(v_field_config) = 'object' THEN
        v_field_enabled := coalesce((v_field_config ->> 'enabled')::boolean, false);
        v_field_required := coalesce((v_field_config ->> 'required')::boolean, false);
        v_field_type := lower(coalesce(v_field_config ->> 'type', 'text'));
        v_field_label := nullif(trim(coalesce(v_field_config ->> 'label', '')), '');
    END IF;
    IF v_field_enabled THEN
        IF v_field_required AND v_answer IS NULL THEN RETURN json_build_object('error', coalesce(v_field_label, 'This field') || ' is required'); END IF;
        IF v_answer IS NOT NULL AND v_field_type = 'number' AND v_answer !~ '^-?[0-9]+(\.[0-9]+)?$' THEN RETURN json_build_object('error', 'Please enter a valid number'); END IF;
        IF v_answer IS NOT NULL AND v_field_type = 'select' AND NOT EXISTS (
            SELECT 1 FROM jsonb_array_elements_text(coalesce(v_field_config -> 'options', '[]'::jsonb)) o(value)
            WHERE lower(trim(o.value)) = lower(v_answer)) THEN RETURN json_build_object('error', 'Please choose one of the provided options'); END IF;
    ELSE v_answer := NULL;
    END IF;
    v_result := public.request_or_submit_rsvp(p_event_id, v_name, v_email, v_profile_id);
    IF coalesce(v_result ->> 'error', '') <> '' THEN RETURN v_result; END IF;

    -- Atomically clear only the caller's own saved interest once RSVP/request succeeds.
    DELETE FROM public.event_interests ei
    WHERE ei.event_id = p_event_id
      AND (
        (v_user_id IS NOT NULL AND ei.user_id = v_user_id)
        OR ei.attendee_profile_id = v_profile_id
      );

    IF v_answer IS NULL THEN RETURN v_result; END IF;
    BEGIN v_attendee_id := nullif(v_result ->> 'attendee_id', '')::uuid; EXCEPTION WHEN OTHERS THEN v_attendee_id := NULL; END;
    BEGIN v_request_id := nullif(v_result ->> 'request_id', '')::uuid; EXCEPTION WHEN OTHERS THEN v_request_id := NULL; END;
    IF v_attendee_id IS NOT NULL THEN
        INSERT INTO public.event_signup_field_answers(event_id, event_attendee_id, answer_value, field_label_snapshot)
        VALUES (p_event_id, v_attendee_id, v_answer, v_field_label)
        ON CONFLICT(event_attendee_id) DO UPDATE SET answer_value=EXCLUDED.answer_value, field_label_snapshot=EXCLUDED.field_label_snapshot, updated_at=now();
    END IF;
    IF v_request_id IS NOT NULL THEN
        INSERT INTO public.event_signup_field_answers(event_id, event_join_request_id, answer_value, field_label_snapshot)
        VALUES (p_event_id, v_request_id, v_answer, v_field_label)
        ON CONFLICT(event_join_request_id) DO UPDATE SET answer_value=EXCLUDED.answer_value, field_label_snapshot=EXCLUDED.field_label_snapshot, updated_at=now();
    END IF;
    RETURN v_result;
EXCEPTION WHEN OTHERS THEN RETURN json_build_object('error', SQLERRM);
END;
$function$;

REVOKE ALL ON FUNCTION public.request_or_submit_rsvp_with_custom_answer(uuid, text, text, uuid, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.request_or_submit_rsvp_with_custom_answer(uuid, text, text, uuid, text, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.submit_event_access_request(
    p_event_id uuid,
    p_requester_name text,
    p_requester_whatsapp text,
    p_requester_note text DEFAULT NULL,
    p_session_token text DEFAULT NULL
) RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_profile_id uuid := NULL;
    v_name text := nullif(trim(coalesce(p_requester_name, '')), '');
    v_whatsapp text := nullif(trim(coalesce(p_requester_whatsapp, '')), '');
    v_note text := nullif(trim(coalesce(p_requester_note, '')), '');
    v_request_id uuid;
BEGIN
    IF p_event_id IS NULL OR v_name IS NULL OR v_whatsapp IS NULL THEN
        RETURN json_build_object('error', 'Please add your name and WhatsApp number.');
    END IF;
    IF length(v_name) > 120 THEN
        RETURN json_build_object('error', 'Name is too long.');
    END IF;
    IF length(v_whatsapp) > 40 THEN
        RETURN json_build_object('error', 'WhatsApp number is too long.');
    END IF;
    IF v_note IS NOT NULL AND length(v_note) > 500 THEN
        RETURN json_build_object('error', 'Note is too long.');
    END IF;

    IF v_user_id IS NOT NULL THEN
        SELECT ap.id INTO v_profile_id
        FROM public.attendee_profiles ap
        WHERE ap.user_id = v_user_id
        LIMIT 1;
    ELSE
        SELECT ap.id INTO v_profile_id
        FROM public.attendee_sessions s
        JOIN public.attendee_profiles ap ON ap.id = s.attendee_profile_id
        WHERE s.token = nullif(trim(p_session_token), '')
          AND s.expires_at > now()
          AND ap.user_id IS NULL
          AND ap.lalo_user_id IS NULL
          AND ap.whatsapp_verified_at IS NULL
        LIMIT 1;
    END IF;

    IF v_user_id IS NULL AND v_profile_id IS NULL THEN
        RETURN json_build_object('error', 'A valid guest session or signed-in account is required');
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.events e
        WHERE e.id = p_event_id AND e.status = 'scheduled'
    ) THEN
        RETURN json_build_object('error', 'Event not found');
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.event_access_requests ear
        WHERE ear.event_id = p_event_id
          AND ear.status = 'pending'
          AND (
            lower(trim(coalesce(ear.requester_whatsapp, ''))) = lower(v_whatsapp)
            OR (v_profile_id IS NOT NULL AND ear.requester_attendee_profile_id = v_profile_id)
            OR (v_user_id IS NOT NULL AND ear.requester_user_id = v_user_id)
          )
    ) THEN
        RETURN json_build_object('error', 'You already have a pending request for this activity.');
    END IF;

    INSERT INTO public.event_access_requests (
        event_id,
        requester_user_id,
        requester_attendee_profile_id,
        requester_name,
        requester_whatsapp,
        requester_note,
        status
    )
    VALUES (
        p_event_id,
        v_user_id,
        v_profile_id,
        v_name,
        v_whatsapp,
        v_note,
        'pending'
    )
    RETURNING id INTO v_request_id;

    RETURN json_build_object(
        'success', true,
        'request_id', v_request_id,
        'status', 'pending'
    );
EXCEPTION WHEN OTHERS THEN
    RETURN json_build_object('error', SQLERRM);
END;
$function$;

REVOKE ALL ON FUNCTION public.submit_event_access_request(uuid, text, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.submit_event_access_request(uuid, text, text, text, text) TO anon, authenticated, service_role;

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
        WHERE s.token = nullif(trim(p_session_token), '')
          AND s.expires_at > now()
          AND ap.user_id IS NULL
          AND ap.lalo_user_id IS NULL
          AND ap.whatsapp_verified_at IS NULL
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
    BEGIN v_attendee_id := nullif(v_result ->> 'attendee_id', '')::uuid; EXCEPTION WHEN OTHERS THEN v_attendee_id := NULL; END;
    BEGIN v_request_id := nullif(v_result ->> 'request_id', '')::uuid; EXCEPTION WHEN OTHERS THEN v_request_id := NULL; END;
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

-- Drop first because live 20261126110000 created this overload with p_session_token DEFAULT NULL::text,
-- and PostgreSQL rejects removing parameter defaults via CREATE OR REPLACE.
DROP FUNCTION IF EXISTS public.cancel_attendee_with_promotion(uuid, text);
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

REVOKE ALL ON FUNCTION public.cancel_attendee_with_promotion(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.cancel_attendee_with_promotion(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_attendee_with_promotion(uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cancel_attendee_with_promotion(uuid, text) TO anon, authenticated, service_role;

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
        OR (
            v_source.user_id IS NULL
            AND v_source.lalo_user_id IS NULL
            AND v_source.whatsapp_verified_at IS NULL
            AND nullif(trim(coalesce(p_session_token, '')), '') IS NOT NULL
            AND EXISTS (
                SELECT 1 FROM public.attendee_sessions s
                WHERE s.token = trim(p_session_token) AND s.expires_at > now()
                  AND s.attendee_profile_id = p_source_profile_id
            )
        )
    ) INTO v_source_authorized;

    SELECT (
        v_target.user_id = auth.uid()
        OR (v_target.user_id IS NULL AND v_verified_email IS NOT NULL
            AND lower(trim(v_target.email)) = lower(trim(v_verified_email)))
        OR (
            v_target.user_id IS NULL
            AND v_target.lalo_user_id IS NULL
            AND v_target.whatsapp_verified_at IS NULL
            AND nullif(trim(coalesce(p_session_token, '')), '') IS NOT NULL
            AND EXISTS (
                SELECT 1 FROM public.attendee_sessions s
                WHERE s.token = trim(p_session_token) AND s.expires_at > now()
                  AND s.attendee_profile_id = p_target_profile_id
            )
        )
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
    DELETE FROM public.attendee_sessions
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

REVOKE ALL ON FUNCTION public.merge_attendee_profiles(uuid, uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.merge_attendee_profiles(uuid, uuid, text) TO authenticated, service_role;

-- 6. Guest own-bookings & own-interests RPCs:
-- Strictly unclaimed token-scoped and projecting only safe event fields (never access codes,
-- private slugs, host contacts, or exact locations for unconfirmed saves/requests).
CREATE OR REPLACE FUNCTION public.get_guest_bookings(
    p_session_token TEXT
) RETURNS TABLE (
    id UUID,
    event_id UUID,
    user_id UUID,
    attendee_profile_id UUID,
    guest_name TEXT,
    guest_email TEXT,
    status TEXT,
    joined_at TIMESTAMPTZ,
    promoted_at TIMESTAMPTZ,
    cancelled_at TIMESTAMPTZ,
    events JSONB
) AS $$
DECLARE
    v_profile_id UUID;
BEGIN
    SELECT s.attendee_profile_id
    INTO v_profile_id
    FROM public.attendee_sessions s
    JOIN public.attendee_profiles ap ON ap.id = s.attendee_profile_id
    WHERE s.token = nullif(trim(p_session_token), '')
      AND s.expires_at > now()
      AND ap.user_id IS NULL
      AND ap.lalo_user_id IS NULL
      AND ap.whatsapp_verified_at IS NULL
    LIMIT 1;

    IF v_profile_id IS NULL THEN
        RETURN;
    END IF;

    RETURN QUERY
    SELECT
        ea.id,
        ea.event_id,
        ea.user_id,
        ea.attendee_profile_id,
        ea.guest_name,
        ea.guest_email,
        ea.status,
        ea.joined_at,
        ea.promoted_at,
        ea.cancelled_at,
        jsonb_build_object(
            'id', e.id,
            'slug', COALESCE(e.public_slug, e.slug),
            'public_slug', COALESCE(e.public_slug, e.slug),
            'title', e.title,
            'public_summary', e.public_summary,
            'public_location_text', e.public_location_text,
            'location_text', CASE WHEN ea.status IN ('confirmed', 'waitlist') THEN e.location_text ELSE NULL END,
            'google_maps_url', CASE WHEN ea.status IN ('confirmed', 'waitlist') THEN e.google_maps_url ELSE NULL END,
            'starts_at', e.starts_at,
            'ends_at', e.ends_at,
            'timezone', e.timezone,
            'duration_minutes', e.duration_minutes,
            'capacity', e.capacity,
            'visibility', e.visibility,
            'is_public', e.is_public,
            'status', e.status,
            'participation_mode', COALESCE(e.participation_mode, 'rsvp'),
            'interest_visibility', COALESCE(e.interest_visibility, 'count_only'),
            'allow_waitlist', e.allow_waitlist,
            'require_host_approval_for_join', COALESCE(e.require_host_approval_for_join, false),
            'require_guest_email_for_join', COALESCE(e.require_guest_email_for_join, false),
            'activity_type', COALESCE(e.activity_type, 'kids')
        ) AS events
    FROM public.event_attendees ea
    JOIN public.events e
      ON e.id = ea.event_id
    WHERE ea.status <> 'cancelled'
      AND (
        (
          ea.attendee_profile_id = v_profile_id
          AND coalesce(ea.added_by_type, 'self') <> 'proxy'
        )
        OR (
          coalesce(ea.added_by_type, 'self') = 'proxy'
          AND ea.added_by_attendee_profile_id = v_profile_id
        )
      )
    ORDER BY ea.joined_at DESC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER STABLE SET search_path = public;

REVOKE ALL ON FUNCTION public.get_guest_bookings(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_guest_bookings(TEXT) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_guest_interests(
    p_session_token TEXT
) RETURNS TABLE (
    id UUID,
    event_id UUID,
    user_id UUID,
    attendee_profile_id UUID,
    guest_name TEXT,
    guest_email TEXT,
    visibility_mode TEXT,
    created_at TIMESTAMPTZ,
    updated_at TIMESTAMPTZ,
    status TEXT,
    events JSONB
) AS $$
DECLARE
    v_profile_id UUID;
BEGIN
    SELECT s.attendee_profile_id
    INTO v_profile_id
    FROM public.attendee_sessions s
    JOIN public.attendee_profiles ap ON ap.id = s.attendee_profile_id
    WHERE s.token = nullif(trim(p_session_token), '')
      AND s.expires_at > now()
      AND ap.user_id IS NULL
      AND ap.lalo_user_id IS NULL
      AND ap.whatsapp_verified_at IS NULL
    LIMIT 1;

    IF v_profile_id IS NULL THEN
        RETURN;
    END IF;

    RETURN QUERY
    SELECT
        ei.id,
        ei.event_id,
        ei.user_id,
        ei.attendee_profile_id,
        ei.guest_name,
        ei.guest_email,
        ei.visibility_mode,
        ei.created_at,
        ei.updated_at,
        'thinking'::TEXT AS status,
        jsonb_build_object(
            'id', e.id,
            'slug', COALESCE(e.public_slug, e.slug),
            'public_slug', COALESCE(e.public_slug, e.slug),
            'title', e.title,
            'public_summary', e.public_summary,
            'public_location_text', e.public_location_text,
            'location_text', NULL,
            'google_maps_url', NULL,
            'starts_at', e.starts_at,
            'ends_at', e.ends_at,
            'timezone', e.timezone,
            'duration_minutes', e.duration_minutes,
            'capacity', e.capacity,
            'visibility', e.visibility,
            'is_public', e.is_public,
            'status', e.status,
            'participation_mode', COALESCE(e.participation_mode, 'rsvp'),
            'interest_visibility', COALESCE(e.interest_visibility, 'count_only'),
            'allow_waitlist', e.allow_waitlist,
            'require_host_approval_for_join', COALESCE(e.require_host_approval_for_join, false),
            'require_guest_email_for_join', COALESCE(e.require_guest_email_for_join, false),
            'activity_type', COALESCE(e.activity_type, 'kids')
        ) AS events
    FROM public.event_interests ei
    JOIN public.events e
      ON e.id = ei.event_id
    WHERE ei.attendee_profile_id = v_profile_id
    ORDER BY ei.created_at DESC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER STABLE SET search_path = public;

REVOKE ALL ON FUNCTION public.get_guest_interests(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_guest_interests(TEXT) TO anon, authenticated, service_role;

NOTIFY pgrst, 'reload schema';
COMMIT;
