-- guest data access hardening
DROP FUNCTION IF EXISTS public.get_guest_profile_by_session(text);
DROP FUNCTION IF EXISTS public.create_guest_session(text, text, text);
DROP FUNCTION IF EXISTS public.update_guest_profile_by_session(text, text, text, text);
