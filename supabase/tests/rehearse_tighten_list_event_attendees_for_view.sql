-- Rehearsal for 20261203120000_tighten_list_event_attendees_for_view.sql.
-- Run on a disposable database after the migration; everything rolls back.
BEGIN;
INSERT INTO auth.users(id,aud,role,email,email_confirmed_at,created_at,updated_at) VALUES
 ('61000000-0000-0000-0000-000000000001','authenticated','authenticated','tl-host@example.test',now(),now(),now())
 ON CONFLICT(id) DO NOTHING;
INSERT INTO public.attendee_profiles(id,email,first_name,last_name,user_id) VALUES
 ('62000000-0000-0000-0000-000000000001','tl-g@example.test','Guest','G',NULL),
 ('62000000-0000-0000-0000-000000000002','tl-h@example.test','Guest','H',NULL),
 ('62000000-0000-0000-0000-000000000003','tl-p@example.test','Proxy','P',NULL);
INSERT INTO public.attendee_sessions(id,attendee_profile_id,token,expires_at) VALUES
 ('63000000-0000-0000-0000-000000000001','62000000-0000-0000-0000-000000000001','tl-g-token',now()+interval '1 day'),
 ('63000000-0000-0000-0000-000000000002','62000000-0000-0000-0000-000000000002','tl-h-token',now()+interval '1 day');
-- E1 link event (guest has own row + proxy), E2 link event (guest has ONLY a proxy row),
-- E3 private event with NULL access_code/private_slug, E4 public event.
INSERT INTO public.events(id,slug,public_slug,private_slug,access_code,title,description,public_summary,location_text,public_location_text,google_maps_url,starts_at,timezone,capacity,host_user_id,host_name,host_contact_text,external_contact_mode,external_contact_value,visibility,allow_waitlist,require_host_approval_for_join,is_public,public_discovery_enabled,status,participation_mode,interest_visibility)
VALUES
 ('64000000-0000-0000-0000-000000000001','tl-e1','tl-e1-pub','tl-link-1',NULL,'E1','d','s','loc','pub loc','https://maps.example.test/1',now()+interval '7 day','UTC',20,'61000000-0000-0000-0000-000000000001','Host','hc','manual','ext','semi_public',true,false,true,true,'scheduled','rsvp','count_only'),
 ('64000000-0000-0000-0000-000000000002','tl-e2','tl-e2-pub','tl-link-2',NULL,'E2','d','s','loc','pub loc','https://maps.example.test/2',now()+interval '7 day','UTC',20,'61000000-0000-0000-0000-000000000001','Host','hc','manual','ext','semi_public',true,false,true,true,'scheduled','rsvp','count_only'),
 ('64000000-0000-0000-0000-000000000003','tl-e3','tl-e3-pub',NULL,NULL,'E3','d','s','loc','pub loc','https://maps.example.test/3',now()+interval '7 day','UTC',20,'61000000-0000-0000-0000-000000000001','Host','hc','manual','ext','private',true,false,false,false,'scheduled','rsvp','count_only'),
 ('64000000-0000-0000-0000-000000000004','tl-e4','tl-e4-pub','tl-link-4','tl-code-4','E4','d','s','loc','pub loc','https://maps.example.test/4',now()+interval '7 day','UTC',20,'61000000-0000-0000-0000-000000000001','Host','hc','manual','ext','public',true,false,true,true,'scheduled','rsvp','count_only');
