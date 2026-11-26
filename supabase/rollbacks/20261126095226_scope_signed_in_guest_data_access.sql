-- Rollback for guest data access hardening migration 20261126095226.

BEGIN;

DROP FUNCTION IF EXISTS public.host_lookup_user_by_email_secure(UUID, TEXT);
DROP FUNCTION IF EXISTS public.host_list_event_cohosts_contact_secure(UUID);

DROP POLICY IF EXISTS "Signed-in users read own and hosted guest profiles" ON public.attendee_profiles;
DROP POLICY IF EXISTS "Signed-in users insert own profiles" ON public.attendee_profiles;
DROP POLICY IF EXISTS "Signed-in users update own profiles" ON public.attendee_profiles;
DROP POLICY IF EXISTS "Signed-in users read own sessions" ON public.attendee_sessions;
DROP POLICY IF EXISTS "Signed-in users create own sessions" ON public.attendee_sessions;
DROP POLICY IF EXISTS "Signed-in users update own sessions" ON public.attendee_sessions;
DROP POLICY IF EXISTS "Signed-in users delete own sessions" ON public.attendee_sessions;

CREATE POLICY "Allow profile lookup by email" ON public.attendee_profiles FOR SELECT USING (true);
CREATE POLICY "Allow profile management" ON public.attendee_profiles FOR ALL USING (true) WITH CHECK (true);
CREATE POLICY "Profiles updatable by anyone" ON public.attendee_profiles FOR UPDATE USING (true) WITH CHECK (true);
CREATE POLICY "Profiles viewable by anyone" ON public.attendee_profiles FOR SELECT USING (true);
CREATE POLICY "Public can create profiles" ON public.attendee_profiles FOR INSERT WITH CHECK (true);
CREATE POLICY "Allow session creation" ON public.attendee_sessions FOR INSERT WITH CHECK (true);
CREATE POLICY "Allow session lookup" ON public.attendee_sessions FOR SELECT USING (true);
CREATE POLICY "Public can create sessions" ON public.attendee_sessions FOR INSERT WITH CHECK (true);
CREATE POLICY "Sessions viewable by anyone" ON public.attendee_sessions FOR SELECT USING (true);

REVOKE ALL ON TABLE public.attendee_profiles FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.attendee_sessions FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.attendee_profiles, public.attendee_sessions TO authenticated;

COMMIT;
