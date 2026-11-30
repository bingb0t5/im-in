# I’m In guest-preserving access-hardening rollout

## Architecture and guest-preserving boundary

Unsigned guests continue to join activities, join waitlists, ask to join (host approval), request access to semi-public/private activities, save activities (“I’m thinking about it”), add proxy attendees, and cancel their own RSVPs **without requiring sign-in**.

- **Bounded guest bootstrap & session continuity:**
  - `public.create_guest_session(p_first_name, p_last_name, p_email)` creates a new unclaimed guest profile and returns **only** that guest's own high-entropy session token and 5-field allowlisted profile (`id, email, first_name, last_name, full_name`). Colliding emails never attach to or disclose an existing profile.
  - Existing unclaimed guest sessions continue working across upgrade without forcing sign-in (`public.get_guest_profile_by_session` validates unclaimed tokens and slides expiry forward when active within 15 days of expiration).
  - `public.reissue_guest_session(p_session_token)` rotates an active unclaimed guest token to a fresh 30-day token and expires the replaced token without requiring sign-in.
  - When a guest profile is claimed by a signed-in account (`user_id`, `lalo_user_id`, or `whatsapp_verified_at` set), triggers immediately expire its guest bearer tokens (`expires_at = '-infinity'`), and all token-scoped RPCs refuse claimed profiles.
- **Direct anonymous table access removed:**
  - `anon` and `PUBLIC` direct table privileges are revoked on `attendee_profiles`, `attendee_sessions`, `events`, `event_attendees`, `event_interests`, `event_join_requests`, `event_access_requests`, `event_waitlist_positions`, `event_signup_field_answers`, `event_hosts`, and `event_gallery_images`.
  - All unsigned guest reads and writes flow through bounded `SECURITY DEFINER` RPCs (`create_guest_session`, `get_guest_profile_by_session`, `reissue_guest_session`, `update_guest_profile_by_session`, `request_or_submit_rsvp_with_custom_answer`, `get_my_join_request_for_event`, `toggle_event_interest`, `submit_event_access_request`, `add_proxy_attendee_with_custom_answer`, `cancel_attendee_with_promotion(uuid, text)`, `get_guest_bookings`, `get_guest_interests`).
- **Strict per-guest isolation & public-view redaction:**
  - Every guest read/write checks that the active unclaimed session token owns the target profile; cross-profile `p_attendee_profile_id` attempts are rejected.
  - `list_public_calendar_events` always returns `NULL` for exact `location_text` and `access_code` while keeping `public_location_text`, `confirmed_count`, and `thinking_count` intact.
  - `get_event_for_view` redacts exact `location_text` and `google_maps_url` on public unjoined views (unlocking them once the caller is confirmed/waitlisted, approved, shared, host, or holding a valid private link/access code) and keeps `access_code`, `join_code`, `host_contact_text`, `external_contact_value`, and `host_user_id` host-only.
  - `list_event_attendees_for_view` and `list_event_interests_for_view` return count-only redacted rows (`guest_name = ''`, `guest_email = NULL`, all IDs `NULL`) to anonymous/unowned callers so aggregate counts stay intact without exposing attendee lists or other guests' participation.
  - `get_guest_bookings` and `get_guest_interests` project safe event JSONB without `access_code`, `private_slug`, `join_code`, `host_contact_text`, `external_contact_value`, or `host_user_id` (and exact `location_text` / `google_maps_url` only for confirmed/waitlisted bookings).

## Migration apply order & rollback

Apply the migrations in timestamp order on top of the verified baseline:

1. `supabase/migrations/20261126092500_guest_session_access_functions.sql`
2. `supabase/migrations/20261126095226_scope_signed_in_guest_data_access.sql`
3. `supabase/migrations/20261126110000_guest_data_access_hardening.sql`
4. `supabase/migrations/20261126120000_guest_data_access_proxy_identity.sql`
5. `supabase/migrations/20261126130000_infra_merge_anon_revoke.sql`
6. `supabase/migrations/20261126140000_infra_private_link_slug.sql`
7. `supabase/migrations/20261128191202_harden_guest_profile_and_private_event_fields.sql`
8. `supabase/migrations/20261129120000_guest_preserving_access_hardening.sql`

Deploy the matching client revision (using token-scoped guest RPCs including `submit_event_access_request` and `reissue_guest_session`, and removing anonymous direct table writes to `event_interests` and `event_access_requests`) in coordination with the database apply. On live Supabase project `qxktbdjzhctfxnafiaxk` where `20261126092500` through `20261126140000` are already applied out-of-band, apply only `20261128191202_harden_guest_profile_and_private_event_fields.sql` followed by `20261129120000_guest_preserving_access_hardening.sql` (do not re-run `20261126*`).

To roll back `20261129120000_guest_preserving_access_hardening.sql`, run the explicit SQL rollback at `supabase/rollbacks/20261129120000_guest_preserving_access_hardening.sql` and verify with `supabase/tests/check_guest_preserving_hardening_rollback.sql`. The rollback drops the new claim triggers and RPCs, restores the pre-`20261129120000` function bodies, `service_role` RPC grants, `cancel_attendee_with_promotion(uuid, text DEFAULT NULL)` signature, and `anon` table grants on the 7 newly locked tables (for compatibility with the live pre-hardening frontend), while leaving already-expired claimed credentials expired and keeping `attendee_profiles`, `attendee_sessions`, `events`, and `event_attendees` revoked from `anon`. Do not use `supabase migration repair` as a substitute for SQL rollback.

## Isolated-staging and pre-live prerequisites (Infra coordination)

Before any isolated staging or live rollout on Supabase project `qxktbdjzhctfxnafiaxk`:

1. **Authoritative executable baseline:** Infra must supply an unredacted, atomic pre-apply schema snapshot (including exact live `request_or_submit_rsvp`, `submit_rsvp`, `get_guest_bookings`, `get_guest_interests`, `list_public_calendar_events`, and effective table/function ACLs) so the rollback script is validated against the live hosted baseline rather than a reconstructed fixture.
2. **Isolated staging environment:** Provision an isolated staging Supabase project/branch + matching frontend preview deployment wired to it, then execute end-to-end unsigned guest journey (join, waitlist, ask, save, session continuation/reissue), cross-guest/anonymous isolation, public-view redaction, and rollback verification against that isolated staging stack before any live apply.
3. **Served revision & Verify provenance:** Confirm the production hosting environment, served commit, Supabase project binding, and canonical `lalo-verify` artifact provenance. Local build used the tracked compatibility artifact at `src/vendor/lalo-verify` (`lalo-verify` `0.1.0`, manifest SHA-256 `2d72f7cd52868bab1d0ed3f2fdb859310e07e2121ac51138988d94c764bc895f`, source commit `2781c53140a61afb9f3d603d524adcea919b1931`).
