-- Rehearsal for 20261203120000_tighten_list_event_interests_for_view.sql.
-- Run ONLY on a disposable local database, after the access-hardening migrations. Rolls back.
-- Part A proves the extra exposure is closed; part B proves each guest journey still works.
BEGIN;
INSERT INTO auth.users(id,aud,role,email,email_confirmed_at,created_at,updated_at) VALUES
 ('11000000-0000-0000-0000-000000000001','authenticated','authenticated','tl-host@example.test',now(),now(),now()),
 ('11000000-0000-0000-0000-000000000002','authenticated','authenticated','tl-outsider@example.test',now(),now(),now()),
 ('11000000-0000-0000-0000-000000000003','authenticated','authenticated','tl-member@example.test',now(),now(),now()),
 ('11000000-0000-0000-0000-000000000004','authenticated','authenticated','tl-viewer@example.test',now(),now(),now());
INSERT INTO public.attendee_profiles(id,email,first_name,last_name,user_id) VALUES
 ('21000000-0000-0000-0000-000000000001','tl-adder@example.test','Adder','Guest',NULL),
 ('21000000-0000-0000-0000-000000000002','tl-proxy@example.test','Proxy','Guest',NULL),
 ('21000000-0000-0000-0000-000000000003','tl-direct@example.test','Direct','Guest',NULL),
 ('21000000-0000-0000-0000-000000000004','tl-saver@example.test','Saver','Guest',NULL),
 ('21000000-0000-0000-0000-000000000005','tl-named@example.test','Named','Guest',NULL),
 ('21000000-0000-0000-0000-000000000006','tl-member@example.test','Member','Test','11000000-0000-0000-0000-000000000003');
INSERT INTO public.attendee_sessions(id,attendee_profile_id,token,expires_at) VALUES
 ('31000000-0000-0000-0000-000000000001','21000000-0000-0000-0000-000000000001','tl-adder-token',now()+interval '1 day'),
 ('31000000-0000-0000-0000-000000000003','21000000-0000-0000-0000-000000000003','tl-direct-token',now()+interval '1 day'),
 ('31000000-0000-0000-0000-000000000004','21000000-0000-0000-0000-000000000004','tl-saver-token',now()+interval '1 day');
-- P: public event, NULL access_code (the common case). V: private event reached by private link.
INSERT INTO public.events(id,slug,public_slug,private_slug,access_code,title,description,public_summary,location_text,public_location_text,starts_at,timezone,capacity,host_user_id,host_name,visibility,allow_waitlist,require_host_approval_for_join,is_public,public_discovery_enabled,status,participation_mode,interest_visibility) VALUES
 ('41000000-0000-0000-0000-000000000001','tl-public','tl-public','tl-public-secret',NULL,'TL public','d','s','123 Exact St','Area',now()+interval '7 day','UTC',20,'11000000-0000-0000-0000-000000000001','Host','public',true,false,true,true,'scheduled','rsvp','named'),
 ('41000000-0000-0000-0000-000000000002','tl-private','tl-private','tl-private-secret',NULL,'TL private','d','s','456 Exact St','Area',now()+interval '7 day','UTC',20,'11000000-0000-0000-0000-000000000001','Host','private',true,false,false,false,'scheduled','rsvp','named');
INSERT INTO public.event_attendees(id,event_id,attendee_profile_id,guest_name,guest_email,status,joined_at,added_by_attendee_profile_id) VALUES
 -- Adder G added a proxy on both events but has NO attendee row of their own (proxy-only link).
 ('51000000-0000-0000-0000-000000000001','41000000-0000-0000-0000-000000000001','21000000-0000-0000-0000-000000000002','Proxy Guest','tl-proxy@example.test','confirmed',now(),'21000000-0000-0000-0000-000000000001'),
 ('51000000-0000-0000-0000-000000000002','41000000-0000-0000-0000-000000000002','21000000-0000-0000-0000-000000000002','Proxy Guest','tl-proxy@example.test','confirmed',now(),'21000000-0000-0000-0000-000000000001'),
 -- Direct guest has their own attendee row on both events.
 ('51000000-0000-0000-0000-000000000003','41000000-0000-0000-0000-000000000001','21000000-0000-0000-0000-000000000003','Direct Guest','tl-direct@example.test','confirmed',now(),NULL),
 ('51000000-0000-0000-0000-000000000004','41000000-0000-0000-0000-000000000002','21000000-0000-0000-0000-000000000003','Direct Guest','tl-direct@example.test','confirmed',now(),NULL),
 -- Signed-in member attends P directly.
 ('51000000-0000-0000-0000-000000000005','41000000-0000-0000-0000-000000000001',NULL,'Member Test','tl-member@example.test','confirmed',now(),NULL);
