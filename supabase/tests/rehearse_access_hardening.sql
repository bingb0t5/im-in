BEGIN;
INSERT INTO auth.users(id,aud,role,email,email_confirmed_at,created_at,updated_at) VALUES
 ('10000000-0000-0000-0000-000000000001','authenticated','authenticated','host@example.test',now(),now(),now()),
 ('10000000-0000-0000-0000-000000000002','authenticated','authenticated','cohost@example.test',now(),now(),now()),
 ('10000000-0000-0000-0000-000000000003','authenticated','authenticated','member@example.test',now(),now(),now())
 ON CONFLICT(id) DO NOTHING;
INSERT INTO public.attendee_profiles(id,email,first_name,last_name,user_id)
VALUES ('20000000-0000-0000-0000-000000000001','member@example.test','Member','Test','10000000-0000-0000-0000-000000000003')
ON CONFLICT(id) DO NOTHING;
INSERT INTO public.attendee_profiles(id,email,first_name,last_name,user_id)
VALUES ('20000000-0000-0000-0000-000000000002','claim-source@example.test','Claim','Source',NULL)
ON CONFLICT(id) DO NOTHING;
INSERT INTO public.attendee_profiles(id,email,first_name,last_name,user_id)
VALUES ('20000000-0000-0000-0000-000000000003','returning-guest@example.test','Returning','Guest',NULL)
ON CONFLICT(id) DO NOTHING;
INSERT INTO public.attendee_sessions(id,attendee_profile_id,token,expires_at)
VALUES
 ('30000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000002','claim-session-token',now()+interval '1 day'),
 ('30000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000003','returning-session-token',now()+interval '2 days')
ON CONFLICT(id) DO NOTHING;
INSERT INTO public.events(id,slug,public_slug,private_slug,access_code,title,description,public_summary,location_text,public_location_text,google_maps_url,starts_at,timezone,capacity,host_user_id,host_name,host_contact_text,external_contact_mode,external_contact_value,visibility,allow_waitlist,require_host_approval_for_join,is_public,public_discovery_enabled,status,participation_mode,interest_visibility)
VALUES
 ('40000000-0000-0000-0000-000000000001','private-full','private-public','private-secret','access-secret','Private test','private description','Semi-public summary','private location','Central Town','https://maps.example.test/private',now()+interval '7 day','UTC',20,'10000000-0000-0000-0000-000000000001','Host Name','host-private-contact','manual','external-private','semi_public',true,false,true,true,'scheduled','rsvp','count_only'),
 ('40000000-0000-0000-0000-000000000002','public-full','public-full','public-secret','public-access','Public test','public description','Public summary','123 Exact Street','Riverside Area','https://maps.example.test/public',now()+interval '7 day','UTC',20,'10000000-0000-0000-0000-000000000001','Host Name','host-private-contact','manual','external-private','public',true,false,true,true,'scheduled','rsvp','count_only'),
 ('40000000-0000-0000-0000-000000000003','approval-event','approval-event','approval-secret','approval-access','Approval test','approval description','Approval summary','456 Approval Lane','North District','https://maps.example.test/approval',now()+interval '7 day','UTC',20,'10000000-0000-0000-0000-000000000001','Host Name','host-private-contact','manual','external-private','public',true,true,true,true,'scheduled','rsvp','count_only'),
 ('40000000-0000-0000-0000-000000000004','proxy-event','proxy-event','proxy-secret','proxy-access','Proxy test','proxy description','Proxy summary','789 Proxy Way','East Quarter','https://maps.example.test/proxy',now()+interval '7 day','UTC',20,'10000000-0000-0000-0000-000000000001','Host Name','host-private-contact','manual','external-private','public',true,false,true,true,'scheduled','rsvp','count_only'),
 ('40000000-0000-0000-0000-000000000005','fully-private','fully-private-public','fully-private-secret','fully-private-access','Private test','private description','Hidden','999 Secret Rd','Hidden Area','https://maps.example.test/secret',now()+interval '7 day','UTC',20,'10000000-0000-0000-0000-000000000001','Host Name','host-private-contact','manual','external-private','private',true,false,false,false,'scheduled','rsvp','count_only'),
 ('40000000-0000-0000-0000-000000000006','waitlist-event','waitlist-event','waitlist-secret','waitlist-access','Waitlist test','waitlist description','Waitlist summary','100 Waitlist Ave','West End','https://maps.example.test/waitlist',now()+interval '7 day','UTC',1,'10000000-0000-0000-0000-000000000001','Host Name','host-private-contact','manual','external-private','public',true,false,true,true,'scheduled','rsvp','count_only')
