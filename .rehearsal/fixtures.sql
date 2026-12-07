BEGIN;
INSERT INTO auth.users (id, email, aud, role, raw_user_meta_data, raw_app_meta_data)
VALUES ('ec050000-0000-4000-8000-000000000001', 'host@example.test', 'authenticated', 'authenticated', '{"full_name":"Rehearsal Host"}', '{}');

INSERT INTO public.events (
  id, slug, public_slug, private_slug, access_code, title, description,
  public_summary, location_text, public_location_text, starts_at, capacity,
  host_user_id, host_name, host_contact_text, external_contact_mode,
  external_contact_value, visibility, is_public, public_discovery_enabled,
  status, participation_mode, interest_visibility, require_guest_email_for_join,
  show_host_publicly, custom_join_field_config
)
VALUES
  (
    'ec050000-0000-4000-8000-000000000002', 'ec05-guest-join', 'ec05-guest-join',
    'ec05-private-link-marker', 'ec05-private-code', 'Rehearsal Garden Meetup',
    'Synthetic garden meetup for this disposable rehearsal.',
    'Synthetic garden meetup.', '17 Private Fixture Lane', 'Garden District',
    now() + interval '7 days', 20, 'ec050000-0000-4000-8000-000000000001',
    'Rehearsal Host', '+1 202 555 0144', 'email', 'host-only@example.test',
    'public', true, true, 'scheduled', 'rsvp', 'count_only', true, true,
    '{"enabled":true,"type":"text","label":"What will you bring?","required":true,"options":[]}'
  ),
  (
    'ec050000-0000-4000-8000-000000000003', 'ec05-public-summary', 'ec05-public-summary',
    'ec05-summary-private-link', 'ec05-summary-private-code', 'Rehearsal Public Summary',
    'Private fixture details.', 'Public contact: published@example.test',
    '18 Private Fixture Lane', 'Garden District', now() + interval '7 days',
    20, 'ec050000-0000-4000-8000-000000000001', 'Rehearsal Host', '+1 202 555 0144',
    'email', 'host-only@example.test', 'semi_public', true, true, 'scheduled',
    'rsvp', 'count_only', true, true, NULL
  );
COMMIT;