UPDATE public.event_attendees SET user_id='11000000-0000-0000-0000-000000000003' WHERE id='51000000-0000-0000-0000-000000000005';
INSERT INTO public.event_interests(id,event_id,attendee_profile_id,guest_name,guest_email,visibility_mode) VALUES
 ('61000000-0000-0000-0000-000000000001','41000000-0000-0000-0000-000000000001','21000000-0000-0000-0000-000000000005','Secret Named Guest','tl-named@example.test','named'),
 ('61000000-0000-0000-0000-000000000002','41000000-0000-0000-0000-000000000001','21000000-0000-0000-0000-000000000004','Saver Guest','tl-saver@example.test','count_only'),
 ('61000000-0000-0000-0000-000000000003','41000000-0000-0000-0000-000000000002','21000000-0000-0000-0000-000000000005','Secret Named Guest','tl-named@example.test','named'),
 ('61000000-0000-0000-0000-000000000004','41000000-0000-0000-0000-000000000002','21000000-0000-0000-0000-000000000004','Saver Guest','tl-saver@example.test','count_only');
INSERT INTO public.event_interests(id,event_id,user_id,guest_name,guest_email,visibility_mode) VALUES
 ('61000000-0000-0000-0000-000000000005','41000000-0000-0000-0000-000000000001','11000000-0000-0000-0000-000000000002','Outsider Account','tl-outsider@example.test','named');

SET ROLE anon;
SELECT set_config('request.jwt.claims','{"role":"anon"}',true);
DO $tl_anon$
DECLARE
  P constant uuid := '41000000-0000-0000-0000-000000000001';
  V constant uuid := '41000000-0000-0000-0000-000000000002';
  v_n integer;
BEGIN
  -- A1 EXPOSURE CLOSED: public caller sending the event slug (what the client always sends) gets blank count-only rows.
  SELECT count(*) INTO v_n FROM public.list_event_interests_for_view(P,'tl-public',NULL);
  IF v_n <> 3 THEN RAISE EXCEPTION 'B1 public count lost: % rows, expected 3', v_n; END IF;
  IF EXISTS (SELECT 1 FROM public.list_event_interests_for_view(P,'tl-public',NULL) i
             WHERE i.visibility_mode <> 'count_only' OR i.created_at IS NOT NULL OR i.updated_at IS NOT NULL
                OR i.id IS NOT NULL OR i.guest_name <> '' OR i.guest_email IS NOT NULL
                OR i.attendee_profile_id IS NOT NULL OR i.user_id IS NOT NULL) THEN
    RAISE EXCEPTION 'A1 EXPOSURE: public branch returned per-row mode, timing or identity (slug as access code)';
  END IF;
  -- A2 same with no access code at all.
  IF EXISTS (SELECT 1 FROM public.list_event_interests_for_view(P,NULL,NULL) i
             WHERE i.visibility_mode <> 'count_only' OR i.created_at IS NOT NULL OR i.updated_at IS NOT NULL) THEN
    RAISE EXCEPTION 'A2 EXPOSURE: public branch returned per-row mode or timing (no access code)';
  END IF;
  -- A3 proxy-only guest (token of the adder, no own attendee row) gets no named-viewer access.
  IF EXISTS (SELECT 1 FROM public.list_event_interests_for_view(P,'tl-public','tl-adder-token') i
             WHERE i.visibility_mode <> 'count_only' OR i.created_at IS NOT NULL OR i.updated_at IS NOT NULL) THEN
    RAISE EXCEPTION 'A3 EXPOSURE: proxy-linked guest got interest rows on public event';
  END IF;
  SELECT count(*) INTO v_n FROM public.list_event_interests_for_view(V,NULL,'tl-adder-token');
  IF v_n <> 0 THEN RAISE EXCEPTION 'A4 EXPOSURE: proxy-linked guest got % interest rows on private event', v_n; END IF;
  SELECT count(*) INTO v_n FROM public.list_event_interests_for_view(V,NULL,NULL);
  IF v_n <> 0 THEN RAISE EXCEPTION 'A5 private event leaked rows to a caller with no authority: %', v_n; END IF;
  SELECT count(*) INTO v_n FROM public.list_event_interests_for_view(V,'wrong-code',NULL);
  IF v_n <> 0 THEN RAISE EXCEPTION 'A6 private event leaked rows to a wrong access code: %', v_n; END IF;

  -- B (journeys). Public count still works for an unsigned guest.
  SELECT count(*) INTO v_n FROM public.list_event_interests_for_view(P,NULL,'tl-adder-token');
  IF v_n <> 3 THEN RAISE EXCEPTION 'B2 proxy-linked guest lost the public count: %', v_n; END IF;
  -- B3 unsigned direct attendee keeps event-level viewing (blanked identity, rows present).
  SELECT count(*) INTO v_n FROM public.list_event_interests_for_view(P,NULL,'tl-direct-token');
  IF v_n <> 3 THEN RAISE EXCEPTION 'B3 direct attendee lost interest rows: %', v_n; END IF;
  IF EXISTS (SELECT 1 FROM public.list_event_interests_for_view(P,NULL,'tl-direct-token') i WHERE i.guest_name <> '' OR i.guest_email IS NOT NULL OR i.attendee_profile_id IS NOT NULL) THEN
    RAISE EXCEPTION 'B3 direct attendee saw other guests'' identity';
  END IF;
  -- B4 unsigned guest who saved an interest sees their own full row and nobody else's identity.
  SELECT count(*) INTO v_n FROM public.list_event_interests_for_view(P,NULL,'tl-saver-token') i
   WHERE i.id = '61000000-0000-0000-0000-000000000002' AND i.guest_email = 'tl-saver@example.test' AND i.attendee_profile_id = '21000000-0000-0000-0000-000000000004';
  IF v_n <> 1 THEN RAISE EXCEPTION 'B4 guest lost their own interest row'; END IF;
  IF EXISTS (SELECT 1 FROM public.list_event_interests_for_view(P,NULL,'tl-saver-token') i WHERE i.id IS DISTINCT FROM '61000000-0000-0000-0000-000000000002' AND (i.guest_name <> '' OR i.guest_email IS NOT NULL)) THEN
    RAISE EXCEPTION 'B4 guest saw another guest''s identity';
  END IF;
  -- B5 private-link holder still sees the interest rows on the private event.
  SELECT count(*) INTO v_n FROM public.list_event_interests_for_view(V,'tl-private-secret',NULL);
  IF v_n <> 2 THEN RAISE EXCEPTION 'B5 private-link holder lost interest rows: %', v_n; END IF;
  IF EXISTS (SELECT 1 FROM public.list_event_interests_for_view(V,'tl-private-secret',NULL) i WHERE i.guest_name <> '' OR i.guest_email IS NOT NULL OR i.attendee_profile_id IS NOT NULL) THEN
    RAISE EXCEPTION 'B5 private-link holder saw guest identity';
  END IF;
