begin;
set local lock_timeout = '5s';
DROP FUNCTION IF EXISTS public.get_event_for_view(text, text);
DROP FUNCTION IF EXISTS public.get_event_for_view(text, text, text);
CREATE FUNCTION public.get_event_for_view(p_slug text, p_access_code text, p_session_token text)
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
    v_is_private_slug BOOLEAN := false;
    v_has_legacy_private_token BOOLEAN := false;
    v_guest_profile_id UUID := NULL;
    v_has_profile_approved_access BOOLEAN := false;
    v_can_view_full BOOLEAN := false;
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
        WHERE s.token = trim(p_session_token)
          AND s.expires_at > now()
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
    v_is_attendee := EXISTS (
        SELECT 1
        FROM public.event_attendees ea
        LEFT JOIN public.attendee_profiles ap ON ap.id = ea.attendee_profile_id
        WHERE ea.event_id = v_event.id
          AND ea.status IN ('confirmed', 'waitlist', 'pending_approval')
          AND (
              (auth.uid() IS NOT NULL AND (ea.user_id = auth.uid() OR ap.user_id = auth.uid()))
              OR (v_guest_profile_id IS NOT NULL AND ea.attendee_profile_id = v_guest_profile_id)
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
            WHEN v_visibility IN ('private', 'semi_public') AND NOT v_can_view_full THEN NULL
            ELSE v_event.location_text
        END,
        v_event.public_location_text,
        CASE
            WHEN v_visibility IN ('private', 'semi_public') AND NOT v_can_view_full THEN NULL
            ELSE v_event.google_maps_url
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
        CASE
            WHEN v_is_host THEN v_event.moderation_status
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderation_risk_level
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderation_action
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderation_confidence
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderation_reasons
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderation_input_hash
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderated_at
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderation_archived_at
            ELSE NULL
        END,
        CASE
            WHEN v_is_host THEN v_event.moderation_override
            ELSE NULL
        END,
        v_event.status,
        v_event.created_at,
        v_event.updated_at,
        v_can_view_full,
        coalesce(v_event.activity_type, 'kids');
END;
$function$;
REVOKE ALL ON FUNCTION public.get_event_for_view(text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_event_for_view(text, text, text) TO anon, authenticated;

DROP FUNCTION IF EXISTS public.get_guest_profile_by_session(text);
CREATE FUNCTION public.get_guest_profile_by_session(p_session_token text)
RETURNS TABLE(id uuid, email text, first_name text, last_name text, full_name text)
LANGUAGE sql
SECURITY DEFINER
VOLATILE
SET search_path = pg_catalog, public
AS $function$
  SELECT ap.id, ap.email, ap.first_name, ap.last_name, ap.full_name
  FROM public.attendee_sessions AS s
  JOIN public.attendee_profiles AS ap ON ap.id = s.attendee_profile_id
  WHERE s.token = nullif(trim(p_session_token), '')
    AND s.expires_at > pg_catalog.clock_timestamp()
    AND ap.user_id IS NULL
    AND ap.lalo_user_id IS NULL
    AND ap.whatsapp_verified_at IS NULL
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

  IF v_email IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.attendee_profiles AS existing WHERE lower(existing.email) = v_email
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

DROP FUNCTION IF EXISTS public.update_guest_profile_by_session(text, text, text, text);
CREATE FUNCTION public.update_guest_profile_by_session(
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

REVOKE ALL ON FUNCTION public.get_guest_profile_by_session(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.create_guest_session(text, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.update_guest_profile_by_session(text, text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_guest_profile_by_session(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_guest_session(text, text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.update_guest_profile_by_session(text, text, text, text) TO anon, authenticated;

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

REVOKE ALL ON FUNCTION public.merge_attendee_profiles(UUID, UUID, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.merge_attendee_profiles(UUID, UUID, TEXT) TO anon, authenticated;

REVOKE ALL ON FUNCTION public.merge_attendee_profiles(uuid, uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.merge_attendee_profiles(uuid, uuid, text) TO authenticated;

-- Keep the legacy two-argument read RPC available to older clients while routing
-- it through the same private-field projection as the token-aware function.
CREATE OR REPLACE FUNCTION public.get_event_for_view(
  p_slug text,
  p_access_code text DEFAULT NULL::text
) RETURNS TABLE(
  id uuid, slug text, title text, description text, public_summary text,
  location_text text, public_location_text text, google_maps_url text,
  starts_at timestamptz, timezone text, duration_minutes integer,
  ends_at timestamptz, capacity integer, host_user_id uuid, host_name text,
  host_contact_text text, show_host_publicly boolean, access_code text,
  visibility text, allow_waitlist boolean, require_host_approval_for_join boolean,
  require_guest_email_for_join boolean, is_public boolean,
  public_discovery_enabled boolean, moderation_status text,
  moderation_risk_level text, moderation_action text,
  moderation_confidence numeric, moderation_reasons text[],
  moderation_input_hash text, moderated_at timestamptz,
  moderation_archived_at timestamptz, moderation_override text,
  status text, created_at timestamptz, updated_at timestamptz,
  can_view_full_details boolean
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
  SELECT
    e.id, e.slug, e.title, e.description, e.public_summary,
    e.location_text, e.public_location_text, e.google_maps_url,
    e.starts_at, e.timezone, e.duration_minutes, e.ends_at, e.capacity,
    e.host_user_id, e.host_name, e.host_contact_text, e.show_host_publicly,
    e.access_code, e.visibility, e.allow_waitlist,
    e.require_host_approval_for_join, e.require_guest_email_for_join,
    e.is_public, e.public_discovery_enabled, e.moderation_status,
    e.moderation_risk_level, e.moderation_action, e.moderation_confidence,
    e.moderation_reasons, e.moderation_input_hash, e.moderated_at,
    e.moderation_archived_at, e.moderation_override, e.status,
    e.created_at, e.updated_at, e.can_view_full_details
  FROM public.get_event_for_view(p_slug, p_access_code, NULL::text) AS e;
$function$;
REVOKE ALL ON FUNCTION public.get_event_for_view(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_event_for_view(text, text) TO anon, authenticated;

REVOKE ALL ON FUNCTION public.cancel_attendee_with_promotion(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.cancel_attendee_with_promotion(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_attendee_with_promotion(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_attendee_with_promotion(uuid, text) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
