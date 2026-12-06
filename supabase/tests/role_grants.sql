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
 -- the backfill makes no owner; 20261206015738_owner_grant adds the one owner confirmed in chat
 if (select count(*) from public.role_grants where kind='owner') > 1
    or exists (select 1 from public.role_grants where kind='owner' and status<>'approved') then raise exception 'backfill counts: owner'; end if;
 if exists (select 1 from public.role_grants gr join public.profiles pf on pf.id=gr.profile_id
             where gr.kind in ('merchant','driver') and pf.suspended_at is not null and gr.status<>'approved') then raise exception 'backfill counts: suspended partner not approved'; end if;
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

  -- links: new host and new paths; 'ขอเปิดตำบลใหม่' keeps the /apply-tambon page until 2B ships /apply
  if public.line_pwa_links('x')->>'home' is distinct from 'https://www.borvornthai.com/delivery' then raise exception 'links: pwa home'; end if;
  s1:=public.line_staff_context('Uqa-staff-'||st);
  if s1::text like '%vercel.app%' or (s1 #- '{links,ขอเปิดตำบลใหม่}')::text like '%/apply-tambon%' then raise exception 'links: old host or path in staff context'; end if;
  if s1->'links'->>'ขอเปิดตำบลใหม่' is distinct from 'https://www.borvornthai.com/apply-tambon' or s1->'links'->>'สมัครร้านค้า/ไรเดอร์' is distinct from 'https://www.borvornthai.com/login' then raise exception 'links: staff context paths'; end if;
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
  -- the team inbox lists a customer's message to their tambon straight away (no forwarded/overdue event needed)
  insert into public.messages(ticket_no,kind,from_profile_id,from_tambon_id,from_role,to_tambon_id,category,body,status,is_test)
   values ('QA-IN-'||st,'in_tambon',ag,ta,'customer',ta,'ask','QA in tambon','sent',true);
  res:=public.message_flow('Uqa-staff-'||st,'กล่องข้อความ');
  if coalesce(res->'reply'->>'text','') not like '%QA-IN-'||st||'%' or (select status from public.messages where ticket_no='QA-IN-'||st) is distinct from 'read' then raise exception 'messaging: team inbox misses in_tambon message %',res; end if;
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

-- Task 5: one signup path, grant requests and decisions, nearby shops for everyone.
do $$
declare
 checks integer:=coalesce(nullif(current_setting('role_grants.checks',true),'')::integer,0);
 cu uuid:=gen_random_uuid(); cu2 uuid:=gen_random_uuid(); cn uuid:=gen_random_uuid(); m1 uuid:=gen_random_uuid();
 nop uuid:=gen_random_uuid(); dv uuid:=gen_random_uuid(); tm uuid:=gen_random_uuid(); tm2 uuid:=gen_random_uuid();
 ow uuid:=gen_random_uuid(); c2 uuid:=gen_random_uuid(); mp uuid:=gen_random_uuid(); mq uuid:=gen_random_uuid();
 oa uuid:=gen_random_uuid(); os uuid:=gen_random_uuid(); ot uuid:=gen_random_uuid(); ons uuid:=gen_random_uuid(); tcu uuid:=gen_random_uuid();
 ta uuid:=gen_random_uuid(); tb uuid:=gen_random_uuid(); sa uuid:=gen_random_uuid(); ss uuid:=gen_random_uuid(); stt uuid:=gen_random_uuid(); sn uuid:=gen_random_uuid();
 li1 text:='Uqa5-'||gen_random_uuid(); lioa text:='U'||replace(gen_random_uuid()::text,'-',''); lidv text:='U'||replace(gen_random_uuid()::text,'-','');
 res jsonb; r public.profiles%rowtype; n integer; el jsonb; gid uuid; gid2 uuid; raised boolean; g public.role_grants%rowtype;
 details jsonb;
begin
 insert into auth.users(id,email,raw_app_meta_data,raw_user_meta_data)
 select x,'qa5-'||x||'@qa.invalid','{}','{}' from unnest(array[cu,cu2,cn,m1,dv,tm,tm2,ow,c2,mp,mq,os,ot,ons,tcu]) x;
 insert into auth.users(id,email,raw_app_meta_data,raw_user_meta_data) values (oa,'qa5-'||oa||'@qa.invalid',jsonb_build_object('line_user_id',lioa),'{}');
 insert into public.tambons(id,name,slug,is_active) values(ta,'QA signup A','qa-signup-a-'||ta,true),(tb,'QA signup B','qa-signup-b-'||tb,true);

 -- profile from line: name falls back to the LINE display name; line_user_id only from app_metadata
 perform set_config('request.jwt.claims',jsonb_build_object('sub',cu,'role','authenticated',
   'app_metadata',jsonb_build_object('line_user_id',li1),'user_metadata',jsonb_build_object('line_display_name','ทดสอบ LINE'))::text,true);
 res:=public.start_customer_profile();
 if res->>'ok' is distinct from 'true' then raise exception 'profile from line: %',res; end if;
 select * into r from public.profiles where id=cu;
 if r.full_name is distinct from 'ทดสอบ LINE' or r.line_user_id is distinct from li1 or r.tambon_id is not null or r.role<>'customer' then raise exception 'profile from line: row'; end if;
 if exists (select 1 from public.role_grants where profile_id=cu) then raise exception 'profile from line: grant created'; end if;
 res:=public.start_customer_profile();
 if res->>'existed' is distinct from 'true' then raise exception 'profile from line: second call %',res; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',cu2,'role','authenticated',
   'user_metadata',jsonb_build_object('line_display_name','ทดสอบ สอง','line_user_id','Uqa5-evil-'||cu2))::text,true);
 res:=public.start_customer_profile();
 if res->>'ok' is distinct from 'true' then raise exception 'profile from line: user_metadata call %',res; end if;
 if (select line_user_id from public.profiles where id=cu2) is not null then raise exception 'profile from line: line id read from user_metadata'; end if;
 checks:=checks+1;

 -- name required, bad phone, line taken, clean phone saved
 perform set_config('request.jwt.claims',jsonb_build_object('sub',cn,'role','authenticated')::text,true);
 if public.start_customer_profile()->>'error' is distinct from 'name_required' then raise exception 'name required: none'; end if;
 if public.start_customer_profile(' a ')->>'error' is distinct from 'name_required' then raise exception 'name required: short'; end if;
 if public.start_customer_profile('QA name','12345')->>'error' is distinct from 'bad_phone' then raise exception 'name required: bad phone'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',cn,'role','authenticated','app_metadata',jsonb_build_object('line_user_id',li1))::text,true);
 if public.start_customer_profile('QA name')->>'error' is distinct from 'line_taken' then raise exception 'name required: line taken'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',cn,'role','authenticated')::text,true);
 res:=public.start_customer_profile('QA name','081-234 5678');
 if res->>'ok' is distinct from 'true' or (select phone from public.profiles where id=cn) is distinct from '66812345678' then raise exception 'name required: ok call %',res; end if;
 checks:=checks+1;

 -- apply merchant needs pin
 insert into public.profiles(id,full_name,is_test) values (m1,'QA applicant',true),(dv,'QA rider applicant',true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',m1,'role','authenticated')::text,true);
 details:=jsonb_build_object('name','QA ร้านใหม่','category','ข้าวแกง','address','ซอย 1','tambon_id',ta);
 if public.apply_for_grant('merchant',details)->>'error' is distinct from 'no_pin' then raise exception 'apply merchant: no pin'; end if;
 if public.apply_for_grant('merchant',details||jsonb_build_object('lat',91,'lng',100))->>'error' is distinct from 'no_pin' then raise exception 'apply merchant: lat range'; end if;
 if public.apply_for_grant('merchant',details||jsonb_build_object('lat','13','lng',100))->>'error' is distinct from 'no_pin' then raise exception 'apply merchant: lat string'; end if;
 if public.apply_for_grant('shop',details)->>'error' is distinct from 'bad_kind' then raise exception 'apply merchant: bad kind'; end if;
 if public.apply_for_grant('merchant',details||jsonb_build_object('lat',13.5,'lng',100.5,'name','x'))->>'error' is distinct from 'bad_name' then raise exception 'apply merchant: bad name'; end if;
 if public.apply_for_grant('merchant',details||jsonb_build_object('lat',13.5,'lng',100.5,'tambon_id',gen_random_uuid()))->>'error' is distinct from 'bad_tambon' then raise exception 'apply merchant: bad tambon'; end if;
 if public.apply_for_grant('merchant',details||jsonb_build_object('lat',13.5,'lng',100.5,'phone','12'))->>'error' is distinct from 'bad_phone' then raise exception 'apply merchant: bad phone'; end if;
 if exists (select 1 from public.merchants where profile_id=m1) or exists (select 1 from public.role_grants where profile_id=m1) then raise exception 'apply merchant: rejected input wrote rows'; end if;
 res:=public.apply_for_grant('merchant',details||jsonb_build_object('lat',13.5,'lng',100.5,'phone','0899990000'));
 if res->>'ok' is distinct from 'true' or res->>'grant_id' is null then raise exception 'apply merchant: ok %',res; end if;
 select * into g from public.role_grants where profile_id=m1 and kind='merchant';
 if g.status<>'pending' or g.id::text<>res->>'grant_id' then raise exception 'apply merchant: grant not pending'; end if;
 if (select lat from public.merchants where profile_id=m1) is distinct from 13.5::float8 then raise exception 'apply merchant: lat'; end if;
 select * into r from public.profiles where id=m1;
 if r.role<>'merchant' or r.approved or r.phone is distinct from '66899990000' then raise exception 'apply merchant: legacy sync or phone'; end if;
 checks:=checks+1;

 -- shop closed until approved: a new shop is written closed; a re-send closes an open one again
 if (select is_open from public.merchants where profile_id=m1) then raise exception 'shop closed until approved: new shop open'; end if;
 update public.merchants set is_open=true where profile_id=m1;
 res:=public.apply_for_grant('merchant',details||jsonb_build_object('lat',13.5,'lng',100.5));
 if res->>'ok' is distinct from 'true' or (select is_open from public.merchants where profile_id=m1) then raise exception 'shop closed until approved: re-send left it open %',res; end if;
 res:=public.apply_for_grant('merchant',details||jsonb_build_object('lat',13.6,'lng',100.5,'name','QA ร้านแก้ชื่อ'));
 if res->>'ok' is distinct from 'true' or (select count(*) from public.merchants where profile_id=m1)<>1
    or (select name from public.merchants where profile_id=m1) is distinct from 'QA ร้านแก้ชื่อ' or (select lat from public.merchants where profile_id=m1) is distinct from 13.6::float8
    then raise exception 'apply merchant: re-send %',res; end if;
 update public.role_grants set status='rejected',reason='ไม่ผ่าน',approved_by=m1,approved_at=now() where profile_id=m1 and kind='merchant';
 res:=public.apply_for_grant('merchant',details||jsonb_build_object('lat',13.6,'lng',100.5));
 select * into g from public.role_grants where profile_id=m1 and kind='merchant';
 if res->>'ok' is distinct from 'true' or g.status<>'pending' or g.reason is not null or g.approved_by is not null or g.approved_at is not null then raise exception 'apply merchant: rejected re-apply %',to_jsonb(g); end if;
 update public.role_grants set status='approved' where profile_id=m1 and kind='merchant';
 if public.apply_for_grant('merchant',details||jsonb_build_object('lat',13.6,'lng',100.5))->>'error' is distinct from 'already_has' then raise exception 'apply merchant: already has'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',nop,'role','authenticated')::text,true);
 if public.apply_for_grant('driver','{}')->>'error' is distinct from 'no_profile' then raise exception 'apply merchant: no profile'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',dv,'role','authenticated')::text,true);
 if public.apply_for_grant('driver',jsonb_build_object('vehicle_type','rocket','tambon_id',ta))->>'error' is distinct from 'bad_vehicle' then raise exception 'apply driver: bad vehicle'; end if;
 if public.apply_for_grant('driver',jsonb_build_object('vehicle_type','motorcycle','plate_number',repeat('9',21),'tambon_id',ta))->>'error' is distinct from 'bad_plate' then raise exception 'apply driver: plate'; end if;
 res:=public.apply_for_grant('driver',jsonb_build_object('vehicle_type','motorcycle','plate_number','กข 1234','tambon_id',ta,'phone','0888880000'));
 if res->>'ok' is distinct from 'true' or (select vehicle_type::text from public.drivers where profile_id=dv) is distinct from 'motorcycle'
    or (select tambon_id from public.profiles where id=dv) is distinct from ta or (select status from public.role_grants where profile_id=dv and kind='driver') is distinct from 'pending'
    or (select phone from public.profiles where id=dv) is distinct from '66888880000' then raise exception 'apply driver: ok %',res; end if;
 update public.profiles set suspended_at=now() where id=dv;
 if public.apply_for_grant('driver',jsonb_build_object('vehicle_type','motorcycle','tambon_id',ta))->>'error' is distinct from 'account_suspended' then raise exception 'apply driver: suspended'; end if;
 update public.profiles set suspended_at=null where id=dv;
 checks:=checks+1;

 -- decide rules
 insert into public.profiles(id,full_name,is_test) values (tm,'QA team',true),(tm2,'QA team 2',true),(ow,'QA owner',true),(c2,'QA plain',false),(mp,'QA nopin',true),(mq,'QA pin',true);
 insert into public.role_grants(profile_id,kind,status) values (tm,'staff','approved'),(tm2,'staff','approved'),(ow,'owner','approved'),(tm,'merchant','pending'),(mp,'merchant','pending'),(mq,'merchant','pending');
 insert into public.merchants(profile_id,tambon_id,name,is_test) values (mp,ta,'QA shop nopin',true);
 insert into public.merchants(profile_id,tambon_id,name,is_test,lat,lng) values (mq,ta,'QA shop pin',true,13.2,100.2);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',tm,'role','authenticated')::text,true);
 select id into gid from public.role_grants where profile_id=tm and kind='merchant';
 if public.decide_grant(gid,'approved')->>'error' is distinct from 'own_grant' then raise exception 'decide rules: own grant'; end if;
 select id into gid from public.role_grants where profile_id=mp and kind='merchant';
 if public.decide_grant(gid,'approved')->>'error' is distinct from 'shop_no_pin' then raise exception 'decide rules: no pin'; end if;
 select id into gid2 from public.role_grants where profile_id=tm2 and kind='staff';
 if public.decide_grant(gid2,'suspended','ทดสอบ')->>'error' is distinct from 'not_allowed' then raise exception 'decide rules: team suspends staff'; end if;
 select id into gid from public.role_grants where profile_id=ow and kind='owner';
 if public.decide_grant(gid,'suspended','ทดสอบ')->>'error' is distinct from 'not_allowed' then raise exception 'decide rules: owner grant'; end if;
 select id into gid from public.role_grants where profile_id=mq and kind='merchant';
 if public.decide_grant(gid,'rejected')->>'error' is distinct from 'reason_required' or public.decide_grant(gid,'rejected','  a ')->>'error' is distinct from 'reason_required' then raise exception 'decide rules: reason required'; end if;
 if public.decide_grant(gid,'suspended','เหตุผลดี')->>'error' is distinct from 'bad_transition' then raise exception 'decide rules: pending to suspended'; end if;
 if public.decide_grant(gen_random_uuid(),'approved')->>'error' is distinct from 'not_found' then raise exception 'decide rules: not found'; end if;
 res:=public.decide_grant(gid,'approved');
 select * into g from public.role_grants where id=gid;
 if res->>'ok' is distinct from 'true' or g.status<>'approved' or g.approved_by is distinct from tm or g.approved_at is null then raise exception 'decide rules: approve %',res; end if;
 if not exists (select 1 from public.admin_actions where actor_id=tm and target_id=mq and action='grant.approved' and note='merchant: ') then raise exception 'decide rules: admin_actions'; end if;
 if public.decide_grant(gid,'rejected','เหตุผลดี')->>'error' is distinct from 'bad_transition' then raise exception 'decide rules: approved to rejected'; end if;
 res:=public.decide_grant(gid,'suspended','  พักชั่วคราว  ');
 if res->>'ok' is distinct from 'true' or (select status from public.role_grants where id=gid)<>'suspended' or (select reason from public.role_grants where id=gid) is distinct from 'พักชั่วคราว' then raise exception 'decide rules: suspend %',res; end if;
 if not exists (select 1 from public.admin_actions where actor_id=tm and target_id=mq and action='grant.suspended' and note='merchant: พักชั่วคราว') then raise exception 'decide rules: audit note not trimmed'; end if;
 res:=public.decide_grant(gid,'approved');
 if res->>'ok' is distinct from 'true' or (select reason from public.role_grants where id=gid) is not null then raise exception 'decide rules: unsuspend %',res; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',c2,'role','authenticated')::text,true);
 if public.decide_grant(gid,'suspended','เหตุผลดี')->>'error' is distinct from 'not_allowed' then raise exception 'decide rules: customer'; end if;
 perform set_config('request.jwt.claims','{}',true);
 if public.decide_grant(gid,'suspended','เหตุผลดี')->>'error' is distinct from 'not_allowed' then raise exception 'decide rules: no login'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',ow,'role','authenticated')::text,true);
 res:=public.decide_grant(gid2,'suspended','ทดสอบ');
 if res->>'ok' is distinct from 'true' or (select status from public.role_grants where id=gid2)<>'suspended' then raise exception 'decide rules: owner suspends staff %',res; end if;
 checks:=checks+1;

 -- customer_shops fixture: sa open+pin, ss suspended owner, stt test shop, sn no pin
 insert into public.profiles(id,full_name,is_test) values (oa,'QA owner a',false),(os,'QA owner s',false),(ot,'QA owner t',true),(ons,'QA owner n',false),(tcu,'QA test customer',true);
 insert into public.role_grants(profile_id,kind,status) values (oa,'merchant','approved'),(os,'merchant','suspended'),(ot,'merchant','approved'),(ons,'merchant','approved');
 insert into public.merchants(id,profile_id,tambon_id,name,is_test,lat,lng) values
  (sa,oa,ta,'QA shop a',false,13.0,100.0),(ss,os,ta,'QA shop s',false,13.0001,100.0),(stt,ot,ta,'QA shop t',true,13.0002,100.0);
 insert into public.merchants(id,profile_id,tambon_id,name,is_test) values (sn,ons,ta,'QA shop n',false);
 perform set_config('request.jwt.claims','{}',true);
 perform set_config('role','anon',true);
 if public.customer_shops(999,100)->>'error' is distinct from 'bad_point' or public.customer_shops(13,null)->>'error' is distinct from 'bad_point'
    or public.customer_shops(null,null)->>'error' is distinct from 'bad_point' or public.customer_shops(13,181)->>'error' is distinct from 'bad_point'
    or public.customer_shops('NaN'::float8,100)->>'error' is distinct from 'bad_point' or public.customer_shops(null,100,'x')->>'error' is distinct from 'bad_point' then
   perform set_config('role','postgres',true); raise exception 'customer_shops: bad point'; end if;
 res:=public.customer_shops(13.0,100.0);
 perform set_config('role','postgres',true);
 select e into el from jsonb_array_elements(res->'shops') e where e->>'id'=sa::text;
 if res->>'ok' is distinct from 'true' or el is null or el->>'distance_km' is null or el->>'fee' is null or (el->>'is_open')<>'true' or (el->>'has_pin')<>'true' then raise exception 'customer_shops: shop a %',res; end if;
 if (select array_agg(k order by k) from jsonb_object_keys(el) k) is distinct from array['category','distance_km','fee','has_pin','id','is_open','name','tambon_id'] then raise exception 'customer_shops: keys %',el; end if;
 if jsonb_path_exists(res,'$.shops[*].lat') or jsonb_path_exists(res,'$.shops[*].lng') or res::text like '%"lat"%' or res::text like '%"lng"%' then raise exception 'customer_shops: lat/lng leaked'; end if;
 if jsonb_path_exists(res,'$.shops[*] ? (@.id == $id)',jsonb_build_object('id',stt::text)) then raise exception 'customer_shops: test shop visible to anon'; end if;
 if jsonb_path_exists(res,'$.shops[*] ? (@.id == $id)',jsonb_build_object('id',ss::text)) then raise exception 'customer_shops: suspended owner visible'; end if;
 if jsonb_path_exists(res,'$.shops[*] ? (@.id == $id)',jsonb_build_object('id',sn::text)) then raise exception 'customer_shops: shop without pin in point mode'; end if;
 perform set_config('role','anon',true);
 res:=public.customer_shops(null,null,'qa-signup-a-'||ta);
 perform set_config('role','postgres',true);
 if not jsonb_path_exists(res,'$.shops[*] ? (@.id == $id)',jsonb_build_object('id',sa::text)) or not jsonb_path_exists(res,'$.shops[*] ? (@.id == $id && @.has_pin == false)',jsonb_build_object('id',sn::text)) then raise exception 'customer_shops: tambon mode %',res; end if;
 if jsonb_path_exists(res,'$.shops[*] ? (@.id == $id)',jsonb_build_object('id',ss::text)) or jsonb_path_exists(res,'$.shops[*] ? (@.id == $id)',jsonb_build_object('id',stt::text)) or res::text like '%"lat"%' then raise exception 'customer_shops: tambon mode leak %',res; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',tcu,'role','authenticated')::text,true);
 perform set_config('role','authenticated',true);
 res:=public.customer_shops(13.0,100.0);
 perform set_config('role','postgres',true);
 if not jsonb_path_exists(res,'$.shops[*] ? (@.id == $id)',jsonb_build_object('id',stt::text)) then raise exception 'customer_shops: test caller misses test shop'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',c2,'role','authenticated')::text,true);
 res:=public.customer_shops(13.0,100.0);
 if jsonb_path_exists(res,'$.shops[*] ? (@.id == $id)',jsonb_build_object('id',stt::text)) then raise exception 'customer_shops: plain customer sees test shop'; end if;
 update public.merchants set is_open=false where id=sa;
 res:=public.customer_shops(13.0,100.0);
 if jsonb_path_exists(res,'$.shops[*] ? (@.id == $id)',jsonb_build_object('id',sa::text)) then raise exception 'customer_shops: closed shop in point mode'; end if;
 res:=public.customer_shops(null,null,'qa-signup-a-'||ta);
 if not jsonb_path_exists(res,'$.shops[*] ? (@.id == $id && @.is_open == false)',jsonb_build_object('id',sa::text)) then raise exception 'customer_shops: closed shop missing in tambon mode'; end if;
 update public.merchants set is_open=true where id=sa;
 checks:=checks+1;

 -- rpc grants
 if has_function_privilege('anon','public.start_customer_profile(text,text)','EXECUTE') or has_function_privilege('anon','public.apply_for_grant(text,jsonb)','EXECUTE')
    or has_function_privilege('anon','public.decide_grant(uuid,text,text)','EXECUTE') then raise exception 'rpc grants: anon can execute an account RPC'; end if;
 if not (has_function_privilege('authenticated','public.start_customer_profile(text,text)','EXECUTE') and has_function_privilege('authenticated','public.apply_for_grant(text,jsonb)','EXECUTE')
    and has_function_privilege('authenticated','public.decide_grant(uuid,text,text)','EXECUTE') and has_function_privilege('authenticated','public.customer_shops(float8,float8,text)','EXECUTE')
    and has_function_privilege('anon','public.customer_shops(float8,float8,text)','EXECUTE')) then raise exception 'rpc grants: missing execute'; end if;
 raised:=false;
 perform set_config('request.jwt.claims','{}',true); perform set_config('role','anon',true);
 begin perform public.apply_for_grant('driver','{}'); exception when insufficient_privilege then raised:=true; end;
 perform set_config('role','postgres',true);
 if not raised then raise exception 'rpc grants: anon ran apply_for_grant'; end if;
 checks:=checks+1;

 -- signup gates gone: any account may register, update its details, pick a tambon
 perform set_config('request.jwt.claims',jsonb_build_object('sub',oa,'role','authenticated')::text,true);
 res:=public.register_line_customer('QA เจ้าของร้าน','0812345678',ta);
 select * into r from public.profiles where id=oa;
 if res->>'ok' is distinct from 'true' or r.tambon_id is not null or r.line_user_id is distinct from lioa or r.role<>'merchant' then raise exception 'signup gates gone: register_line_customer %',res; end if;
 update public.profiles set line_user_id=lidv where id=dv;
 res:=public.line_signup_customer(lidv,'QA ไรเดอร์','0812345678',ta);
 if res->>'ok' is distinct from 'true' or res->>'updated' is distinct from 'true' or (select role::text from public.profiles where id=dv)<>'driver' then raise exception 'signup gates gone: line_signup_customer %',res; end if;
 res:=public.food_flow('set_tambon',lidv,'qa-signup-a-'||ta);
 if res->>'ok' is distinct from 'true' then raise exception 'signup gates gone: food_flow set_tambon %',res; end if;
 checks:=checks+1;

 -- tambon only for plain customers: a person with a driver grant keeps the profile tambon (and is told so), a plain customer's moves
 update public.role_grants set status='approved' where profile_id=dv and kind='driver';
 res:=public.line_signup_customer(lidv,'QA ไรเดอร์','0812345678',tb);
 if res->>'ok' is distinct from 'true' or res->>'tambon_id' is distinct from ta::text or (select tambon_id from public.profiles where id=dv) is distinct from ta then raise exception 'tambon only for plain customers: rider signup %',res; end if;
 res:=public.food_flow('set_tambon',lidv,'qa-signup-b-'||tb);
 if res->>'error' is distinct from 'role_fixed_tambon' or (select tambon_id from public.profiles where id=dv) is distinct from ta then raise exception 'tambon only for plain customers: rider set_tambon %',res; end if;
 res:=public.food_flow('set_tambon',lidv,'qa-signup-a-'||ta);
 if res->>'ok' is distinct from 'true' then raise exception 'tambon only for plain customers: rider set own tambon %',res; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',oa,'role','authenticated')::text,true);
 res:=public.register_line_customer('QA เจ้าของร้าน','0812345678',tb);
 if res->>'ok' is distinct from 'true' or res->>'tambon_id' is not null or (select tambon_id from public.profiles where id=oa) is not null then raise exception 'tambon only for plain customers: merchant register %',res; end if;
 res:=public.food_flow('set_tambon',li1,'qa-signup-b-'||tb);
 if res->>'ok' is distinct from 'true' or (select tambon_id from public.profiles where id=cu) is distinct from tb then raise exception 'tambon only for plain customers: customer set_tambon %',res; end if;
 checks:=checks+1;

 raise notice 'role_grants: % checks passed',checks;
 perform set_config('role_grants.checks',checks::text,true);
end;
$$;
