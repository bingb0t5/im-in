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
INSERT INTO public.attendee_sessions(id,attendee_profile_id,token,expires_at)
VALUES ('30000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000002','claim-session-token',now()+interval '1 day')
ON CONFLICT(id) DO NOTHING;
INSERT INTO public.events(id,slug,public_slug,private_slug,access_code,title,description,location_text,google_maps_url,starts_at,timezone,capacity,host_user_id,host_name,host_contact_text,external_contact_mode,external_contact_value,visibility,require_host_approval_for_join,is_public,status,participation_mode,interest_visibility)
VALUES
 ('40000000-0000-0000-0000-000000000001','private-full','private-public','private-secret','access-secret','Private test','private description','private location','https://maps.example.test/private',now()+interval '7 day','UTC',20,'10000000-0000-0000-0000-000000000001','Host Name','host-private-contact','private','external-private','semi_public',false,false,'scheduled','rsvp','count_only'),
 ('40000000-0000-0000-0000-000000000002','public-full','public-full','public-secret','public-access','Public test','public description','public location','https://maps.example.test/public',now()+interval '7 day','UTC',20,'10000000-0000-0000-0000-000000000001','Host Name','host-private-contact','private','external-private','public',false,true,'scheduled','rsvp','count_only'),
 ('40000000-0000-0000-0000-000000000003','approval-event','approval-event','approval-secret','approval-access','Approval test','approval description','approval location',NULL,now()+interval '7 day','UTC',20,'10000000-0000-0000-0000-000000000001','Host Name','host-private-contact','private','external-private','public',true,true,'scheduled','rsvp','count_only'),
 ('40000000-0000-0000-0000-000000000004','proxy-event','proxy-event','proxy-secret','proxy-access','Proxy test','proxy description','proxy location',NULL,now()+interval '7 day','UTC',20,'10000000-0000-0000-0000-000000000001','Host Name','host-private-contact','private','external-private','public',false,true,'scheduled','rsvp','count_only'),
 ('40000000-0000-0000-0000-000000000005','fully-private','fully-private-public','fully-private-secret','fully-private-access','Private test','private description','private location',NULL,now()+interval '7 day','UTC',20,'10000000-0000-0000-0000-000000000001','Host Name','host-private-contact','private','external-private','private',false,false,'scheduled','rsvp','count_only')
ON CONFLICT(id) DO NOTHING;
INSERT INTO public.event_gallery_images(event_id,storage_path,file_size_bytes,public_visibility_status)
VALUES ('40000000-0000-0000-0000-000000000001','rehearsal/private.jpg',1,'private_only'),
       ('40000000-0000-0000-0000-000000000005','rehearsal/fully-private.jpg',1,'private_only'),
       ('40000000-0000-0000-0000-000000000002','rehearsal/public-private.jpg',1,'private_only');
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
  v_attacker_token text;
  v_attendee_id uuid;
  v_row record;
  v_json jsonb;
  v_result jsonb;
  v_count integer;
  v_refused boolean := false;
