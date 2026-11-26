-- guest data access hardening

REVOKE ALL ON FUNCTION public.merge_attendee_profiles(UUID, UUID, TEXT) FROM anon;
