-- Execute after the role_grants migrations within BEGIN / ROLLBACK.
-- Each failed check raises its name.
do $$
declare
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); d uuid:=gen_random_uuid(); e uuid:=gen_random_uuid();
 r record; n integer; checks integer:=0; raised boolean;
 ta uuid:=gen_random_uuid(); tb uuid:=gen_random_uuid(); sa uuid:=gen_random_uuid(); sb uuid:=gen_random_uuid();
 oa uuid:=gen_random_uuid(); ob uuid:=gen_random_uuid(); team uuid:=gen_random_uuid(); rb uuid:=gen_random_uuid();
 ra uuid:=gen_random_uuid(); cu uuid:=gen_random_uuid(); ow uuid:=gen_random_uuid();
 fa bigint; fb bigint; ride bigint; ids bigint[];
 pp uuid:=gen_random_uuid(); pa uuid:=gen_random_uuid(); rp uuid:=gen_random_uuid(); cn uuid:=gen_random_uuid(); mib uuid:=gen_random_uuid();
 po1 bigint; po2 bigint; fr bigint; res jsonb; tc uuid:=gen_random_uuid(); rj uuid:=gen_random_uuid();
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

 -- helpers fixture: tambons A/B, shop a (pin 13.00,100.00) in A, shop b (no pin) in B, paid pending food orders, pending ride in A
 insert into public.tambons(id,name,slug) values(ta,'QA grants A','qa-grants-a-'||ta),(tb,'QA grants B','qa-grants-b-'||tb);
 insert into auth.users(id,email,raw_app_meta_data,raw_user_meta_data)
 select x,'role-grants-'||x||'@qa.invalid','{}','{}' from unnest(array[oa,ob,team,rb,ra,cu,ow]) x;
 insert into public.profiles(id,full_name,role,approved,is_test,tambon_id) values
  (oa,'QA shop A','customer',true,true,ta),(ob,'QA shop B','customer',true,true,tb),(team,'QA team','customer',true,true,ta),
  (rb,'QA rider B','customer',true,true,tb),(ra,'QA rider A','customer',true,true,ta),(cu,'QA customer','customer',true,true,ta),
  (ow,'QA owner','customer',true,true,ta);
 insert into public.role_grants(profile_id,kind,status) values
  (oa,'merchant','approved'),(ob,'merchant','approved'),(team,'staff','approved'),
  (rb,'driver','approved'),(ra,'driver','approved'),(ow,'owner','approved');
 insert into public.merchants(id,profile_id,tambon_id,name,is_test,lat,lng) values(sa,oa,ta,'QA shop a',true,13.00,100.00);
 insert into public.merchants(id,profile_id,tambon_id,name,is_test) values(sb,ob,tb,'QA shop b',true);
 insert into public.orders(type,status,tambon_id,customer_id,merchant_id,is_test,customer_paid_at) values('food','pending',ta,cu,sa,true,now()) returning id into fa;
 insert into public.orders(type,status,tambon_id,customer_id,merchant_id,is_test,customer_paid_at) values('food','pending',tb,cu,sb,true,now()) returning id into fb;
 insert into public.orders(type,status,tambon_id,customer_id,is_test) values('ride','pending',ta,cu,true) returning id into ride;
 ids:=array[fa,fb,ride];

 -- team sees all (through RLS)
 perform set_config('request.jwt.claims',jsonb_build_object('sub',team,'role','authenticated')::text,true);
 perform set_config('role','authenticated',true);
 select count(*) into n from public.orders where id=any(ids);
 if n<>3 then raise exception 'team sees all: orders %',n; end if;
 select count(*) into n from public.profiles where id in (oa,ob);
 if n<>2 then raise exception 'team sees all: profiles %',n; end if;
 perform set_config('role','postgres',true);
 checks:=checks+1;

 -- shop isolation
 perform set_config('request.jwt.claims',jsonb_build_object('sub',oa,'role','authenticated')::text,true);
 perform set_config('role','authenticated',true);
 select count(*) into n from public.orders where merchant_id=sb;
 if n<>0 then raise exception 'shop isolation: sees % orders of shop b',n; end if;
 select count(*) into n from public.orders where merchant_id=sa;
 if n<>1 then raise exception 'shop isolation: own orders %',n; end if;
 perform set_config('role','postgres',true);
 checks:=checks+1;

 -- rider near: rider B (tambon B) 1 km from shop a sees it; 33 km away does not
 insert into public.drivers(profile_id,lat,lng,location_updated_at) values(rb,13.01,100.00,now()-interval '1 minute');
 perform set_config('request.jwt.claims',jsonb_build_object('sub',rb,'role','authenticated')::text,true);
 perform set_config('role','authenticated',true);
 select count(*) into n from public.orders where id=fa;
 if n<>1 then raise exception 'rider near: near rider does not see shop a order'; end if;
 perform set_config('role','postgres',true);
 update public.drivers set lat=13.30 where profile_id=rb;
 perform set_config('role','authenticated',true);
 select count(*) into n from public.orders where id=fa;
 if n<>0 then raise exception 'rider near: far rider sees shop a order'; end if;
 perform set_config('role','postgres',true);
 checks:=checks+1;

 -- rider stale falls back to tambon: 9 h old position (right next to shop a) -> tambon B jobs only
 update public.drivers set lat=13.01, location_updated_at=now()-interval '9 hours' where profile_id=rb;
 perform set_config('role','authenticated',true);
 select count(*) into n from public.orders where id=fb;
 if n<>1 then raise exception 'rider stale: does not see tambon B job'; end if;
 select count(*) into n from public.orders where id=fa;
 if n<>0 then raise exception 'rider stale: sees shop a order'; end if;
 perform set_config('role','postgres',true);
 checks:=checks+1;

 -- ride by tambon: rider A (no location) sees the ride in tambon A; rider B (fresh location) does not
 perform set_config('request.jwt.claims',jsonb_build_object('sub',ra,'role','authenticated')::text,true);
 perform set_config('role','authenticated',true);
 select count(*) into n from public.orders where id=ride;
 if n<>1 then raise exception 'ride by tambon: rider A does not see ride'; end if;
 perform set_config('role','postgres',true);
 update public.drivers set location_updated_at=now() where profile_id=rb;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',rb,'role','authenticated')::text,true);
 perform set_config('role','authenticated',true);
 select count(*) into n from public.orders where id=ride;
 if n<>0 then raise exception 'ride by tambon: rider B sees ride'; end if;
 perform set_config('role','postgres',true);
 checks:=checks+1;

 -- rider suspended: no pending jobs, can still order for themselves
 update public.role_grants set status='suspended' where profile_id=rb and kind='driver';
 perform set_config('role','authenticated',true);
 select count(*) into n from public.orders where id=any(ids);
 if n<>0 then raise exception 'rider suspended: sees % jobs',n; end if;
 insert into public.orders(type,status,tambon_id,customer_id,is_test) values('ride','pending',ta,rb,true);
 select count(*) into n from public.orders where customer_id=rb;
 if n<>1 then raise exception 'rider suspended: own order not visible'; end if;
 perform set_config('role','postgres',true);
 checks:=checks+1;

 -- owner only: staff is not owner; owner is superadmin
 perform set_config('request.jwt.claims',jsonb_build_object('sub',team,'role','authenticated')::text,true);
 perform set_config('role','authenticated',true);
 if public.cashbook_can_access('delivery',null) then raise exception 'owner only: staff reaches delivery cashbook'; end if;
 if public.is_superadmin() then raise exception 'owner only: staff is superadmin'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',ow,'role','authenticated')::text,true);
 if not public.is_superadmin() then raise exception 'owner only: owner is not superadmin'; end if;
 perform set_config('role','postgres',true);
 checks:=checks+1;

 -- two jobs one person: P has shop pa (next to shop a) and an approved driver grant;
 -- shop grant suspended -> shop actions stop, rider work and ordering go on
 insert into auth.users(id,email,raw_app_meta_data,raw_user_meta_data)
 select x,'role-grants-'||x||'@qa.invalid','{}','{}' from unnest(array[pp,rp,cn]) x;
 insert into public.profiles(id,full_name,role,approved,is_test,tambon_id,line_user_id,phone) values
  (pp,'QA two jobs','customer',true,true,ta,'Uqa-two-jobs-'||pp,'0810000001'),
  (rp,'QA pending rider','customer',true,true,ta,'Uqa-pending-rider-'||rp,null),
  (cn,'QA no tambon','customer',true,true,null,'Uqa-no-tambon-'||cn,'0810000002');
 insert into public.role_grants(profile_id,kind,status) values(pp,'merchant','approved'),(pp,'driver','approved'),(rp,'driver','pending');
 insert into public.merchants(id,profile_id,tambon_id,name,is_test,lat,lng) values(pa,pp,ta,'QA shop P',true,13.00,100.00);
 insert into public.drivers(profile_id,lat,lng,location_updated_at,is_online) values(pp,13.005,100.00,now(),true),(rp,13.001,100.00,now(),true);
 insert into public.orders(type,status,tambon_id,customer_id,merchant_id,is_test,customer_paid_at) values('food','pending',ta,cu,pa,true,now()) returning id into po1;
 insert into public.orders(type,status,tambon_id,customer_id,merchant_id,is_test,customer_paid_at) values('food','pending',ta,cu,pa,true,now()) returning id into po2;
 res:=public.partner_order_action_core(pp,po1,'accept_shop');
 if not coalesce((res->>'ok')::boolean,false) then raise exception 'two jobs one person: accept_shop %',res; end if;
 update public.role_grants set status='suspended' where profile_id=pp and kind='merchant';
 res:=public.partner_order_action_core(pp,po2,'accept_shop');
 if res->>'error' is distinct from 'not_approved' then raise exception 'two jobs one person: suspended shop accept_shop %',res; end if;
 res:=public.partner_order_action_core(pp,po1,'accept_driver');
 if not coalesce((res->>'ok')::boolean,false) then raise exception 'two jobs one person: accept_driver %',res; end if;
 insert into public.menu_items(id,merchant_id,name,price) values(mib,sb,'QA item b',50);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',pp,'role','authenticated')::text,true);
 perform set_config('role','authenticated',true);
 res:=public.customer_food_review(sb,jsonb_build_array(jsonb_build_object('id',mib,'qty',1)));
 perform set_config('role','postgres',true);
 if coalesce(res->>'error','') in ('line_login_required','registration_required','account_suspended') then raise exception 'two jobs one person: review %',res; end if;
 checks:=checks+1;

 -- no tambon write: customer of tambon A reviews shop b (tambon B) -> tambon stays A;
 -- a customer with no tambon is not sent to pick one
 update public.profiles set line_user_id='Uqa-cust-'||cu, phone='0810000003' where id=cu;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',cu,'role','authenticated')::text,true);
 perform set_config('role','authenticated',true);
 res:=public.customer_food_review(sb,jsonb_build_array(jsonb_build_object('id',mib,'qty',1)));
 perform set_config('role','postgres',true);
 if res->>'error' is not null then raise exception 'no tambon write: review %',res; end if;
 if (select tambon_id from public.profiles where id=cu) is distinct from ta then raise exception 'no tambon write: tambon changed'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',cn,'role','authenticated')::text,true);
 perform set_config('role','authenticated',true);
 res:=public.customer_food_review(sb,jsonb_build_array(jsonb_build_object('id',mib,'qty',1)));
 perform set_config('role','postgres',true);
 if res->>'error' is not null then raise exception 'no tambon write: tambonless customer %',res; end if;
 if (select tambon_id from public.profiles where id=cn) is not null then raise exception 'no tambon write: tambon written'; end if;
 checks:=checks+1;

 -- pending rider not dispatched: the nearest online test rider has only a pending grant
 if exists (select 1 from public.find_nearest_driver(13.00,100.00,ta,null,true) x where x.profile_id=rp) then
  raise exception 'pending rider not dispatched';
 end if;
 -- find_nearest_driver is SECURITY INVOKER; its direct caller service_role must still reach grant_ok
 if not has_function_privilege('service_role','public.grant_ok(uuid,text)','EXECUTE') then
  raise exception 'pending rider not dispatched: service_role cannot run grant_ok';
 end if;
 checks:=checks+1;

 -- rider out of reach: rider B (tambon B) 33 km from shop a cannot claim its job; 1 km away can
 update public.role_grants set status='approved' where profile_id=rb and kind='driver';
 update public.drivers set lat=13.30, lng=100.00, location_updated_at=now(), is_online=true where profile_id=rb;
 insert into public.orders(type,status,tambon_id,customer_id,merchant_id,is_test,customer_paid_at) values('food','pending',ta,cu,sa,true,now()) returning id into fr;
 res:=public.partner_order_action_core(rb,fr,'accept_driver');
 if res->>'error' is distinct from 'not_driver' then raise exception 'rider out of reach: far rider %',res; end if;
 update public.drivers set lat=13.01 where profile_id=rb;
 res:=public.partner_order_action_core(rb,fr,'accept_driver');
 if not coalesce((res->>'ok')::boolean,false) then raise exception 'rider out of reach: near rider of tambon B %',res; end if;
 checks:=checks+1;

 -- line list matches claim: rider B (tambon B) ~1 km from shop a lists its pending paid order, ~33 km away does not;
 -- the job rider B holds (fr) stays listed wherever the rider is
 update public.profiles set line_user_id='Uqa-rider-b-'||rb where id=rb;
 perform set_config('request.jwt.claims',jsonb_build_object('role','service_role')::text,true);
 res:=public.line_partner_flow('Uqa-rider-b-'||rb);
 if not coalesce(res->'jobs' @> jsonb_build_array(jsonb_build_object('id',fa)),false) then raise exception 'line list matches claim: near rider misses shop a order %',res; end if;
 if not coalesce((public.line_my_status('Uqa-rider-b-'||rb)->>'linked')::boolean,false) then raise exception 'line list matches claim: line_my_status smoke'; end if;
 update public.drivers set lat=13.30 where profile_id=rb;
 res:=public.line_partner_flow('Uqa-rider-b-'||rb);
 if coalesce(res->'jobs' @> jsonb_build_array(jsonb_build_object('id',fa)),true) then raise exception 'line list matches claim: far rider lists shop a order %',res; end if;
 if not coalesce(res->'jobs' @> jsonb_build_array(jsonb_build_object('id',fr)),false) then raise exception 'line list matches claim: held job hidden %',res; end if;
 checks:=checks+1;

 -- assign follows reach: the team cannot hand shop a's order to rider B ~33 km away (same error as before); ~1 km away it can
 perform set_config('request.jwt.claims',jsonb_build_object('sub',team,'role','authenticated')::text,true);
 raised:=false;
 begin
  perform public.admin_assign_order(fa,rb);
 exception when others then raised:=sqlerrm='เลือกได้เฉพาะไรเดอร์ที่อนุมัติแล้วของตำบลนี้'; end;
 if not raised then raise exception 'assign follows reach: far rider assigned or other error'; end if;
 update public.drivers set lat=13.01 where profile_id=rb;
 perform public.admin_assign_order(fa,rb);
 if (select driver_id from public.orders where id=fa) is distinct from rb then raise exception 'assign follows reach: near rider not assigned'; end if;
 perform set_config('request.jwt.claims','{}',true);
 checks:=checks+1;

 -- broadcast audience unchanged: a plain approved customer's device is a target (as with profiles.approved); a pending merchant's is not
 insert into public.push_subscriptions(profile_id,endpoint,p256dh,auth,kind) values
  (cn,'https://qa.invalid/push/'||cn,'qa','qa','agent'),(e,'https://qa.invalid/push/'||e,'qa','qa','merchant');
 res:=public.push_broadcast_targets();
 if not res @> jsonb_build_array(jsonb_build_object('endpoint','https://qa.invalid/push/'||cn)) then raise exception 'broadcast audience: customer device missing'; end if;
 if res @> jsonb_build_array(jsonb_build_object('endpoint','https://qa.invalid/push/'||e)) then raise exception 'broadcast audience: pending merchant device included'; end if;
 checks:=checks+1;

 -- rejected is not a role: a person whose only grant is a rejected driver grant (with a drivers row) is no rider:
 -- vehicle_availability of their own tambon C lists no vehicle; line_my_status shows no rider section
 insert into public.tambons(id,name,slug) values(tc,'QA grants C','qa-grants-c-'||tc);
 insert into auth.users(id,email,raw_app_meta_data,raw_user_meta_data) values(rj,'role-grants-'||rj||'@qa.invalid','{}','{}');
 insert into public.profiles(id,full_name,role,approved,is_test,tambon_id,line_user_id) values(rj,'QA rejected rider','customer',true,true,tc,'Uqa-rejected-'||rj);
 insert into public.role_grants(profile_id,kind,status,reason) values(rj,'driver','rejected','QA reject');
 insert into public.drivers(profile_id,location_updated_at) values(rj,now()); -- all fields set, so line_my_status's "d is not null" holds
 perform set_config('request.jwt.claims',jsonb_build_object('sub',rj,'role','authenticated')::text,true);
 if exists (select 1 from public.vehicle_availability()) then raise exception 'rejected is not a role: listed by vehicle_availability'; end if;
 perform set_config('request.jwt.claims','{}',true);
 if public.line_my_status('Uqa-rejected-'||rj)->>'text' like '%สถานะรับงาน%' then raise exception 'rejected is not a role: rider section shown'; end if;
 checks:=checks+1;

 -- staff, messaging, stats and link functions (Task 4)
 declare
  st uuid:=gen_random_uuid(); ag uuid:=gen_random_uuid(); rs uuid:=gen_random_uuid(); rq uuid:=gen_random_uuid();
  s1 jsonb; s2 jsonb; hc jsonb; td record; n1 integer; sid uuid:=gen_random_uuid();
 begin
  insert into auth.users(id,email,raw_app_meta_data,raw_user_meta_data)
  select x,'role-grants-'||x||'@qa.invalid','{}','{}' from unnest(array[st,ag,rs,rq]) x;
  insert into public.profiles(id,full_name,role,approved,is_test,tambon_id,line_user_id) values
   (st,'QA staff line','customer',true,true,ta,'Uqa-staff-'||st),
   (ag,'QA tambon agent','customer',true,true,ta,'Uqa-agent-'||ag),
   (rs,'QA stats rider','customer',true,false,ta,null),
   (rq,'QA stats pending rider','customer',true,false,ta,null);
  insert into public.role_grants(profile_id,kind,status) values (st,'staff','approved');
  insert into public.admin_scopes(profile_id,tambon_id) values (ag,ta); -- tambon agent row only: no staff level

  -- stats from grants: real (non-test) riders counted from role_grants; a pending rider is not an approved rider; customers = every profile
  s1:=public.admin_stats_snapshot();
  insert into public.role_grants(profile_id,kind,status) values (rs,'driver','approved'),(rq,'driver','pending'); insert into public.drivers(profile_id,is_online) values (rs,true);
  s2:=public.admin_stats_snapshot();
  select count(*) into n1 from public.role_grants g join public.profiles p on p.id=g.profile_id where g.kind='driver' and g.status='approved' and not p.is_test;
  if (s2->'profiles_by_role'->>'driver')::int is distinct from n1 or n1 <> coalesce((s1->'profiles_by_role'->>'driver')::int,0)+1 then raise exception 'stats from grants: rider count % vs %',s2->'profiles_by_role',n1; end if;
  if (s2->>'drivers_pending_approval')::int is distinct from (s1->>'drivers_pending_approval')::int+1 then raise exception 'stats from grants: pending riders'; end if;
  if (s2->'profiles_by_role'->>'customer')::int is distinct from (select count(*) from public.profiles where not is_test) then raise exception 'stats from grants: customers'; end if;
  checks:=checks+1;

  -- staff level: a team member is admin; a person with only a tambon-agent row has no level and no staff context
  if public.line_staff_level('Uqa-staff-'||st)->>'level' is distinct from 'admin' then raise exception 'staff level: team member'; end if;
  if public.line_staff_level('Uqa-agent-'||ag)->>'level' is not null then raise exception 'staff level: tambon agent row gives a level'; end if;
  if coalesce((public.line_staff_context('Uqa-agent-'||ag)->>'is_staff')::boolean,true) then raise exception 'staff level: tambon agent context'; end if;
  checks:=checks+1;

  -- links: new host and new paths
  if public.line_pwa_links('x')->>'home' is distinct from 'https://www.borvornthai.com/delivery' then raise exception 'links: pwa home'; end if;
  s1:=public.line_staff_context('Uqa-staff-'||st);
  if s1::text like '%vercel.app%' or s1::text like '%/apply-tambon%' then raise exception 'links: old host or path in staff context'; end if;
  if s1->'links'->>'ขอเปิดตำบลใหม่' is distinct from 'https://www.borvornthai.com/apply' or s1->'links'->>'สมัครร้านค้า/ไรเดอร์' is distinct from 'https://www.borvornthai.com/login' then raise exception 'links: staff context paths'; end if;
  checks:=checks+1;

  -- messaging: the team is hq everywhere; a tambon-agent row is only a customer; dhamma follows the team
  res:=public.message_flow('Uqa-staff-'||st,'ส่งข้อความ');
  if res->'reply'->'buttons'->0->>'label' is distinct from 'ส่งถึงตัวแทนตำบล' then raise exception 'messaging: team is not hq %',res; end if;
  res:=public.message_flow('Uqa-agent-'||ag,'ส่งข้อความ');
  if res->'reply'->'buttons'->0->>'label' is distinct from 'ตัวแทนตำบลของฉัน' then raise exception 'messaging: tambon agent row is an agent %',res; end if;
  res:=public.directive_flow('Uqa-staff-'||st,'dir|ack|NOPE|'||ta);
  if res->'reply'->>'text' is distinct from 'ไม่พบคำขอนี้' then raise exception 'messaging: team cannot answer for a tambon %',res; end if;
  res:=public.directive_flow('Uqa-agent-'||ag,'dir|ack|NOPE|'||ta);
  if res->'reply'->>'text' is distinct from 'ปุ่มนี้สำหรับตัวแทนของตำบลนั้นเท่านั้น' then raise exception 'messaging: tambon agent row answers for a tambon %',res; end if;
  if coalesce((select value->>'mode' from dhamma.settings where key='access'),'test') <> 'open' then
   if not coalesce((public.dhamma_begin('Uqa-staff-'||st,'counsel','')->>'allowed')::boolean,false) then raise exception 'messaging: dhamma closed to team'; end if;
   if coalesce((public.dhamma_begin('Uqa-agent-'||ag,'counsel','')->>'allowed')::boolean,true) then raise exception 'messaging: dhamma open to tambon agent row'; end if;
  end if;
  checks:=checks+1;

  -- team covers every tambon: staff scope, headcount, dashboard and daily stats count grants
  res:=public.line_staff_scope('Uqa-staff-'||st);
  if not coalesce((res->>'global')::boolean,false) then raise exception 'team covers tambons: team scope %',res; end if;
  if coalesce((public.line_staff_scope('Uqa-agent-'||ag)->>'staff')::boolean,true) then raise exception 'team covers tambons: agent row scope'; end if;
  hc:=public.line_staff_headcount('Uqa-staff-'||st);
  if not coalesce((hc->>'allowed')::boolean,false) or (hc->>'tambon_agent')::int <> 0 or (hc->>'admin')::int < 1 then raise exception 'team covers tambons: headcount %',hc; end if;
  update public.tambons set is_active=true where id=ta;
  insert into auth.sessions(id,user_id) values (sid,team); -- agent_dashboard needs a password session (backoffice_session_valid)
  insert into auth.mfa_amr_claims(session_id,created_at,updated_at,authentication_method,id) values (sid,now(),now(),'password',gen_random_uuid());
  perform set_config('request.jwt.claims',jsonb_build_object('sub',team,'role','authenticated','session_id',sid)::text,true);
  res:=public.agent_dashboard(ta);
  if (res->'counts'->>'pending_members')::int is distinct from 1 or (res->'counts'->>'online_drivers')::int is distinct from 1 then raise exception 'team covers tambons: dashboard %',res->'counts'; end if;
  perform set_config('request.jwt.claims',jsonb_build_object('sub',ow,'role','authenticated')::text,true);
  res:=public.admin_send_drill_order('ride',null,ta);
  if res->>'order_id' is null then raise exception 'team covers tambons: drill order'; end if;
  perform set_config('request.jwt.claims','{}',true);
  select * into td from public.tambon_daily_stats() where tambon_id=ta;
  if td.drivers_total is distinct from 1 or td.drivers_online is distinct from 1 or td.waiting_approval is distinct from 1 then raise exception 'team covers tambons: daily stats %',to_jsonb(td); end if;
  perform public.delivery_overview_core();
  perform public.staff_tambon_detail(ta);
  perform public.line_tambon_open_items(ta);
  perform public.line_shop_query('Uqa-staff-'||st,'QA');
  checks:=checks+1;
  -- answer context ignores tambon agents: run as postgres (INVOKER function; service_role must reach the helpers)
  if not (has_function_privilege('service_role','public.grant_of(uuid,text)','EXECUTE') and has_function_privilege('service_role','public.grant_ok(uuid,text)','EXECUTE') and has_function_privilege('service_role','public.team_member(uuid)','EXECUTE') and has_function_privilege('service_role','public.legacy_role(uuid)','EXECUTE')) then raise exception 'answer context ignores tambon agents: service_role lacks helper execute'; end if;
  res:=public.line_answer_context('Uqa-staff-'||st);
  if res->>'level' is distinct from 'admin' or jsonb_typeof(res->'live_delivery'->'staff'->'people') is distinct from 'array' then raise exception 'answer context ignores tambon agents: team member %',res->'level'; end if;
  res:=public.line_answer_context('Uqa-agent-'||ag);
  if res->>'level' is not null or res->'live_delivery'->'staff' <> 'null'::jsonb then raise exception 'answer context ignores tambon agents: agent row got a level %',res->'level'; end if;
  checks:=checks+1;
 end;

 raise notice 'role_grants: % checks passed',checks;
 perform set_config('role_grants.checks',checks::text,true);
end;
$$;
