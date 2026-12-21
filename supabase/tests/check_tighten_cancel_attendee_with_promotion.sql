-- Rehearsal for 20261203110002_tighten_cancel_attendee_with_promotion.sql.
-- Run on a disposable database after the migration; everything rolls back.
BEGIN;
INSERT INTO auth.users(id,aud,role,email,email_confirmed_at,created_at,updated_at) VALUES
 ('71000000-0000-0000-0000-000000000001','authenticated','authenticated','tc-host@example.test',now(),now(),now());
INSERT INTO public.attendee_profiles(id,email,first_name,last_name,user_id) VALUES
 ('72000000-0000-0000-0000-000000000001','tc-g@example.test','Guest','G',NULL),
 ('72000000-0000-0000-0000-000000000002','tc-h@example.test','Guest','H',NULL),
 ('72000000-0000-0000-0000-000000000003','tc-p@example.test','Person','P',NULL);
INSERT INTO public.attendee_sessions(attendee_profile_id,token,expires_at) VALUES
 ('72000000-0000-0000-0000-000000000001','tc-g-token',now()+interval '1 day'),
 ('72000000-0000-0000-0000-000000000002','tc-h-token',now()+interval '1 day');
-- E1 open, E2 needs host approval, E3 has one place and a waitlist.
INSERT INTO public.events(id,slug,public_slug,title,starts_at,timezone,capacity,host_user_id,host_name,visibility,allow_waitlist,require_host_approval_for_join,is_public,status,participation_mode) VALUES
 ('74000000-0000-0000-0000-000000000001','tc-e1','tc-e1','E1',now()+interval '7 day','UTC',20,'71000000-0000-0000-0000-000000000001','Host','public',true,false,true,'scheduled','rsvp'),
 ('74000000-0000-0000-0000-000000000002','tc-e2','tc-e2','E2',now()+interval '7 day','UTC',20,'71000000-0000-0000-0000-000000000001','Host','public',true,true,true,'scheduled','rsvp'),
 ('74000000-0000-0000-0000-000000000003','tc-e3','tc-e3','E3',now()+interval '7 day','UTC',1,'71000000-0000-0000-0000-000000000001','Host','public',true,false,true,'scheduled','rsvp');
-- G is recorded as the adder on every row; only the last one is a proxy booking.
INSERT INTO public.event_attendees(id,event_id,attendee_profile_id,added_by_attendee_profile_id,added_by_type,guest_name,guest_email,status) VALUES
 ('75000000-0000-0000-0000-000000000001','74000000-0000-0000-0000-000000000001','72000000-0000-0000-0000-000000000002','72000000-0000-0000-0000-000000000001','self','Guest H','tc-h@example.test','confirmed'),
 ('75000000-0000-0000-0000-000000000002','74000000-0000-0000-0000-000000000001','72000000-0000-0000-0000-000000000003','72000000-0000-0000-0000-000000000001','host','Person P','tc-p@example.test','confirmed'),
 ('75000000-0000-0000-0000-000000000003','74000000-0000-0000-0000-000000000001',NULL,'72000000-0000-0000-0000-000000000001',NULL,'Old Row','tc-old@example.test','confirmed'),
 ('75000000-0000-0000-0000-000000000004','74000000-0000-0000-0000-000000000001','72000000-0000-0000-0000-000000000003','72000000-0000-0000-0000-000000000001','proxy','Linked P','tc-linked@example.test','confirmed');