ON CONFLICT(id) DO NOTHING;
-- Public calendar fixtures must pass the normal moderation gate after insert.
UPDATE public.events SET moderation_override = 'mark_safe'
WHERE id = '40000000-0000-0000-0000-000000000002';
INSERT INTO public.event_attendees(id,event_id,attendee_profile_id,guest_name,guest_email,status,joined_at)
VALUES ('50000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000004',
  '20000000-0000-0000-0000-000000000002','Claim Source','claim-source@example.test','confirmed',now());
INSERT INTO public.event_gallery_images (
  event_id, storage_path, original_file_name, file_size_bytes, sort_order,
  public_visibility_status, public_moderation_reasons, public_moderation_confidence,
  public_moderated_at, public_hidden_at, public_hidden_reason, review_requested_at, report_count
)
SELECT e.id, 'rehearsal/' || e.slug || '-' || img.sort_order || '.jpg', 'original.jpg', 1,
       img.sort_order, img.status, ARRAY['fixture'], 0.9,
       now(), img.hidden_at, img.hidden_reason, now(), 2
FROM public.events e
CROSS JOIN (VALUES (1, 'approved', NULL::timestamptz, NULL),
                   (2, 'approved', now(), 'fixture hide'),
                   (3, 'pending', NULL, NULL),
                   (4, 'private_only', NULL, NULL)) AS img(sort_order, status, hidden_at, hidden_reason)
WHERE e.id IN ('40000000-0000-0000-0000-000000000001', '40000000-0000-0000-0000-000000000005');
INSERT INTO public.event_gallery_images(event_id,storage_path,file_size_bytes,public_visibility_status)
VALUES ('40000000-0000-0000-0000-000000000002','rehearsal/public-private.jpg',1,'private_only');
INSERT INTO public.event_interests(event_id,guest_name,guest_email,visibility_mode)
VALUES ('40000000-0000-0000-0000-000000000002','Named Guest','named@example.test','named');
INSERT INTO public.event_hosts(event_id,user_id,added_by_user_id)
VALUES ('40000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001')
ON CONFLICT(event_id,user_id) DO NOTHING;

SET ROLE anon;
SELECT set_config('request.jwt.claims','{"role":"anon"}',true);
DO $anon_rehearsal$
DECLARE
  v_session jsonb;
  v_token text;
  v_profile_id uuid;
  v_guest_b_session jsonb;
  v_guest_b_token text;
  v_guest_b_profile_id uuid;
  v_reissued jsonb;
  v_rotated_token text;
  v_attendee_id uuid;
  v_proxy_id uuid;
  v_waitlist_id uuid;
  v_row record;
  v_json jsonb;
  v_result jsonb;
  v_count integer;
  v_table text;
  v_gallery_slug text;
  v_refused boolean;
  v_blocked_tables text[] := ARRAY[
    'public.attendee_profiles',
    'public.attendee_sessions',
    'public.events',
    'public.event_attendees',
    'public.event_interests',
    'public.event_join_requests',
    'public.event_access_requests'
  ];