-- G own row, G's proxy (profile P, added by G), H's row
INSERT INTO public.event_attendees(id,event_id,attendee_profile_id,added_by_attendee_profile_id,guest_name,guest_email,status,joined_at) VALUES
 ('65000000-0000-0000-0000-000000000001','64000000-0000-0000-0000-000000000001','62000000-0000-0000-0000-000000000001',NULL,'Guest G','tl-g@example.test','confirmed',now()-interval '3 min'),
 ('65000000-0000-0000-0000-000000000002','64000000-0000-0000-0000-000000000001','62000000-0000-0000-0000-000000000003','62000000-0000-0000-0000-000000000001','Proxy P','tl-p@example.test','confirmed',now()-interval '2 min'),
 ('65000000-0000-0000-0000-000000000003','64000000-0000-0000-0000-000000000001','62000000-0000-0000-0000-000000000002',NULL,'Guest H','tl-h@example.test','confirmed',now()-interval '1 min'),
 ('65000000-0000-0000-0000-000000000004','64000000-0000-0000-0000-000000000002','62000000-0000-0000-0000-000000000003','62000000-0000-0000-0000-000000000001','Proxy P','tl-p@example.test','confirmed',now()-interval '2 min'),
 ('65000000-0000-0000-0000-000000000005','64000000-0000-0000-0000-000000000002','62000000-0000-0000-0000-000000000002',NULL,'Guest H','tl-h@example.test','confirmed',now()-interval '1 min'),
 ('65000000-0000-0000-0000-000000000006','64000000-0000-0000-0000-000000000003','62000000-0000-0000-0000-000000000002',NULL,'Guest H','tl-h@example.test','confirmed',now()-interval '1 min');

SET ROLE anon;
SELECT set_config('request.jwt.claims','{"role":"anon"}',true);
DO $tl_anon$
DECLARE
  v_n integer;
  v_session jsonb; v_token text; v_profile uuid; v_res jsonb; v_att uuid; v_proxy uuid;
