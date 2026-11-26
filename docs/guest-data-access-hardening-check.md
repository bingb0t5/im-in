# Guest data access hardening

The migration `supabase/migrations/20261126095226_scope_signed_in_guest_data_access.sql` removes the broad policies on `attendee_profiles` and `attendee_sessions`. `event_attendees` is unchanged because the live audit showed its existing policies were already scoped.

Signed-in table access is now:

- `attendee_profiles`: read the caller's own profiles and profiles attached to attendees of events the caller hosts. A profile with no `user_id` can be claimed only by the authenticated account whose verified JWT email matches the profile email. Inserts and updates require ownership; a host does not get direct profile write access.
- `attendee_sessions`: read and mutate sessions for the caller's own profile, including an unclaimed profile matching the caller's verified email. Hosts do not get direct session access because the token is a bearer credential.
- `host_lookup_user_by_email_secure(event_id, email)`: host-only, exact case-insensitive email lookup scoped to the event host, returns only `user_id` and display name.
- `host_list_event_cohosts_contact_secure(event_id)`: host-only, returns display names and WhatsApp numbers for the primary host and co-hosts of that event only.

## Client access inventory

The following are all direct frontend references to these two tables in `src/` at this revision. `guestService.ts` is Slice B guest/session behavior; it was not changed here.

| File and line | Operation | Access after this migration |
| --- | --- | --- |
| `src/pages/HostDashboard.tsx:622` | Read names of profiles attached as guest adders on the displayed event | Allowed when caller hosts that event; profile policy checks `event_attendees` plus `is_event_host`. |
| `src/pages/HostDashboard.tsx:972` | Read host/co-host contacts | Uses `host_list_event_cohosts_contact_secure`; scoped to current event. |
| `src/pages/HostDashboard.tsx:1027` | Find an account by email before adding a co-host | Uses `host_lookup_user_by_email_secure`; scoped to current event and returns no email. |
| `src/pages/EventDetail.tsx:332` | Read names/email flags for attendee adder profiles | Host of the event can read attached profiles; other viewers receive no profile rows. |
| `src/pages/EventDetail.tsx:530` | Read the signed-in user's own profile | Allowed by own-profile policy. Event host display name already comes from `get_event_for_view` at `src/pages/EventDetail.tsx:688`. |
| `src/pages/CreateEvent.tsx:1247` | Email lookup in the guest join flow | Guest join path, outside signed-in/host table access in this slice; not exercised here. |
| `src/services/guestService.ts:502` | Read a session by supplied token | Own or verified-email-matched session only. Guest-token behavior for signed-out users belongs to Slice B and is not proven by this check. |
| `src/services/guestService.ts:539,558,575,595` | Read/create a profile and session for guest creation | Own profile/session is allowed for signed-in creation. Signed-out guest creation is Slice B and is not proven here. |
| `src/services/guestService.ts:641,656` | Read profile and create a recovery session by email | A signed-in account can only see/create for its verified-email-matched profile. Signed-out recovery is Slice B and is not proven here. |
| `src/services/guestService.ts:673,680,690` | Read/update profile email or merge profiles | Direct profile read/update is constrained to own/verified-email profile. `merge_attendee_profiles` retains its existing function-level ownership/session-token checks. |
| `src/services/guestService.ts:837,890` | Merge a stored guest profile into a signed-in profile | Existing `merge_attendee_profiles` RPC; not reimplemented by this migration. The RPC itself was not executed in the disposable check. |
| `src/services/guestService.ts:926,932,979,995,1016,1024,1037,1094` | Read, create, claim, or update a signed-in profile | Own row and verified-email claim are allowed; writes must end with `user_id = auth.uid()`. |

No frontend host flow directly writes `attendee_profiles` or `attendee_sessions`. Host writes to `event_attendees` and `event_hosts` are outside these table policies. The host RPC reads retained from `supabase/migrations/20260407113000_host_contact_privacy_secure_rpcs.sql` are `host_list_share_suggestions_secure` at `HostDashboard.tsx:349`, `host_list_event_access_log_secure` at `HostDashboard.tsx:373`, `host_list_notification_recipients_secure` at `HostDashboard.tsx:389`, `host_list_private_access_users_secure` at `HostDashboard.tsx:460`, and `host_lookup_user_by_whatsapp_secure` at `HostDashboard.tsx:547`. The new co-host contact and email lookup paths are at `HostDashboard.tsx:972` and `HostDashboard.tsx:1027`.

Signed-in profile merge calls are `merge_attendee_profiles` at `guestService.ts:680`, `guestService.ts:837`, and `guestService.ts:890`. They retain their existing function-level ownership and session-token checks.

## Local proof

Run `scripts/check_signed_in_guest_data_access.sh`. It starts a temporary local `postgres:16` container, creates synthetic owner, host, co-host, guest, and unrelated-account rows, applies the migration, runs RLS and RPC assertions as the `authenticated` role, applies the rollback, and removes the container.

The check proves these outcomes:

- A signed-in user reads, inserts, and updates their profile and creates, reads, updates, and deletes their own sessions.
- A verified-email owner can read and claim their matching unclaimed profile, then delete its recovery session.
- A host reads a guest profile only when the guest is attached to an event they host. Direct host edits to that guest profile affect zero rows.
- Another account cannot read or update that guest profile, read its session, insert a profile for the owner, or create a session for that profile.
- A non-host cannot call either host-only lookup. The co-host RPC returns only this event's host/co-host contact rows; the email RPC returns only the requested account ID and display name.
- The rollback applies cleanly in the disposable database.

This is a focused disposable PostgreSQL proof, not an application-wide E2E run against the full Supabase schema. The check does not exercise signed-out guest-token flows, the existing `merge_attendee_profiles` function, or the five pre-existing host RPCs listed above; their existing behavior was not proven by this check. It also does not exercise a real Supabase Auth JWT/PostgREST request. No production, staging, or live-app access was used.