CREATE FUNCTION pg_temp.call_as(p_role text, p_claims text, p_sql text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_result jsonb;
BEGIN
  PERFORM set_config('request.jwt.claims', p_claims, true);
  PERFORM set_config('role', p_role, true);
  EXECUTE p_sql INTO v_result;
  PERFORM set_config('role', 'none', true);
  RETURN v_result;
END;
$$;
CREATE FUNCTION pg_temp.guest_cancel(p_id uuid, p_token text) RETURNS boolean LANGUAGE sql AS $$
  SELECT coalesce((pg_temp.call_as('anon','{"role":"anon"}',
    format('SELECT public.cancel_attendee_with_promotion(%L,%L)::jsonb', p_id, p_token))->>'success')::boolean, false);
$$;
CREATE FUNCTION pg_temp.guest_join(p_event uuid, p_name text, p_email text, p_profile uuid, p_token text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.call_as('anon','{"role":"anon"}',
    format('SELECT public.request_or_submit_rsvp_with_custom_answer(%L,%L,%L,%L,NULL,%L)::jsonb', p_event, p_name, p_email, p_profile, p_token));
$$;
CREATE FUNCTION pg_temp.guest_add_proxy(p_event uuid, p_name text, p_profile uuid, p_token text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.call_as('anon','{"role":"anon"}',
    format('SELECT public.add_proxy_attendee_with_custom_answer(%L,%L,%L,NULL,NULL,%L,NULL)::jsonb', p_event, p_name, p_profile, p_token));
$$;
CREATE FUNCTION pg_temp.booking(p_id uuid) RETURNS text LANGUAGE sql AS 'SELECT status FROM public.event_attendees WHERE id = $1';
CREATE FUNCTION pg_temp.request(p_id uuid) RETURNS text LANGUAGE sql AS 'SELECT status FROM public.event_join_requests WHERE id = $1';

DO $check$
DECLARE
  e1 constant uuid := '74000000-0000-0000-0000-000000000001';
  e2 constant uuid := '74000000-0000-0000-0000-000000000002';
  e3 constant uuid := '74000000-0000-0000-0000-000000000003';
  g constant uuid := '72000000-0000-0000-0000-000000000001';
  h constant uuid := '72000000-0000-0000-0000-000000000002';
  v_id uuid;
  v_own jsonb; v_proxy jsonb; v_proxy2 jsonb; v_next jsonb; v_session jsonb;
  v_shared uuid; v_other uuid;
BEGIN
  -- EXPOSURE 1: being the recorded adder of a non-proxy booking gives no right to cancel it.
  FOREACH v_id IN ARRAY ARRAY['75000000-0000-0000-0000-000000000001','75000000-0000-0000-0000-000000000002','75000000-0000-0000-0000-000000000003']::uuid[] LOOP
    IF pg_temp.guest_cancel(v_id, 'tc-g-token') OR pg_temp.booking(v_id) <> 'confirmed' THEN
      RAISE EXCEPTION 'EXPOSURE 1: guest cancelled non-proxy booking % through added_by', v_id;
    END IF;
  END LOOP;
  RAISE NOTICE 'PASS exposure 1: adder cannot cancel self, host or untyped bookings of someone else';

  -- EXPOSURE 2: cancelling a proxy booking leaves the guest''s own request alone, and the reverse.
  v_own := pg_temp.guest_join(e2,'Guest G','tc-g@example.test',g,'tc-g-token');
  v_proxy := pg_temp.guest_add_proxy(e2,'Child One',g,'tc-g-token');
  v_proxy2 := pg_temp.guest_add_proxy(e2,'Child Two',g,'tc-g-token');
  IF pg_temp.request((v_own->>'request_id')::uuid) IS DISTINCT FROM 'pending'
     OR pg_temp.request((v_proxy->>'request_id')::uuid) IS DISTINCT FROM 'pending'
     OR pg_temp.request((v_proxy2->>'request_id')::uuid) IS DISTINCT FROM 'pending' THEN
    RAISE EXCEPTION 'approval join failed: % % %', v_own, v_proxy, v_proxy2;
  END IF;
  IF NOT pg_temp.guest_cancel((v_proxy->>'attendee_id')::uuid, 'tc-g-token')
     OR pg_temp.booking((v_proxy->>'attendee_id')::uuid) <> 'cancelled'
     OR pg_temp.request((v_proxy->>'request_id')::uuid) <> 'cancelled' THEN
    RAISE EXCEPTION 'guest could not cancel own pending proxy with its request';
  END IF;
  IF pg_temp.request((v_own->>'request_id')::uuid) <> 'pending' OR pg_temp.booking((v_own->>'attendee_id')::uuid) <> 'pending_approval' THEN
    RAISE EXCEPTION 'EXPOSURE 2: cancelling a proxy booking cancelled the guest''s own join request';
  END IF;
  -- Two more requests that share G's email but belong to other bookings.
  INSERT INTO public.event_join_requests(event_id,attendee_profile_id,guest_name,guest_email)
  VALUES (e2,NULL,'Child Three','tc-g@example.test') RETURNING id INTO v_shared;
  INSERT INTO public.event_join_requests(event_id,attendee_profile_id,guest_name,guest_email)
  VALUES (e2,h,'Guest H','tc-g@example.test') RETURNING id INTO v_other;
  IF NOT pg_temp.guest_cancel((v_own->>'attendee_id')::uuid, 'tc-g-token')
     OR pg_temp.booking((v_own->>'attendee_id')::uuid) <> 'cancelled'
     OR pg_temp.request((v_own->>'request_id')::uuid) <> 'cancelled' THEN
    RAISE EXCEPTION 'guest could not cancel own pending booking with its request';
  END IF;
  IF pg_temp.request(v_shared) <> 'pending' OR pg_temp.request(v_other) <> 'pending'
     OR pg_temp.request((v_proxy2->>'request_id')::uuid) <> 'pending' THEN
    RAISE EXCEPTION 'EXPOSURE 2: cancelling own booking cancelled another booking''s join request';
  END IF;
  RAISE NOTICE 'PASS exposure 2: only the cancelled booking''s own join request is cancelled';
  RAISE NOTICE 'PASS journey: guest cancels own and proxy bookings awaiting approval';

  -- JOURNEY: delegated cancellation of a proxy booking held under another profile; strangers refused.
  IF pg_temp.guest_cancel('75000000-0000-0000-0000-000000000004', 'tc-h-token') THEN
    RAISE EXCEPTION 'unrelated guest cancelled a proxy booking';
  END IF;
  IF NOT pg_temp.guest_cancel('75000000-0000-0000-0000-000000000004', 'tc-g-token') THEN
    RAISE EXCEPTION 'guest lost delegated cancellation of own proxy booking';
  END IF;
  IF NOT pg_temp.guest_cancel('75000000-0000-0000-0000-000000000001', 'tc-h-token') THEN
    RAISE EXCEPTION 'guest could not cancel own booking recorded with another adder';
  END IF;
  RAISE NOTICE 'PASS journey: adder cancels a proxy booking, owner cancels own booking, stranger refused';

  -- JOURNEY: brand new unsigned guest joins, adds a proxy and cancels both on an open event.
  v_session := pg_temp.call_as('anon','{"role":"anon"}','SELECT public.create_guest_session(''New'',''Guest'',''tc-new@example.test'')::jsonb');
  v_own := pg_temp.guest_join(e1,'New Guest','tc-new@example.test',(v_session->'profile'->>'id')::uuid,v_session->>'token');
  v_proxy := pg_temp.guest_add_proxy(e1,'New Child',(v_session->'profile'->>'id')::uuid,v_session->>'token');
  IF v_own->>'status' IS DISTINCT FROM 'confirmed' OR v_proxy->>'status' IS DISTINCT FROM 'confirmed' THEN
    RAISE EXCEPTION 'unsigned join or proxy failed: % %', v_own, v_proxy;
  END IF;
  IF NOT pg_temp.guest_cancel((v_proxy->>'attendee_id')::uuid, v_session->>'token')
     OR pg_temp.booking((v_own->>'attendee_id')::uuid) <> 'confirmed'
     OR NOT pg_temp.guest_cancel((v_own->>'attendee_id')::uuid, v_session->>'token') THEN
    RAISE EXCEPTION 'unsigned guest could not cancel proxy then own booking';
  END IF;
  RAISE NOTICE 'PASS journey: new unsigned guest joins, adds a proxy and cancels both';

  -- JOURNEY: cancelling a confirmed booking still promotes the waitlist.
  v_own := pg_temp.guest_join(e3,'Guest G','tc-g@example.test',g,'tc-g-token');
  v_next := pg_temp.guest_join(e3,'Guest H','tc-h@example.test',h,'tc-h-token');
  IF v_next->>'status' IS DISTINCT FROM 'waitlist'
     OR NOT pg_temp.guest_cancel((v_own->>'attendee_id')::uuid, 'tc-g-token')
     OR pg_temp.booking((v_next->>'attendee_id')::uuid) <> 'confirmed' THEN
    RAISE EXCEPTION 'waitlist promotion on cancellation failed: % %', v_own, v_next;
  END IF;
  RAISE NOTICE 'PASS journey: waitlist promotion on cancellation';

  -- JOURNEY: the host still removes any booking and its request without a guest token.
  IF pg_temp.call_as('authenticated','{"role":"authenticated","sub":"71000000-0000-0000-0000-000000000001","email":"tc-host@example.test"}',
       format('SELECT public.cancel_attendee_with_promotion(%L,NULL)::jsonb', v_proxy2->>'attendee_id'))->>'success' IS DISTINCT FROM 'true'
     OR pg_temp.booking((v_proxy2->>'attendee_id')::uuid) <> 'cancelled'
     OR pg_temp.request((v_proxy2->>'request_id')::uuid) <> 'cancelled' THEN
    RAISE EXCEPTION 'host could not remove a pending proxy booking with its request';
  END IF;
  RAISE NOTICE 'PASS journey: host removes a booking and its request';
END;
$check$;
ROLLBACK;
