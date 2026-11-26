# Guest data access hardening

## Local checks

Run `scripts/check_signed_in_guest_data_access.sh` for the signed-in access policy and rollback checks in a disposable PostgreSQL container.

Apply `supabase/migrations/20261126110000_guest_data_access_hardening.sql` and `supabase/migrations/20261126120000_guest_data_access_proxy_identity.sql` to a disposable database, then run `supabase/tests/check_guest_data_access_hardening.sql` with `psql` to check the RPC signatures and grants.

These checks do not run the browser member journeys or use a live environment.
