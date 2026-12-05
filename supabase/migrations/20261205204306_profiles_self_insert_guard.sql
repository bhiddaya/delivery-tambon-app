-- Block self-insert of staff roles on public.profiles.
-- RLS profiles_insert_self only checks id = auth.uid(), so a signed-in account
-- without a profile could insert role 'admin'/'superadmin'. merchant/driver stay
-- with profiles_partner_role_line_only (shows the LINE signup link).
create or replace function public.profiles_guard_self_insert()
returns trigger
language plpgsql
set search_path to 'public', 'pg_temp'
as $$
begin
  if current_user in ('authenticated', 'anon')
     and new.role is not null
     and new.role not in ('customer', 'merchant', 'driver') then
    raise exception 'บทบาทนี้ตั้งได้โดยทีมงานเท่านั้น' using errcode = '42501';
  end if;
  return new;
end $$;

revoke execute on function public.profiles_guard_self_insert() from public, anon, authenticated;

drop trigger if exists profiles_guard_self_insert on public.profiles;
create trigger profiles_guard_self_insert
  before insert on public.profiles
  for each row execute function public.profiles_guard_self_insert();