BEGIN
  v_session := public.create_guest_session('Fresh','Guest','fresh@example.test');
  v_token := v_session->>'token';
  v_profile_id := (v_session->'profile'->>'id')::uuid;
  IF (SELECT count(*) FROM jsonb_object_keys(v_session->'profile')) <> 5 OR (v_session->'profile') ? 'user_id' THEN RAISE EXCEPTION 'guest signup payload exposed fields outside allowlist'; END IF;
  SELECT to_jsonb(p) INTO v_json FROM public.get_guest_profile_by_session(v_token) p;
  IF v_json IS NULL OR v_json ? 'user_id' OR v_json ? 'whatsapp_number' THEN RAISE EXCEPTION 'fresh guest lookup exposed unsafe fields'; END IF;
  SELECT * INTO v_row FROM public.update_guest_profile_by_session(v_token,'Returning','Guest','fresh@example.test');
  IF v_row.first_name <> 'Returning' THEN RAISE EXCEPTION 'returning guest update failed'; END IF;

  SELECT * INTO v_row FROM public.get_event_for_view('private-public',NULL,v_token);
  IF v_row.description IS NOT NULL OR v_row.location_text IS NOT NULL OR v_row.google_maps_url IS NOT NULL OR v_row.access_code IS NOT NULL OR v_row.host_user_id IS NOT NULL OR v_row.private_slug IS NOT NULL THEN RAISE EXCEPTION 'anonymous private-link fields leaked without secret'; END IF;
  SELECT * INTO v_row FROM public.get_event_for_view('private-public','wrong-secret',v_token);
  IF v_row.description IS NOT NULL THEN RAISE EXCEPTION 'invalid private link unlocked event details'; END IF;
  SELECT * INTO v_row FROM public.get_event_for_view('private-secret',NULL,v_token);
  IF v_row.description IS NULL OR v_row.location_text IS NULL OR v_row.host_contact_text IS NOT NULL OR v_row.external_contact_value IS NOT NULL THEN RAISE EXCEPTION 'private link did not open only intended private fields'; END IF;
  IF (SELECT count(*) FROM public.list_event_gallery_for_view('private-public',NULL,NULL)) <> 0 THEN RAISE EXCEPTION 'private gallery visible without access'; END IF;
  IF (SELECT count(*) FROM public.list_event_gallery_for_view('private-secret',NULL,NULL)) <> 1 THEN RAISE EXCEPTION 'private link cannot view gallery'; END IF;
  IF (SELECT count(*) FROM public.list_event_gallery_for_view('fully-private-public',NULL,NULL)) <> 0 THEN RAISE EXCEPTION 'fully private gallery visible without access'; END IF;
  IF (SELECT count(*) FROM public.list_event_gallery_for_view('fully-private-secret',NULL,NULL)) <> 1 THEN RAISE EXCEPTION 'fully private link cannot view gallery'; END IF;
  IF (SELECT count(*) FROM public.list_event_gallery_for_view('public-full',NULL,NULL)) <> 0 THEN RAISE EXCEPTION 'private-only public event image exposed'; END IF;
  SELECT * INTO v_row FROM public.get_event_for_view('private-public',NULL);
  IF v_row.description IS NOT NULL OR v_row.access_code IS NOT NULL THEN RAISE EXCEPTION 'legacy event RPC bypasses hardened projection'; END IF;
  SELECT * INTO v_row FROM public.get_event_for_view('public-full',NULL,v_token);
  IF v_row.description <> 'public description' THEN RAISE EXCEPTION 'public event details were not visible'; END IF;

  v_result := public.request_or_submit_rsvp_with_custom_answer('40000000-0000-0000-0000-000000000002','Fresh Guest','fresh@example.test',v_profile_id,NULL,v_token)::jsonb;
  IF v_result->>'status' <> 'confirmed' OR v_result->>'attendee_id' IS NULL THEN RAISE EXCEPTION 'fresh guest RSVP failed: %',v_result; END IF;
  v_attendee_id := (v_result->>'attendee_id')::uuid;
  v_attacker_token := public.create_guest_session('Other','Guest','other@example.test')->>'token';
  v_result := public.cancel_attendee_with_promotion(v_attendee_id,v_attacker_token)::jsonb;
  IF v_result->>'error' IS NULL THEN RAISE EXCEPTION 'unrelated guest session cancelled another profile RSVP'; END IF;
  v_result := public.cancel_attendee_with_promotion(v_attendee_id,v_token)::jsonb;
  IF v_result->>'success' <> 'true' THEN RAISE EXCEPTION 'guest cancellation failed: %',v_result; END IF;

  v_result := public.request_or_submit_rsvp_with_custom_answer('40000000-0000-0000-0000-000000000003','Returning Guest','fresh@example.test',v_profile_id,NULL,v_token)::jsonb;
  IF v_result->>'status' <> 'pending_approval' OR v_result->>'request_id' IS NULL THEN RAISE EXCEPTION 'join request creation/status failed: %',v_result; END IF;
  v_json := public.get_my_join_request_for_event('40000000-0000-0000-0000-000000000003',NULL,v_profile_id,v_token)::jsonb;
  IF v_json->>'status' <> 'pending' THEN RAISE EXCEPTION 'join-request status lookup failed: %',v_json; END IF;

  v_result := public.toggle_event_interest('40000000-0000-0000-0000-000000000002','Returning Guest','fresh@example.test','count_only',NULL,v_profile_id,v_token)::jsonb;
  IF v_result->>'success' <> 'true' THEN RAISE EXCEPTION 'interest toggle failed: %',v_result; END IF;
  SELECT count(*) INTO v_count FROM public.list_event_interests_for_view('40000000-0000-0000-0000-000000000002',NULL,v_token);
  IF v_count <> 2 THEN RAISE EXCEPTION 'interest owner did not see both interests'; END IF;
  SELECT count(*) INTO v_count FROM public.list_event_interests_for_view('40000000-0000-0000-0000-000000000002',NULL,NULL);
  IF v_count <> 2 THEN RAISE EXCEPTION 'public count omitted an interest'; END IF;
  IF EXISTS (SELECT 1 FROM public.list_event_interests_for_view('40000000-0000-0000-0000-000000000002',NULL,NULL) i WHERE i.guest_name <> '' OR i.guest_email IS NOT NULL OR i.attendee_profile_id IS NOT NULL OR i.user_id IS NOT NULL) THEN RAISE EXCEPTION 'public count exposed guest identity'; END IF;

  v_result := public.add_proxy_attendee_with_custom_answer('40000000-0000-0000-0000-000000000004','Proxy Child',v_profile_id,NULL,NULL,v_token,NULL)::jsonb;
  IF v_result->>'error' IS NOT NULL OR v_result->>'attendee_id' IS NULL THEN RAISE EXCEPTION 'proxy RSVP failed: %',v_result; END IF;
  BEGIN
    EXECUTE 'SELECT token FROM public.attendee_sessions LIMIT 1';
  EXCEPTION WHEN insufficient_privilege THEN v_refused := true;
  END;
  IF NOT v_refused THEN RAISE EXCEPTION 'old direct-table guest session access was not refused'; END IF;
