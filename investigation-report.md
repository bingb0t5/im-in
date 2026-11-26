# Guest data access hardening

## Local verification

- `npm test` passed: 8 test files, 44 tests.
- `scripts/check_signed_in_guest_data_access.sh` passed, including its disposable PostgreSQL policy checks and the new anonymous merge-revoke assertion.
- `scripts/check_signed_out_private_links.sh` passed against disposable PostgreSQL: valid semi-public/private slugs retain full link access, while a public slug alone does not unlock semi-public details.
- Applied the guest session, signed-in access, hardening, and proxy identity migrations to a disposable PostgreSQL database, then ran `supabase/tests/check_guest_data_access_hardening.sql`; all assertions passed. The checked-in schema snapshot omits several prerequisite helper definitions, so the scratch database supplied placeholder definitions for those unrelated helpers before applying the hardening migration.
- The full local Supabase stack could not start because Docker reported that all predefined address pools were subnetted. The disposable SQL database checks completed separately.
- `npm run lint` passed after syncing the `lalo-verify` artifact from the repository's documented base using its `/lalo-verify/latest/manifest.json` path.
- `npm run build` passed. Vite reported two chunks above its 500 kB advisory threshold.

The event-view function changes its returned columns. PostgreSQL documents that `CREATE OR REPLACE FUNCTION` cannot change a function's return type, so the migration drops and recreates that exact signature; it does not use `CASCADE`, allowing PostgreSQL to stop if a live schema has a dependent object that must be handled first. [PostgreSQL `CREATE FUNCTION`](https://www.postgresql.org/docs/current/sql-createfunction.html)

The member journeys guest sign-up, RSVP, cancel, add proxy, guest merge check, and host dashboard were not run in the full application. For each journey, both allowed and refused caller paths remain untested end to end.

## Live database apply order

Apply the additive RPC migration before deploying the client:

1. `supabase/migrations/20261126092500_guest_session_access_functions.sql`

Deploy the client containing the token-based guest merge eligibility call and matching guest RPC calls.

After the client deploy, apply these migrations in order:

2. `supabase/migrations/20261126095226_scope_signed_in_guest_data_access.sql`
3. `supabase/migrations/20261126110000_guest_data_access_hardening.sql`
4. `supabase/migrations/20261126120000_guest_data_access_proxy_identity.sql`
5. `supabase/migrations/20261126130000_infra_merge_anon_revoke.sql`
6. `supabase/migrations/20261126140000_infra_private_link_slug.sql`

The final two migrations can follow the client deploy with the other restrictive changes. The revoke intentionally removes the anonymous grant on `merge_attendee_profiles`; the private-link migration then returns the private slug only to callers that used that slug.

## Rollback

Roll back the client deployment first so its callers return to the prior contract. Then apply the database rollbacks in reverse order:

1. `supabase/rollbacks/20261126120000_guest_data_access_proxy_identity.sql`
2. `supabase/rollbacks/20261126110000_guest_data_access_hardening.sql`
3. `supabase/rollbacks/20261126095226_scope_signed_in_guest_data_access.sql`
4. `supabase/rollbacks/20261126092500_guest_session_access_functions.sql`

Each rollback file restores or removes the objects introduced by its matching migration. Keep the additive guest RPCs until the client is rolled back; remove them last.

For `20261126130000_infra_merge_anon_revoke.sql`, restore the previous anonymous execute grant with `GRANT EXECUTE ON FUNCTION public.merge_attendee_profiles(uuid,uuid,text) TO anon;` only after the client rollback.

For `20261126140000_infra_private_link_slug.sql`, restore the prior `get_event_for_view(text,text,text)` body from `supabase/migrations/20261126110000_guest_data_access_hardening.sql` with `CREATE OR REPLACE FUNCTION` after rolling back the client. Keep its return type unchanged; the migration changes only which private slug value is returned.
