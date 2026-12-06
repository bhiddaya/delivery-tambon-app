-- Owner grant: the owner confirmed in chat (2026-12-06) that profile 9300feca (signs in with their Gmail;
-- staff_line_accounts superadmin "เจ้าของระบบ") is their account. The sync trigger mirrors it to
-- profiles.role = 'superadmin' until stage 3.
insert into public.role_grants(profile_id, kind, status, approved_at, reason)
values ('9300feca-0701-4626-8f74-ec95e6cc4670', 'owner', 'approved', now(), 'เจ้าของยืนยันในแชต 6 ธ.ค. 2569');