BEGIN
  -- 1. Bounded unsigned guest registration returns only allowlisted fields + own token.
  v_session := public.create_guest_session('Fresh','Guest','fresh@example.test');
  v_token := v_session->>'token';
  v_profile_id := (v_session->'profile'->>'id')::uuid;
  IF v_token IS NULL OR length(v_token) < 32 THEN
    RAISE EXCEPTION 'guest signup did not return a high-entropy token';
  END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(v_session->'profile')) <> 5 OR (v_session->'profile') ? 'user_id' THEN
    RAISE EXCEPTION 'guest signup payload exposed fields outside allowlist';
  END IF;
  SELECT to_jsonb(p) INTO v_json FROM public.get_guest_profile_by_session(v_token) p;
  IF v_json IS NULL OR v_json ? 'user_id' OR v_json ? 'whatsapp_number' THEN
    RAISE EXCEPTION 'fresh guest lookup exposed unsafe fields';
  END IF;

  -- Registering with an already-existing email never discloses or attaches to that profile.
  v_guest_b_session := public.create_guest_session('Second','Guest','fresh@example.test');
  v_guest_b_token := v_guest_b_session->>'token';
  v_guest_b_profile_id := (v_guest_b_session->'profile'->>'id')::uuid;
  IF v_guest_b_profile_id = v_profile_id OR (v_guest_b_session->'profile'->>'email') = 'fresh@example.test' THEN
    RAISE EXCEPTION 'guest signup with colliding email attached to or exposed existing profile';
  END IF;

  -- Guest profile update stays scoped to caller's own token and refuses email collision.
  SELECT * INTO v_row FROM public.update_guest_profile_by_session(v_token,'Returning','Guest','fresh@example.test');
  IF v_row.first_name <> 'Returning' THEN RAISE EXCEPTION 'returning guest update failed'; END IF;
  v_refused := false;
  BEGIN
    PERFORM public.update_guest_profile_by_session(v_guest_b_token, NULL, NULL, 'fresh@example.test');
  EXCEPTION WHEN OTHERS THEN
    v_refused := true;
  END;
  IF NOT v_refused THEN RAISE EXCEPTION 'guest B hijacked guest A email via profile update'; END IF;

  -- 2. Existing unsigned guest session continues and can be seamlessly reissued without sign-in.
  SELECT * INTO v_row FROM public.get_guest_profile_by_session('returning-session-token');
  IF v_row.id IS DISTINCT FROM '20000000-0000-0000-0000-000000000003'::uuid THEN
    RAISE EXCEPTION 'existing unclaimed guest session failed to continue';
  END IF;
  v_reissued := public.reissue_guest_session('returning-session-token');
  v_rotated_token := v_reissued->>'token';
  IF v_rotated_token IS NULL OR v_rotated_token = 'returning-session-token'
     OR (v_reissued->'profile'->>'id')::uuid <> '20000000-0000-0000-0000-000000000003'::uuid THEN
    RAISE EXCEPTION 'guest session reissue did not rotate token for same profile';
  END IF;
  IF EXISTS (SELECT 1 FROM public.get_guest_profile_by_session('returning-session-token')) THEN
    RAISE EXCEPTION 'replaced guest token remained usable after reissue';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.get_guest_profile_by_session(v_rotated_token)) THEN
    RAISE EXCEPTION 'reissued guest token failed validation';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.get_guest_bookings('claim-session-token')
                 WHERE id = '50000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'unclaimed token could not read its booking';
  END IF;

  -- 3. Public event views & queries redact guest emails, exact locations, and access codes.
  SELECT * INTO v_row FROM public.list_public_calendar_events() WHERE slug = 'public-full';
  IF v_row.id IS NULL OR v_row.public_location_text <> 'Riverside Area'
     OR v_row.location_text IS NOT NULL OR v_row.access_code IS NOT NULL THEN
    RAISE EXCEPTION 'public calendar leaked exact location or access code or hid public location';
  END IF;
  IF EXISTS (SELECT 1 FROM public.list_public_calendar_events() WHERE slug = 'fully-private-public') THEN
    RAISE EXCEPTION 'private event appeared on public calendar';
  END IF;

  SELECT * INTO v_row FROM public.get_event_for_view('public-full', NULL, NULL);
  IF v_row.description <> 'public description'
     OR v_row.public_location_text <> 'Riverside Area'
     OR v_row.location_text IS NOT NULL
     OR v_row.google_maps_url IS NOT NULL
     OR v_row.access_code IS NOT NULL
     OR v_row.private_slug IS NOT NULL
     OR v_row.host_contact_text IS NOT NULL THEN
    RAISE EXCEPTION 'public event view exposed exact location, access code, or private fields to unjoined viewer';
  END IF;

  SELECT * INTO v_row FROM public.get_event_for_view('private-public',NULL,v_token);
  IF v_row.description IS NOT NULL OR v_row.location_text IS NOT NULL OR v_row.google_maps_url IS NOT NULL OR v_row.access_code IS NOT NULL OR v_row.host_user_id IS NOT NULL OR v_row.private_slug IS NOT NULL THEN
    RAISE EXCEPTION 'anonymous private-link fields leaked without secret';
  END IF;
  SELECT * INTO v_row FROM public.get_event_for_view('private-public','wrong-secret',v_token);
  IF v_row.description IS NOT NULL THEN RAISE EXCEPTION 'invalid private link unlocked event details'; END IF;
  SELECT * INTO v_row FROM public.get_event_for_view('private-secret',NULL,v_token);
  IF v_row.description IS NULL OR v_row.location_text IS NULL OR v_row.host_contact_text IS NOT NULL OR v_row.external_contact_value IS NOT NULL OR v_row.access_code IS NOT NULL THEN
    RAISE EXCEPTION 'private link did not open only intended private fields';
  END IF;
  IF (SELECT count(*) FROM public.list_event_gallery_for_view('private-public',NULL,NULL)) <> 0 THEN RAISE EXCEPTION 'private gallery visible without access'; END IF;
  IF (SELECT count(*) FROM public.list_event_gallery_for_view('fully-private-public',NULL,NULL)) <> 0 THEN RAISE EXCEPTION 'fully private gallery visible without access'; END IF;
  FOREACH v_gallery_slug IN ARRAY ARRAY['private-secret', 'fully-private-secret'] LOOP
    SELECT * INTO STRICT v_row FROM public.list_event_gallery_for_view(v_gallery_slug,NULL,NULL);
    IF v_row.sort_order IS DISTINCT FROM 1 OR v_row.public_visibility_status IS DISTINCT FROM 'approved' THEN
      RAISE EXCEPTION 'private link did not return the approved, unhidden gallery image';
    END IF;
    IF num_nonnulls(v_row.storage_bucket, v_row.storage_path, v_row.original_file_name,
                    v_row.public_moderation_reasons, v_row.public_moderation_confidence,
                    v_row.public_moderated_at, v_row.public_hidden_at, v_row.public_hidden_reason,
                    v_row.review_requested_at, v_row.report_count) <> 0 THEN
      RAISE EXCEPTION 'private link returned restricted gallery metadata';
    END IF;
  END LOOP;
  RAISE NOTICE 'PASS: unsigned private and semi-public link viewers see only approved, unhidden images with metadata redacted';
  IF (SELECT count(*) FROM public.list_event_gallery_for_view('public-full',NULL,NULL)) <> 0 THEN RAISE EXCEPTION 'private-only public event image exposed'; END IF;
  SELECT * INTO v_row FROM public.get_event_for_view('private-public',NULL);
  IF v_row.description IS NOT NULL OR v_row.access_code IS NOT NULL THEN RAISE EXCEPTION 'legacy event RPC bypasses hardened projection'; END IF;

  -- 4. Unsigned guest SAVE (interest) + public count + redaction of guest_interests event payload.
  v_result := public.toggle_event_interest('40000000-0000-0000-0000-000000000002','Returning Guest','fresh@example.test','count_only',NULL,v_profile_id,v_token)::jsonb;
  IF (v_result->>'success') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'interest toggle failed: %',v_result; END IF;
  SELECT events INTO v_json FROM public.get_guest_interests(v_token) LIMIT 1;
  IF v_json IS NULL OR v_json ? 'access_code' OR v_json ? 'private_slug' OR v_json ? 'host_contact_text'
     OR v_json->>'location_text' IS NOT NULL OR v_json->>'google_maps_url' IS NOT NULL THEN
    RAISE EXCEPTION 'get_guest_interests exposed exact location or private event fields: %', v_json;
  END IF;
  -- Cross-guest isolation: Guest B cannot save as Guest A or read Guest A's interest.
  v_result := public.toggle_event_interest('40000000-0000-0000-0000-000000000002','Second Guest',NULL,'count_only',NULL,v_profile_id,v_guest_b_token)::jsonb;
  IF v_result->>'error' IS NULL THEN RAISE EXCEPTION 'guest B mutated guest A interest'; END IF;
  SELECT count(*) INTO v_count FROM public.list_event_interests_for_view('40000000-0000-0000-0000-000000000002',NULL,NULL);
  IF v_count <> 2 THEN RAISE EXCEPTION 'public count omitted an interest'; END IF;
  IF EXISTS (SELECT 1 FROM public.list_event_interests_for_view('40000000-0000-0000-0000-000000000002',NULL,NULL) i WHERE i.guest_name <> '' OR i.guest_email IS NOT NULL OR i.attendee_profile_id IS NOT NULL OR i.user_id IS NOT NULL) THEN
    RAISE EXCEPTION 'public interest count exposed guest identity';
  END IF;
  IF EXISTS (SELECT 1 FROM public.list_event_interests_for_view('40000000-0000-0000-0000-000000000002',NULL,v_guest_b_token) i WHERE i.guest_name <> '' OR i.guest_email IS NOT NULL OR i.attendee_profile_id IS NOT NULL) THEN
    RAISE EXCEPTION 'guest B read guest A interest identity';
  END IF;

  -- 5. Unsigned guest JOIN + atomic interest cleanup + exact location unlock ONLY for joined guest.
  v_result := public.request_or_submit_rsvp_with_custom_answer('40000000-0000-0000-0000-000000000002','Returning Guest','fresh@example.test',v_profile_id,NULL,v_token)::jsonb;
  IF (v_result->>'status') IS DISTINCT FROM 'confirmed' OR v_result->>'attendee_id' IS NULL THEN RAISE EXCEPTION 'fresh guest RSVP failed: %',v_result; END IF;
  v_attendee_id := (v_result->>'attendee_id')::uuid;
  IF EXISTS (SELECT 1 FROM public.get_guest_interests(v_token) WHERE event_id = '40000000-0000-0000-0000-000000000002') THEN
    RAISE EXCEPTION 'RSVP did not atomically clear guest saved interest';
  END IF;
  SELECT * INTO v_row FROM public.get_event_for_view('public-full', NULL, v_token);
  IF v_row.location_text IS DISTINCT FROM '123 Exact Street' OR v_row.google_maps_url IS DISTINCT FROM 'https://maps.example.test/public'
     OR v_row.access_code IS NOT NULL OR v_row.private_slug IS NOT NULL THEN
    RAISE EXCEPTION 'joined guest did not see exact location or saw forbidden host secrets';
  END IF;
  SELECT events INTO v_json FROM public.get_guest_bookings(v_token) WHERE id = v_attendee_id;
  IF v_json IS NULL OR v_json ? 'access_code' OR v_json ? 'private_slug' OR v_json ? 'host_contact_text'
     OR (v_json->>'location_text') IS DISTINCT FROM '123 Exact Street' THEN
    RAISE EXCEPTION 'get_guest_bookings exposed secrets or missed confirmed location: %', v_json;
  END IF;

  -- Cross-guest & anonymous attendee isolation: aggregate count stays intact while names/emails/IDs stay hidden.
  SELECT count(*) INTO v_count FROM public.list_event_attendees_for_view('40000000-0000-0000-0000-000000000002', NULL, NULL);
  IF v_count <> 1 THEN RAISE EXCEPTION 'public attendee count mismatch'; END IF;
  IF EXISTS (SELECT 1 FROM public.list_event_attendees_for_view('40000000-0000-0000-0000-000000000002', NULL, NULL) a
             WHERE a.guest_name <> '' OR a.guest_email IS NOT NULL OR a.id IS NOT NULL OR a.attendee_profile_id IS NOT NULL) THEN
    RAISE EXCEPTION 'anonymous caller dumped attendee identity or email';
  END IF;
  IF EXISTS (SELECT 1 FROM public.list_event_attendees_for_view('40000000-0000-0000-0000-000000000002', NULL, v_guest_b_token) a
             WHERE a.guest_name <> '' OR a.guest_email IS NOT NULL OR a.id IS NOT NULL OR a.attendee_profile_id IS NOT NULL) THEN
    RAISE EXCEPTION 'guest B read guest A participation or email';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.list_event_attendees_for_view('40000000-0000-0000-0000-000000000002', NULL, v_token) a
                 WHERE a.id = v_attendee_id AND a.attendee_profile_id = v_profile_id) THEN
    RAISE EXCEPTION 'guest A could not see own RSVP row';
  END IF;
  v_result := public.request_or_submit_rsvp_with_custom_answer('40000000-0000-0000-0000-000000000002','Spoof','spoof@example.test',v_profile_id,NULL,v_guest_b_token)::jsonb;
  IF v_result->>'error' IS NULL THEN RAISE EXCEPTION 'guest B submitted RSVP targeting guest A profile'; END IF;
  v_result := public.cancel_attendee_with_promotion(v_attendee_id, v_guest_b_token)::jsonb;
  IF v_result->>'error' IS NULL THEN RAISE EXCEPTION 'unrelated guest session cancelled another profile RSVP'; END IF;
  v_result := public.cancel_attendee_with_promotion(v_attendee_id, v_token)::jsonb;
  IF (v_result->>'success') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'guest cancellation failed: %',v_result; END IF;
  RAISE NOTICE 'PASS: unsigned guest joined by RSVP and cancelled their own booking';

  -- 6. Unsigned guest WAITLIST + promotion on cancellation.
  v_result := public.request_or_submit_rsvp_with_custom_answer('40000000-0000-0000-0000-000000000006','Returning Guest','fresh@example.test',v_profile_id,NULL,v_token)::jsonb;
  IF (v_result->>'status') IS DISTINCT FROM 'confirmed' THEN RAISE EXCEPTION 'waitlist fixture first join failed: %', v_result; END IF;
  v_attendee_id := (v_result->>'attendee_id')::uuid;
  v_result := public.request_or_submit_rsvp_with_custom_answer('40000000-0000-0000-0000-000000000006','Second Guest',NULL,v_guest_b_profile_id,NULL,v_guest_b_token)::jsonb;
  IF (v_result->>'status') IS DISTINCT FROM 'waitlist' OR (v_result->>'result') IS DISTINCT FROM 'joined_waitlist' THEN
    RAISE EXCEPTION 'unsigned guest waitlist join failed: %', v_result;
  END IF;
  v_waitlist_id := (v_result->>'attendee_id')::uuid;
  v_result := public.cancel_attendee_with_promotion(v_attendee_id, v_token)::jsonb;
  IF (v_result->>'success') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'cancel for waitlist promotion failed: %', v_result; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.get_guest_bookings(v_guest_b_token) WHERE id = v_waitlist_id AND status = 'confirmed') THEN
    RAISE EXCEPTION 'waitlisted guest was not promoted to confirmed';
  END IF;

  -- 7. Unsigned guest ASK (host-approval join request + semi-public access request).
  v_result := public.request_or_submit_rsvp_with_custom_answer('40000000-0000-0000-0000-000000000003','Returning Guest','fresh@example.test',v_profile_id,NULL,v_token)::jsonb;
  IF (v_result->>'result') IS DISTINCT FROM 'request_pending' OR v_result->>'request_id' IS NULL THEN RAISE EXCEPTION 'join request creation/status failed: %',v_result; END IF;
  v_json := public.get_my_join_request_for_event('40000000-0000-0000-0000-000000000003',NULL,v_profile_id,v_token)::jsonb;
  IF (v_json->>'status') IS DISTINCT FROM 'pending' THEN RAISE EXCEPTION 'join-request status lookup failed: %',v_json; END IF;
  v_json := public.get_my_join_request_for_event('40000000-0000-0000-0000-000000000003','fresh@example.test',v_profile_id,v_guest_b_token)::jsonb;
  IF v_json->>'status' IS NOT NULL THEN RAISE EXCEPTION 'guest B read guest A join request status: %', v_json; END IF;
  SELECT * INTO v_row FROM public.get_event_for_view('approval-event', NULL, v_token);
  IF v_row.location_text IS NOT NULL OR v_row.google_maps_url IS NOT NULL THEN
    RAISE EXCEPTION 'pending unapproved requester saw exact location';
  END IF;

  v_result := public.submit_event_access_request('40000000-0000-0000-0000-000000000001','Returning Guest','+64210000001','Would love to join',v_token)::jsonb;
  IF (v_result->>'success') IS DISTINCT FROM 'true' OR (v_result->>'status') IS DISTINCT FROM 'pending' THEN
    RAISE EXCEPTION 'unsigned guest access request failed: %', v_result;
  END IF;
  v_result := public.submit_event_access_request('40000000-0000-0000-0000-000000000001','Returning Guest','+64210000001','Duplicate',v_token)::jsonb;
  IF v_result->>'error' IS NULL THEN RAISE EXCEPTION 'duplicate pending access request was not blocked'; END IF;
  v_result := public.submit_event_access_request('40000000-0000-0000-0000-000000000001','No Token','+64210000002',NULL,NULL)::jsonb;
  IF v_result->>'error' IS NULL THEN RAISE EXCEPTION 'tokenless anonymous caller submitted access request'; END IF;

  -- 8. Unsigned guest proxy RSVP and cancellation.
  v_result := public.add_proxy_attendee_with_custom_answer('40000000-0000-0000-0000-000000000004','Proxy Child',v_profile_id,NULL,NULL,v_token,NULL)::jsonb;
  IF v_result->>'error' IS NOT NULL OR v_result->>'attendee_id' IS NULL THEN RAISE EXCEPTION 'proxy RSVP failed: %',v_result; END IF;
  v_proxy_id := (v_result->>'attendee_id')::uuid;
  IF NOT EXISTS (SELECT 1 FROM public.get_guest_bookings(v_token) WHERE id = v_proxy_id AND status = 'confirmed') THEN
    RAISE EXCEPTION 'confirmed proxy RSVP missing from guest bookings';
  END IF;
  v_result := public.cancel_attendee_with_promotion(v_proxy_id, v_token)::jsonb;
  IF (v_result->>'success') IS DISTINCT FROM 'true'
     OR EXISTS (SELECT 1 FROM public.get_guest_bookings(v_token) WHERE id = v_proxy_id) THEN
    RAISE EXCEPTION 'unsigned guest proxy cancellation failed: %',v_result;
  END IF;
  RAISE NOTICE 'PASS: unsigned guest added and cancelled their proxy booking';

  -- 9. Direct anonymous table reads and writes are refused across all hardened tables.
  FOREACH v_table IN ARRAY v_blocked_tables LOOP
    v_refused := false;
    BEGIN
      EXECUTE format('SELECT 1 FROM %s LIMIT 1', v_table);
    EXCEPTION WHEN insufficient_privilege THEN
      v_refused := true;
    END;
    IF NOT v_refused THEN
      RAISE EXCEPTION 'direct anonymous SELECT on % was not refused', v_table;
    END IF;
  END LOOP;
  BEGIN
    INSERT INTO public.attendee_profiles(email, first_name) VALUES ('old-client@example.test', 'Old');
    RAISE EXCEPTION 'legacy anon guest profile insert succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    INSERT INTO public.attendee_sessions(attendee_profile_id, token, expires_at)
    VALUES (v_profile_id, 'old-client-token', now() + interval '1 day');
    RAISE EXCEPTION 'legacy anon guest session insert succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    INSERT INTO public.event_access_requests(event_id, requester_name, requester_whatsapp, status)
    VALUES ('40000000-0000-0000-0000-000000000001', 'Spoof', '+64000', 'pending');
    RAISE EXCEPTION 'direct anon access request insert succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END;