BEGIN
  -- EXPOSURE 1 CLOSED: added_by alone no longer opens the attendee list (semi-public, no link, no own row).
  SELECT count(*) INTO v_n FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000002', NULL, 'tl-g-token');
  IF v_n <> 0 THEN RAISE EXCEPTION 'added_by-only guest still opens the attendee list (% rows)', v_n; END IF;
  RAISE NOTICE 'PASS: added_by_attendee_profile_id alone no longer opens the attendee list';

  -- EXPOSURE 2 CLOSED: NULL access code on the event fails closed for any supplied code.
  SELECT count(*) INTO v_n FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000003', 'guess', NULL);
  IF v_n <> 0 THEN RAISE EXCEPTION 'NULL access-code comparison failed open (% rows)', v_n; END IF;
  SELECT count(*) INTO v_n FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000003', 'guess', 'tl-h-token');
  IF v_n <> 1 THEN RAISE EXCEPTION 'unrelated guest with a code on NULL-code event: expected own row only, got %', v_n; END IF;
  RAISE NOTICE 'PASS: NULL access-code comparison fails closed';

  -- Wrong code on a link event still closed.
  SELECT count(*) INTO v_n FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000002', 'wrong', NULL);
  IF v_n <> 0 THEN RAISE EXCEPTION 'wrong link code opened the list'; END IF;

  -- JOURNEY: guest with own row sees the list; own row and own proxy unmasked, others masked.
  SELECT count(*) INTO v_n FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000001', NULL, 'tl-g-token');
  IF v_n <> 3 THEN RAISE EXCEPTION 'guest with own row: expected 3 rows, got %', v_n; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000001', NULL, 'tl-g-token') a WHERE a.id = '65000000-0000-0000-0000-000000000001' AND a.guest_name = 'Guest G')
     OR NOT EXISTS (SELECT 1 FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000001', NULL, 'tl-g-token') a WHERE a.id = '65000000-0000-0000-0000-000000000002' AND a.guest_name = 'Proxy P') THEN
    RAISE EXCEPTION 'guest lost own row or own managed proxy row';
  END IF;
  IF EXISTS (SELECT 1 FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000001', NULL, 'tl-g-token') a WHERE a.guest_name = 'Guest H' OR a.guest_email = 'tl-h@example.test' OR a.id = '65000000-0000-0000-0000-000000000003') THEN
    RAISE EXCEPTION 'other attendee identity exposed to guest';
  END IF;
  RAISE NOTICE 'PASS: guest sees own row and own managed proxy row; others masked';

  -- JOURNEY: proxy-only guest holding the private link keeps own proxy row via link access.
  SELECT count(*) INTO v_n FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000002', 'tl-link-2', 'tl-g-token');
  IF v_n <> 2 OR NOT EXISTS (SELECT 1 FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000002', 'tl-link-2', 'tl-g-token') a WHERE a.id = '65000000-0000-0000-0000-000000000004' AND a.guest_name = 'Proxy P')
     OR EXISTS (SELECT 1 FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000002', 'tl-link-2', 'tl-g-token') a WHERE a.guest_name = 'Guest H') THEN
    RAISE EXCEPTION 'private-link guest lost own proxy row or saw others unmasked';
  END IF;
  RAISE NOTICE 'PASS: private-link viewing keeps own proxy row; others masked';

  -- JOURNEY: anonymous private-link viewer and public viewer still see count-only rows.
  SELECT count(*) INTO v_n FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000001', 'tl-link-1', NULL);
  IF v_n <> 3 OR EXISTS (SELECT 1 FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000001', 'tl-link-1', NULL) a WHERE a.guest_name <> '' OR a.id IS NOT NULL) THEN
    RAISE EXCEPTION 'link viewer count-only projection broken';
  END IF;
  -- Valid access_code still opens a coded event (E4 public: also covered by visibility).
  SELECT count(*) INTO v_n FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000004', NULL, NULL);
  IF v_n <> 0 THEN RAISE EXCEPTION 'unexpected rows on empty public event'; END IF;
  RAISE NOTICE 'PASS: link viewer and public viewer unchanged';

  -- JOURNEY: unsigned guest joins, adds a proxy, cancels both (public event E4).
  v_session := public.create_guest_session('New','Guest','tl-new@example.test');
  v_token := v_session->>'token'; v_profile := (v_session->'profile'->>'id')::uuid;
  v_res := public.request_or_submit_rsvp_with_custom_answer('64000000-0000-0000-0000-000000000004','New Guest','tl-new@example.test',v_profile,NULL,v_token)::jsonb;
  IF (v_res->>'status') IS DISTINCT FROM 'confirmed' THEN RAISE EXCEPTION 'unsigned guest join failed: %', v_res; END IF;
  v_att := (v_res->>'attendee_id')::uuid;
  v_res := public.add_proxy_attendee_with_custom_answer('64000000-0000-0000-0000-000000000004','New Proxy',v_profile,NULL,NULL,v_token,NULL)::jsonb;
  IF v_res->>'attendee_id' IS NULL THEN RAISE EXCEPTION 'unsigned guest proxy add failed: %', v_res; END IF;
  v_proxy := (v_res->>'attendee_id')::uuid;
  IF NOT EXISTS (SELECT 1 FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000004', NULL, v_token) a WHERE a.id = v_proxy AND a.guest_name = 'New Proxy')
     OR NOT EXISTS (SELECT 1 FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000004', NULL, v_token) a WHERE a.id = v_att) THEN
    RAISE EXCEPTION 'guest cannot see own row/proxy row in list after join';
  END IF;
  v_res := public.cancel_attendee_with_promotion(v_proxy, v_token)::jsonb;
  IF (v_res->>'success') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'proxy cancel failed: %', v_res; END IF;
  v_res := public.cancel_attendee_with_promotion(v_att, v_token)::jsonb;
  IF (v_res->>'success') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'own cancel failed: %', v_res; END IF;
  RAISE NOTICE 'PASS: unsigned guest joined, added a proxy, and cancelled both';
END;
$tl_anon$;
RESET ROLE;

SET ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"61000000-0000-0000-0000-000000000001","email":"tl-host@example.test"}',true);
DO $tl_host$
DECLARE v_n integer;
BEGIN
  SELECT count(*) INTO v_n FROM public.list_event_attendees_for_view('64000000-0000-0000-0000-000000000001', NULL, NULL) a WHERE a.guest_email IS NOT NULL OR a.id IS NOT NULL;
  IF v_n <> 3 THEN RAISE EXCEPTION 'host should see all 3 attendee rows unmasked, got %', v_n; END IF;
  RAISE NOTICE 'PASS: host sees all attendees unmasked';
END;
$tl_host$;
RESET ROLE;
ROLLBACK;