END;
$tl_anon$;
RESET ROLE;

SET ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"11000000-0000-0000-0000-000000000001","email":"tl-host@example.test"}',true);
DO $tl_host$
DECLARE v_n integer;
BEGIN
  -- B6 host still sees every row in full.
  SELECT count(*) INTO v_n FROM public.list_event_interests_for_view('41000000-0000-0000-0000-000000000001','tl-public',NULL) i
   WHERE i.id IS NOT NULL AND i.guest_email IS NOT NULL AND i.guest_name <> '' AND i.created_at IS NOT NULL;
  IF v_n <> 3 THEN RAISE EXCEPTION 'B6 host lost full interest rows: %', v_n; END IF;
END;
$tl_host$;
RESET ROLE;

SET ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"11000000-0000-0000-0000-000000000004","email":"tl-viewer@example.test"}',true);
DO $tl_viewer$
BEGIN
  -- A7 EXPOSURE CLOSED: signed-in non-attendee with no interest, event slug as access code (NULL access_code),
  -- must not see names, per-row mode or timing.
  IF EXISTS (SELECT 1 FROM public.list_event_interests_for_view('41000000-0000-0000-0000-000000000001','tl-public',NULL) i
             WHERE i.guest_name <> '' OR i.guest_email IS NOT NULL OR i.visibility_mode <> 'count_only' OR i.created_at IS NOT NULL) THEN
    RAISE EXCEPTION 'A7 EXPOSURE: signed-in outsider saw guests'' names, mode or timing on a public event';
  END IF;
  IF (SELECT count(*) FROM public.list_event_interests_for_view('41000000-0000-0000-0000-000000000001','tl-public',NULL)) <> 3 THEN
    RAISE EXCEPTION 'B9 signed-in outsider lost the public count';
  END IF;
END;
$tl_viewer$;
RESET ROLE;

SET ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"11000000-0000-0000-0000-000000000002","email":"tl-outsider@example.test"}',true);
DO $tl_owner$
DECLARE v_n integer;
BEGIN
  -- B7 an account that saved an interest still gets their own row in full (own-interest viewing).
  SELECT count(*) INTO v_n FROM public.list_event_interests_for_view('41000000-0000-0000-0000-000000000001','tl-public',NULL) i
   WHERE i.id = '61000000-0000-0000-0000-000000000005' AND i.user_id = auth.uid();
  IF v_n <> 1 THEN RAISE EXCEPTION 'B7 account holder lost their own interest row'; END IF;
END;
$tl_owner$;
RESET ROLE;

SET ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"11000000-0000-0000-0000-000000000003","email":"tl-member@example.test"}',true);
DO $tl_member$
DECLARE v_n integer;
BEGIN
  -- B8 signed-in direct attendee still sees named guests by name, not count-only guests.
  SELECT count(*) INTO v_n FROM public.list_event_interests_for_view('41000000-0000-0000-0000-000000000001','tl-public',NULL) i
   WHERE i.guest_name = 'Secret Named Guest' AND i.visibility_mode = 'named';
  IF v_n <> 1 THEN RAISE EXCEPTION 'B8 signed-in attendee lost named interests: %', v_n; END IF;
  IF EXISTS (SELECT 1 FROM public.list_event_interests_for_view('41000000-0000-0000-0000-000000000001','tl-public',NULL) i WHERE i.visibility_mode = 'count_only' AND i.guest_name <> '') THEN
    RAISE EXCEPTION 'B8 signed-in attendee saw a count-only guest''s name';
  END IF;
END;
$tl_member$;
RESET ROLE;
SELECT 'check_tighten_list_event_interests_for_view: all cases passed' AS result;
ROLLBACK;