$anon_rehearsal$;
RESET ROLE;

-- Verify sliding continuation actually extended the returning guest session.
DO $verify_extension$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.attendee_sessions
    WHERE attendee_profile_id = '20000000-0000-0000-0000-000000000003'
      AND expires_at > now() + interval '25 days'
  ) THEN
    RAISE EXCEPTION 'reissued/continued guest session does not have refreshed expiry';
  END IF;
END;
$verify_extension$;

SET ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"10000000-0000-0000-0000-000000000001","email":"host@example.test"}',true);
DO $host_rehearsal$
DECLARE v_row record;
BEGIN
  SELECT * INTO v_row FROM public.get_event_for_view('private-public',NULL,NULL);
  IF v_row.description IS NULL OR v_row.host_contact_text <> 'host-private-contact' OR v_row.external_contact_value <> 'external-private' OR v_row.access_code <> 'access-secret' THEN RAISE EXCEPTION 'host private access failed'; END IF;
  IF (SELECT count(*) FROM public.list_event_gallery_for_view('private-public',NULL,NULL)) <> 4
     OR (SELECT count(*) FROM public.list_event_gallery_for_view('fully-private-public',NULL,NULL)) <> 4 THEN
    RAISE EXCEPTION 'host cannot view all images in private and semi-public galleries';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.list_event_gallery_for_view('fully-private-public',NULL,NULL)
    WHERE sort_order = 2 AND storage_path IS NOT NULL AND original_file_name = 'original.jpg'
      AND public_hidden_at IS NOT NULL AND public_hidden_reason = 'fixture hide' AND report_count = 2
  ) THEN
    RAISE EXCEPTION 'host cannot view private image storage and moderation metadata';
  END IF;
  RAISE NOTICE 'PASS: host can view all private and semi-public gallery images and their metadata';
