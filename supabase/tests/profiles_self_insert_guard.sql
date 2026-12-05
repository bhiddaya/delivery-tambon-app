-- Run inside begin ... rollback after the migration. profiles.id has no FK to auth.users.
do $$
declare
 checks integer := 0;
 uid uuid := gen_random_uuid();
 bot uuid := gen_random_uuid();
 st text;
begin
 execute 'set local role authenticated';
 perform set_config('request.jwt.claims', json_build_object('sub',uid,'role','authenticated')::text, true);

 if current_user <> 'authenticated' then raise exception 'role switch failed'; end if; checks:=checks+1;

 begin
  insert into public.profiles(id, role, full_name) values (uid, 'superadmin', 'guard test');
  raise exception 'superadmin self-insert accepted';
 exception when others then
  get stacked diagnostics st = returned_sqlstate;
  if st <> '42501' then raise exception 'superadmin: expected 42501 got % (%)', st, sqlerrm; end if;
 end; checks:=checks+1;

 begin
  insert into public.profiles(id, role, full_name) values (uid, 'admin', 'guard test');
  raise exception 'admin self-insert accepted';
 exception when others then
  get stacked diagnostics st = returned_sqlstate;
  if st <> '42501' then raise exception 'admin: expected 42501 got % (%)', st, sqlerrm; end if;
 end; checks:=checks+1;

 insert into public.profiles(id, role, full_name) values (uid, 'customer', 'guard test');
 if not exists (select 1 from public.profiles where id = uid and role = 'customer') then
  raise exception 'customer self-insert missing'; end if; checks:=checks+1;

 execute 'reset role';
 if current_user = 'authenticated' then raise exception 'reset role failed'; end if; checks:=checks+1;
 insert into public.profiles(id, role, full_name) values (bot, 'admin', 'guard test');
 if not exists (select 1 from public.profiles where id = bot and role = 'admin') then
  raise exception 'privileged staff insert blocked'; end if; checks:=checks+1;

 if checks <> 6 then raise exception 'unexpected check count: %', checks; end if;
 perform set_config('profiles_guard.checks', checks::text, true);
end $$;
select current_setting('profiles_guard.checks')::integer as passed_checks;
