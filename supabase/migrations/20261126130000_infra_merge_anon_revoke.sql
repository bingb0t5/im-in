-- guest data access hardening
revoke execute on function public.merge_attendee_profiles(uuid,uuid,text) from anon;