END;
$host_rehearsal$;
RESET ROLE;

SET ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"10000000-0000-0000-0000-000000000002","email":"cohost@example.test"}',true);
DO $cohost_rehearsal$
DECLARE v_row record;
BEGIN
  SELECT * INTO v_row FROM public.get_event_for_view('private-public',NULL,NULL);
  IF v_row.description IS NULL OR v_row.host_contact_text <> 'host-private-contact' OR v_row.access_code <> 'access-secret' THEN RAISE EXCEPTION 'co-host private access failed'; END IF;
END;
$cohost_rehearsal$;
RESET ROLE;

SET ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"10000000-0000-0000-0000-000000000003","email":"member@example.test"}',true);
DO $signed_in_rehearsal$
DECLARE
  v_count integer;
  v_result jsonb;
BEGIN
  UPDATE public.attendee_profiles
  SET user_id = auth.uid()
  WHERE id = '20000000-0000-0000-0000-000000000001';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN RAISE EXCEPTION 'signed-in profile update failed'; END IF;

  INSERT INTO public.attendee_sessions (attendee_profile_id, token, expires_at)
  VALUES ('20000000-0000-0000-0000-000000000001', 'signed-in-only-test-token', now() + interval '1 day');
  IF NOT EXISTS (SELECT 1 FROM public.attendee_sessions
                 WHERE token = 'signed-in-only-test-token' AND expires_at = '-infinity'::timestamptz) THEN
    RAISE EXCEPTION 'session on an owned profile retained bearer-token validity';
  END IF;

  v_result := public.request_or_submit_rsvp_with_custom_answer(
    '40000000-0000-0000-0000-000000000002', 'Member Test', 'member@example.test',
    '20000000-0000-0000-0000-000000000001', NULL, NULL
  )::jsonb;
  IF v_result->>'error' IS NOT NULL OR v_result->>'attendee_id' IS NULL THEN
    RAISE EXCEPTION 'signed-in RSVP without a guest token failed: %', v_result;
  END IF;
  v_result := public.cancel_attendee_with_promotion(
    p_attendee_id => (v_result->>'attendee_id')::uuid
  )::jsonb;
  IF v_result->>'error' IS NOT NULL THEN
    RAISE EXCEPTION 'legacy signed-in cancellation without a guest token failed: %', v_result;
  END IF;
