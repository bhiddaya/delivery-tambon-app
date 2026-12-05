-- Execute after the role_grants migrations within BEGIN / ROLLBACK.
-- Each failed check raises its name.
do $$
declare
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); d uuid:=gen_random_uuid(); e uuid:=gen_random_uuid();
 r record; n integer; checks integer:=0; raised boolean;
begin
 -- backfill counts (before any test rows exist)
 select count(*) into n from public.role_grants where kind='merchant';
 if n <> (select count(*) from public.profiles where role='merchant') then raise exception 'backfill counts: merchant'; end if;
 select count(*) into n from public.role_grants where kind='driver';
 if n <> (select count(*) from public.profiles where role='driver') then raise exception 'backfill counts: driver'; end if;
 select count(*) into n from public.role_grants where kind='staff';
 if n <> (select count(distinct profile_id) from public.admin_scopes where tambon_id is null) then raise exception 'backfill counts: staff'; end if;
 if exists (select 1 from public.role_grants where kind='owner') then raise exception 'backfill counts: owner'; end if;
 checks:=checks+1;

 insert into auth.users(id,email,raw_app_meta_data,raw_user_meta_data)
 select x,'role-grants-'||x||'@qa.invalid','{}','{}' from unnest(array[a,b,c,d,e]) x;
 insert into public.profiles(id,full_name,role,approved,is_test) values
  (a,'QA grants A','customer',true,true),(b,'QA grants B','customer',true,true);

 -- legacy sync (grant -> profiles)
 insert into public.role_grants(profile_id,kind,status) values(a,'merchant','pending');
 select * into r from public.profiles where id=a;
 if r.role<>'merchant' or r.approved then raise exception 'legacy sync: pending merchant'; end if;
 update public.role_grants set status='approved' where profile_id=a and kind='merchant';
 select * into r from public.profiles where id=a;
 if r.role<>'merchant' or not r.approved then raise exception 'legacy sync: approved merchant'; end if;
 insert into public.role_grants(profile_id,kind,status) values(a,'driver','approved');
 select * into r from public.profiles where id=a;
 if r.role<>'merchant' then raise exception 'legacy sync: merchant outranks driver'; end if;
 update public.role_grants set status='suspended' where profile_id=a and kind='merchant';
 select * into r from public.profiles where id=a;
 if r.role<>'driver' or not r.approved then raise exception 'legacy sync: suspended merchant falls to driver'; end if;
 delete from public.role_grants where profile_id=a;
 select * into r from public.profiles where id=a;
 if r.role<>'customer' or not r.approved then raise exception 'legacy sync: delete'; end if;
 checks:=checks+1;

 -- bot approve (profiles -> grant)
 insert into public.profiles(id,full_name,role,approved,is_test) values(c,'QA grants bot','driver',false,true);
 if (select status from public.role_grants where profile_id=c and kind='driver') is distinct from 'pending' then raise exception 'bot approve: no pending grant'; end if;
 update public.profiles set approved=true where id=c;
 if (select status from public.role_grants where profile_id=c and kind='driver') is distinct from 'approved' then raise exception 'bot approve: not approved'; end if;
 checks:=checks+1;

 -- bot never demotes
 update public.profiles set approved=false where id=c;
 if (select status from public.role_grants where profile_id=c and kind='driver') is distinct from 'approved' then raise exception 'bot never demotes'; end if;
 checks:=checks+1;

 -- bot customer
 insert into public.profiles(id,full_name,role,approved,is_test) values(d,'QA grants cust','customer',true,true);
 if exists (select 1 from public.role_grants where profile_id=d) then raise exception 'bot customer'; end if;
 checks:=checks+1;

 -- has_grant
 perform set_config('request.jwt.claims',jsonb_build_object('sub',c,'role','authenticated')::text,true);
 if not public.has_grant('driver') or public.has_grant('merchant') then raise exception 'has_grant: approved driver'; end if;
 update public.profiles set suspended_at=now() where id=c;
 if public.has_grant('driver') then raise exception 'has_grant: suspended'; end if;
 perform set_config('request.jwt.claims','{}',true);
 if public.has_grant('driver') then raise exception 'has_grant: anon'; end if;
 if not has_function_privilege('anon','public.has_grant(text)','EXECUTE') then raise exception 'has_grant: anon execute'; end if;
 if has_function_privilege('authenticated','public.grant_ok(uuid,text)','EXECUTE') then raise exception 'has_grant: grant_ok exposed'; end if;
 checks:=checks+1;

 -- bot reapply after reject
 insert into public.profiles(id,full_name,role,approved,is_test) values(e,'QA grants reapply','customer',true,true);
 insert into public.role_grants(profile_id,kind,status,reason) values(e,'merchant','rejected','QA reject');
 if (select role from public.profiles where id=e) <> 'customer' then raise exception 'bot reapply after reject: setup'; end if;
 update public.profiles set role='merchant', approved=false where id=e;
 select * into r from public.role_grants where profile_id=e and kind='merchant';
 if r.status<>'pending' or r.reason is not null or r.approved_by is not null or r.approved_at is not null then raise exception 'bot reapply after reject'; end if;
 if (select role from public.profiles where id=e) <> 'merchant' then raise exception 'bot reapply after reject: role'; end if;
 checks:=checks+1;

 -- grants rls
 insert into public.role_grants(profile_id,kind,status) values(a,'driver','approved'),(b,'merchant','pending');
 perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);
 perform set_config('role','authenticated',true);
 select count(*) into n from public.role_grants;
 if n<>1 then raise exception 'grants rls: sees % rows',n; end if;
 raised:=false;
 begin
  insert into public.role_grants(profile_id,kind,status) values(a,'staff','approved');
 exception when others then raised:=true; end;
 perform set_config('role','postgres',true);
 if not raised then raise exception 'grants rls: direct insert allowed'; end if;
 checks:=checks+1;

 raise notice 'role_grants: % checks passed',checks;
 perform set_config('role_grants.checks',checks::text,true);
end;
$$;