END;
$anon_rehearsal$;
RESET ROLE;
SET ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"10000000-0000-0000-0000-000000000001","email":"host@example.test"}',true);
DO $host_rehearsal$
DECLARE v_row record;
BEGIN
  SELECT * INTO v_row FROM public.get_event_for_view('private-public',NULL,NULL);
  IF v_row.description IS NULL OR v_row.host_contact_text <> 'host-private-contact' OR v_row.external_contact_value <> 'external-private' OR v_row.access_code <> 'access-secret' THEN RAISE EXCEPTION 'host private access failed'; END IF;
  IF (SELECT count(*) FROM public.list_event_gallery_for_view('private-public',NULL,NULL)) <> 1 THEN RAISE EXCEPTION 'host cannot view private gallery'; END IF;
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
UPDATE public.attendee_profiles SET user_id='10000000-0000-0000-0000-000000000003' WHERE id='20000000-0000-0000-0000-000000000002';
SET ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"10000000-0000-0000-0000-000000000003","email":"member@example.test"}',true);
DO $merge_rehearsal$
DECLARE v_row public.attendee_profiles%ROWTYPE; v_count integer;
BEGIN
  IF EXISTS (SELECT 1 FROM public.get_guest_profile_by_session('claim-session-token')) THEN RAISE EXCEPTION 'claimed guest profile remained guest-readable'; END IF;
  PERFORM public.merge_attendee_profiles('20000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000001','claim-session-token');
  SELECT count(*) INTO v_count FROM public.attendee_sessions WHERE token='claim-session-token';
  IF v_count <> 0 THEN RAISE EXCEPTION 'merge left source guest sessions usable'; END IF;
  SELECT * INTO v_row FROM public.attendee_profiles WHERE id='20000000-0000-0000-0000-000000000001';
  IF v_row.id IS NULL OR v_row.user_id <> auth.uid() THEN RAISE EXCEPTION 'claim/merge did not retain target account'; END IF;
END;
$merge_rehearsal$;
RESET ROLE;
ROLLBACK;