END;
$signed_in_rehearsal$;
RESET ROLE;

UPDATE public.attendee_profiles SET user_id='10000000-0000-0000-0000-000000000003'
WHERE id='20000000-0000-0000-0000-000000000002';

SET ROLE anon;
SELECT set_config('request.jwt.claims','{"role":"anon"}',true);
DO $claimed_guest_rehearsal$
DECLARE v_refused boolean := false;
BEGIN
  IF EXISTS (SELECT 1 FROM public.get_guest_profile_by_session('claim-session-token')) THEN
    RAISE EXCEPTION 'claimed guest profile remained guest-readable';
  END IF;
  IF EXISTS (SELECT 1 FROM public.get_guest_bookings('claim-session-token')) THEN
    RAISE EXCEPTION 'claimed token remained usable for guest bookings';
  END IF;
  IF public.cancel_attendee_with_promotion(
       '50000000-0000-0000-0000-000000000001', 'claim-session-token'
     )::jsonb->>'error' IS NULL THEN
    RAISE EXCEPTION 'expired guest credential could still cancel a booking';
  END IF;
  BEGIN
    PERFORM public.reissue_guest_session('claim-session-token');
  EXCEPTION WHEN OTHERS THEN
    v_refused := true;
  END;
  IF NOT v_refused THEN
    RAISE EXCEPTION 'claimed guest token was reissued';
  END IF;
END;
$claimed_guest_rehearsal$;
RESET ROLE;

SET ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"10000000-0000-0000-0000-000000000003","email":"member@example.test"}',true);
DO $owned_merge_rehearsal$
DECLARE v_row public.attendee_profiles%ROWTYPE; v_count integer;
BEGIN
  IF EXISTS (SELECT 1 FROM public.get_guest_profile_by_session('claim-session-token')) THEN RAISE EXCEPTION 'claimed guest profile remained guest-readable'; END IF;
  PERFORM public.merge_attendee_profiles('20000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000001','claim-session-token');
  SELECT count(*) INTO v_count FROM public.attendee_sessions WHERE token='claim-session-token';
  IF v_count <> 0 THEN RAISE EXCEPTION 'merge left source guest sessions usable'; END IF;
  SELECT * INTO v_row FROM public.attendee_profiles WHERE id='20000000-0000-0000-0000-000000000001';
  IF v_row.id IS NULL OR v_row.user_id <> auth.uid() THEN RAISE EXCEPTION 'claim/merge did not retain target account'; END IF;
END;
$owned_merge_rehearsal$;
RESET ROLE;
ROLLBACK;
