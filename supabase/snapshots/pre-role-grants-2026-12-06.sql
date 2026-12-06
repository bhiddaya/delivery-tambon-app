-- Rollback snapshot: live definitions of the public functions that the role_grants
-- migrations (supabase/migrations/20261206000100 - 20261206000500) replace.
-- Taken 2026-12-06 from Supabase project kaeoxqiqonwjoqjoiiho with pg_get_functiondef
-- (63 functions, exact live text).
--
-- How to roll back: run this whole file once. It is one transaction (begin below, commit at the end of the file).
--   1. The rollback section restores the two orders policies to their live text (is_approved_driver_in) FIRST:
--      they call rider_sees_job, so dropping it before would fail (or, with cascade, silently drop both policies
--      and hide every order from customers, shops and riders).
--   2. It drops the profiles trigger (left behind, every bot/web write of profiles.role/approved would fail with
--      "relation role_grants does not exist"), then role_grants (its triggers, policy and FKs go with it), then the
--      13 new functions. No cascade anywhere: anything unexpected that depends on them stops the rollback.
--   3. The 63 blocks below put back the live function text (create or replace keeps owners and grants).
-- m1-m5 change no other policy, table, trigger or grant on existing objects (checked 2026-12-06).
-- Not undone: profiles.role/approved keep their mirror values (the old functions read them); merchants/drivers
-- rows written by apply_for_grant stay; a staff grant given with decide_grant after the apply is lost (the old
-- functions read admin_scopes).
-- On a database without the role_grants migrations this file changes nothing.
-- Do NOT run this file unless the role_grants migrations must be undone.

-- ===== rollback section (runs before the function blocks) =====
begin;
set local lock_timeout = '5s';

-- orders policies: exact live text (pg_policies, 2026-12-06)
drop policy if exists orders_select_scoped on public.orders;
create policy orders_select_scoped on public.orders for select to authenticated
using (((customer_id = auth.uid()) OR (driver_id = auth.uid()) OR (EXISTS ( SELECT 1
   FROM merchants m
  WHERE ((m.id = orders.merchant_id) AND (m.profile_id = auth.uid())))) OR ((status = 'pending'::order_status) AND is_approved_driver_in(tambon_id)) OR can_admin_tambon(tambon_id)));
drop policy if exists orders_update_scoped on public.orders;
create policy orders_update_scoped on public.orders for update to authenticated
using (((customer_id = auth.uid()) OR (driver_id = auth.uid()) OR ((driver_id IS NULL) AND (status = 'pending'::order_status) AND is_approved_driver_in(tambon_id)) OR (EXISTS ( SELECT 1
   FROM merchants m
  WHERE ((m.id = orders.merchant_id) AND (m.profile_id = auth.uid())))) OR can_admin_tambon(tambon_id)));

drop trigger if exists trg_profiles_sync_grants on public.profiles;
drop table if exists public.role_grants;
drop function if exists
  public.apply_for_grant(text, jsonb),
  public.customer_shops(float8, float8, text),
  public.decide_grant(uuid, text, text),
  public.grant_of(uuid, text),
  public.grant_ok(uuid, text),
  public.has_grant(text),
  public.legacy_role(uuid),
  public.profiles_sync_grants(),
  public.rider_reaches(uuid, float8, float8, uuid),
  public.rider_sees_job(uuid, uuid, float8, float8),
  public.role_grants_sync_profile(),
  public.start_customer_profile(text, text),
  public.team_member(uuid);
-- ===== end of rollback section; the live function blocks follow, then commit =====

-- >>> admin_assign_order(bigint,uuid)
CREATE OR REPLACE FUNCTION public.admin_assign_order(p_order_id bigint, p_driver_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  o public.orders%rowtype;
  d public.profiles%rowtype;
begin
  select * into o from public.orders where id = p_order_id for update;
  if not found then raise exception 'ไม่พบออเดอร์'; end if;
  if not public.can_admin_tambon(o.tambon_id) then raise exception 'ทำได้เฉพาะตัวแทนของตำบลนี้'; end if;
  if o.status <> 'pending' or o.driver_id is not null then raise exception 'ออเดอร์นี้มีคนรับแล้วหรือไม่อยู่ในสถานะรอคนรับ'; end if;
  select * into d from public.profiles where id = p_driver_id;
  if not found or d.role <> 'driver' or not coalesce(d.approved, false) or d.suspended_at is not null
     or d.tambon_id is distinct from o.tambon_id then
    raise exception 'เลือกได้เฉพาะไรเดอร์ที่อนุมัติแล้วของตำบลนี้';
  end if;

  update public.orders set driver_id = p_driver_id, status = 'accepted' where id = p_order_id;
  insert into public.admin_actions (actor_id, target_id, action, note)
  values (auth.uid(), p_driver_id, 'order.assign', format('มอบออเดอร์ #%s ให้ %s', o.id, d.full_name));
end;
$function$
;
-- <<< admin_assign_order(bigint,uuid)

-- >>> admin_issue_link_code(uuid)
CREATE OR REPLACE FUNCTION public.admin_issue_link_code(p_profile_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  t public.profiles%rowtype;
  v_alpha constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_code text;
  v_bytes bytea;
  i int;
begin
  select * into t from public.profiles where id = p_profile_id;
  if not found then raise exception 'ไม่พบบัญชี'; end if;
  if not (public.can_admin_profile(p_profile_id)
          or coalesce(auth.role(), '') = 'service_role'
          or (auth.uid() is null and session_user = 'postgres')) then
    raise exception 'ทำได้เฉพาะตัวแทนของตำบลนี้';
  end if;
  if t.role not in ('merchant', 'driver') then raise exception 'ออกรหัสได้เฉพาะร้านค้าและไรเดอร์'; end if;
  if t.suspended_at is not null then raise exception 'บัญชีนี้ถูกระงับอยู่'; end if;

  update public.profile_link_codes set revoked_at = now()
   where profile_id = t.id and used_at is null and revoked_at is null;

  loop
    v_bytes := decode(replace(gen_random_uuid()::text, '-', ''), 'hex');
    v_code := '';
    for i in 0..5 loop
      v_code := v_code || substr(v_alpha, (get_byte(v_bytes, i) % length(v_alpha)) + 1, 1);
    end loop;
    exit when not exists (select 1 from public.profile_link_codes where code = v_code);
  end loop;

  insert into public.profile_link_codes (code, profile_id, issued_by) values (v_code, t.id, auth.uid());
  if auth.uid() is not null then
    insert into public.admin_actions (actor_id, target_id, action, note)
    values (auth.uid(), t.id, 'profile.link_code_issue',
            left(format('ออกรหัสผูก LINE ให้ %s (%s)%s', t.full_name, t.role,
                        case when t.line_user_id is not null then ' · บัญชีนี้ผูก LINE อยู่แล้ว จะย้ายไป LINE ใหม่เมื่อใช้รหัส' else '' end), 1000));
  end if;

  return jsonb_build_object('code', v_code, 'profile_id', t.id, 'full_name', t.full_name, 'role', t.role,
                            'expires_at', now() + interval '7 days');
end $function$
;
-- <<< admin_issue_link_code(uuid)

-- >>> admin_push_status()
CREATE OR REPLACE FUNCTION public.admin_push_status()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not public.is_superadmin() then raise exception 'เฉพาะส่วนกลางเท่านั้น' using errcode = '42501'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('group', x.grp, 'label', x.label, 'devices', x.n) order by x.grp, x.label) from (
      select 'merchant' as grp, m.name as label, (select count(*) from public.push_subscriptions s where s.profile_id = p.id) as n
        from public.merchants m join public.profiles p on p.id = m.profile_id
       where not m.is_test and not p.is_test and coalesce(p.approved, false) and p.suspended_at is null
      union all
      select 'driver', p.full_name, (select count(*) from public.push_subscriptions s where s.profile_id = p.id)
        from public.profiles p
       where p.role = 'driver' and not p.is_test and coalesce(p.approved, false) and p.suspended_at is null
      union all
      select 'agent', p.full_name, (select count(*) from public.push_subscriptions s where s.profile_id = p.id)
        from public.profiles p
       where (p.role in ('superadmin', 'admin') or exists (select 1 from public.admin_scopes a where a.profile_id = p.id))
         and not p.is_test and coalesce(p.approved, false) and p.suspended_at is null
    ) x), '[]'::jsonb);
end $function$
;
-- <<< admin_push_status()

-- >>> admin_send_drill_order(text,uuid,uuid)
CREATE OR REPLACE FUNCTION public.admin_send_drill_order(p_kind text DEFAULT 'food'::text, p_merchant_id uuid DEFAULT NULL::uuid, p_tambon_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_customer uuid; v_tambon uuid; v_merchant uuid; v_id bigint;
begin
  if not public.is_superadmin() then raise exception 'เฉพาะส่วนกลางเท่านั้น' using errcode = '42501'; end if;
  if p_kind is null or p_kind not in ('food', 'ride') then raise exception 'ชนิดออเดอร์ซ้อมไม่ถูกต้อง' using errcode = '22023'; end if;
  select id into v_customer from public.profiles
   where role = 'customer' and is_test and approved and suspended_at is null order by created_at limit 1;
  if v_customer is null then raise exception 'ไม่มีบัญชีลูกค้าทดสอบ' using errcode = '22023'; end if;
  if p_kind = 'food' then
    select m.id, m.tambon_id into v_merchant, v_tambon from public.merchants m where m.id = p_merchant_id and not m.is_test;
    if v_merchant is null then raise exception 'ไม่พบร้านจริงนี้' using errcode = '22023'; end if;
  else
    select t.id into v_tambon from public.tambons t where t.id = p_tambon_id;
    if v_tambon is null then raise exception 'ไม่พบตำบลนี้' using errcode = '22023'; end if;
  end if;
  insert into public.orders (type, status, tambon_id, customer_id, merchant_id, pickup, dropoff, note, is_test, is_drill, customer_paid_at)
  values (p_kind::public.order_type, 'pending', v_tambon, v_customer, v_merchant, 'ออเดอร์ซ้อม', 'ออเดอร์ซ้อม — ไม่ต้องทำจริง',
          'ซ้อมเสียงแจ้งเตือน ไม่ต้องเตรียมของหรือส่งจริง', true, true, case when p_kind = 'food' then now() end)
  returning id into v_id;
  if p_kind = 'food' then
    insert into public.order_items (order_id, name, qty, price) values (v_id, 'ออเดอร์ซ้อม (ไม่ต้องทำจริง)', 1, 0);
  end if;
  return jsonb_build_object('order_id', v_id);
end $function$
;
-- <<< admin_send_drill_order(text,uuid,uuid)

-- >>> admin_send_sound_test()
CREATE OR REPLACE FUNCTION public.admin_send_sound_test()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'vault', 'extensions', 'pg_temp'
AS $function$
declare v_secret text; v_devices jsonb;
begin
  if not public.is_superadmin() then raise exception 'เฉพาะส่วนกลางเท่านั้น' using errcode = '42501'; end if;
  if exists (select 1 from public.push_broadcast_log where created_at > now() - interval '1 minute') then
    raise exception 'ส่งสัญญาณได้ทุก 1 นาที รอสักครู่' using errcode = '54000';
  end if;
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'notify_secret' limit 1;
  if v_secret is null then raise exception 'ระบบแจ้งเตือนยังไม่พร้อม' using errcode = '55000'; end if;
  select coalesce(jsonb_object_agg(kind, n), '{}'::jsonb) into v_devices from (
    select s.kind, count(*) as n from public.push_subscriptions s join public.profiles p on p.id = s.profile_id
     where coalesce(p.approved, false) and p.suspended_at is null group by s.kind) x;
  insert into public.push_broadcast_log (created_by) values (auth.uid());
  perform net.http_post(url := 'https://kaeoxqiqonwjoqjoiiho.supabase.co/functions/v1/push-notify',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-notify-secret', v_secret),
    body := jsonb_build_object('action', 'broadcast'), timeout_milliseconds := 20000);
  return jsonb_build_object('ok', true, 'devices', v_devices);
end $function$
;
-- <<< admin_send_sound_test()

-- >>> admin_set_suspended(uuid,boolean,text)
CREATE OR REPLACE FUNCTION public.admin_set_suspended(p_profile_id uuid, p_suspend boolean, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  t public.profiles%rowtype;
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  select * into t from public.profiles where id = p_profile_id for update;
  if not found then raise exception 'ไม่พบบัญชี'; end if;
  if not public.can_admin_tambon(t.tambon_id) then raise exception 'ทำได้เฉพาะตัวแทนของตำบลนี้'; end if;
  if t.id = auth.uid() then raise exception 'ระงับบัญชีตัวเองไม่ได้'; end if;
  if t.role not in ('driver', 'merchant') then raise exception 'ระงับได้เฉพาะร้านค้าและไรเดอร์'; end if;
  if exists (select 1 from public.admin_scopes s where s.profile_id = t.id) and not public.is_superadmin() then
    raise exception 'บัญชีนี้เป็นตัวแทนตำบล ต้องให้ส่วนกลางจัดการ';
  end if;

  if p_suspend then
    if t.suspended_at is not null then raise exception 'บัญชีนี้ถูกระงับอยู่แล้ว'; end if;
    if char_length(v_reason) < 5 then raise exception 'กรุณาระบุเหตุผลอย่างน้อย 5 ตัวอักษร'; end if;
    update public.profiles
       set approved = false, suspended_at = now(), suspended_reason = left(v_reason, 300), suspended_by = auth.uid()
     where id = t.id;
    update public.drivers set is_online = false where profile_id = t.id;
    update public.merchants set is_open = false where profile_id = t.id;
    insert into public.admin_actions (actor_id, target_id, action, note)
    values (auth.uid(), t.id, 'profile.suspend', left(format('ระงับ %s (%s) เหตุผล: %s', t.full_name, t.role, v_reason), 1000));
  else
    if t.suspended_at is null then raise exception 'บัญชีนี้ไม่ได้ถูกระงับ'; end if;
    update public.profiles
       set approved = true, suspended_at = null, suspended_reason = null, suspended_by = null
     where id = t.id;
    insert into public.admin_actions (actor_id, target_id, action, note)
    values (auth.uid(), t.id, 'profile.restore',
            left(format('คืนสิทธิ์ %s (%s)%s', t.full_name, t.role,
                        case when v_reason <> '' then ' หมายเหตุ: ' || v_reason else '' end), 1000));
  end if;
end;
$function$
;
-- <<< admin_set_suspended(uuid,boolean,text)

-- >>> admin_stats_snapshot()
CREATE OR REPLACE FUNCTION public.admin_stats_snapshot()
 RETURNS jsonb
 LANGUAGE sql
 STABLE
AS $function$
  select jsonb_build_object(
    'generated_at', now(),
    'orders_total', (select count(*) from public.orders where not is_test),
    'orders_today', (select count(*) from public.orders where not is_test and created_at >= date_trunc('day', now())),
    'orders_by_status', (select coalesce(jsonb_object_agg(status, cnt), '{}'::jsonb) from (select status, count(*) cnt from public.orders where not is_test group by status) s),
    'orders_by_type', (select coalesce(jsonb_object_agg(type, cnt), '{}'::jsonb) from (select type, count(*) cnt from public.orders where not is_test group by type) t),
    'merchants_total', (select count(*) from public.merchants where not is_test),
    'merchants_pending_approval', (select count(*) from public.profiles where role = 'merchant' and approved = false and not is_test),
    'drivers_total', (select count(*) from public.drivers d where not exists (select 1 from public.profiles p where p.id = d.profile_id and p.is_test)),
    'drivers_pending_approval', (select count(*) from public.profiles where role = 'driver' and approved = false and not is_test),
    'drivers_online_now', (select count(*) from public.drivers d where d.is_online = true and not exists (select 1 from public.profiles p where p.id = d.profile_id and p.is_test)),
    'job_seekers_total', (select count(*) from public.job_seekers),
    'profiles_by_role', (select coalesce(jsonb_object_agg(role, cnt), '{}'::jsonb) from (select role, count(*) cnt from public.profiles where not is_test group by role) p),
    'places_total', (select count(*) from public.places),
    'recent_orders', (
      select coalesce(jsonb_agg(o), '[]'::jsonb) from (
        select id, type, status, price, created_at from public.orders where not is_test order by created_at desc limit 5
      ) o
    ),
    -- นโยบาย D28 ข้อ 4: ข้อมูลทดสอบแสดงแยก ไม่ปนในตัวเลขข้างบน
    'test_data', jsonb_build_object(
      'orders', (select count(*) from public.orders where is_test),
      'profiles', (select count(*) from public.profiles where is_test),
      'merchants', (select count(*) from public.merchants where is_test))
  );
$function$
;
-- <<< admin_stats_snapshot()

-- >>> agent_dashboard_access(uuid)
CREATE OR REPLACE FUNCTION public.agent_dashboard_access(p_tambon_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select auth.uid() is not null
   and coalesce(public.can_admin_tambon(p_tambon_id),false)
   and exists(select 1 from public.profiles p where p.id=auth.uid() and p.approved and p.suspended_at is null)
   and public.backoffice_session_valid() is true;
$function$
;
-- <<< agent_dashboard_access(uuid)

-- >>> agent_dashboard(uuid,text,integer)
CREATE OR REPLACE FUNCTION public.agent_dashboard(p_tambon_id uuid, p_status text DEFAULT 'open'::text, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare result jsonb; day_start timestamptz:=date_trunc('day',now() at time zone 'Asia/Bangkok') at time zone 'Asia/Bangkok';
begin
 if not public.agent_dashboard_access(p_tambon_id) then raise exception 'พื้นที่นี้ไม่มีสิทธิ์ กรุณาเข้าสู่ระบบด้วยรหัสผ่าน' using errcode='42501'; end if;
 if p_status not in ('open','todo','doing','waiting','done') or p_status is null or p_offset is null or p_offset<0 or p_offset>1000000 then raise exception 'ตัวกรองไม่ถูกต้อง' using errcode='22023'; end if;
 select jsonb_build_object(
   'area',jsonb_build_object('id',t.id,'name',t.name,'slug',t.slug,'intake_blocked',t.intake_blocked),
   'counts',jsonb_build_object(
     'today_orders',(select count(*) from public.orders where tambon_id=t.id and not is_test and created_at>=day_start),
     'active_orders',(select count(*) from public.orders where tambon_id=t.id and not is_test and status in ('pending','accepted','in_progress')),
     'delivered_today',(select count(*) from public.orders where tambon_id=t.id and not is_test and status='delivered' and delivered_at>=day_start),
     'awaiting_payment',(select count(*) from public.orders where tambon_id=t.id and not is_test and status not in ('delivered','cancelled') and payment_method<>'เงินสดปลายทาง' and customer_paid_at is null),
     'pending_payouts',(select count(*) from public.settlements where tambon_id=t.id and paid_out_at is null),
     'payout_amount',(select coalesce(sum(amount),0) from public.settlements where tambon_id=t.id and paid_out_at is null),
     'shops',(select count(*) from public.merchants where tambon_id=t.id and not is_test),
     'open_shops',(select count(*) from public.merchants m where m.tambon_id=t.id and not m.is_test and public.shop_is_open(m.id)),
     'online_drivers',(select count(*) from public.profiles p join public.drivers d on d.profile_id=p.id where p.tambon_id=t.id and not p.is_test and p.approved and p.suspended_at is null and d.is_online),
     'pending_members',(select count(*) from public.profiles p where p.tambon_id=t.id and not p.is_test and not p.approved and p.role in ('driver','merchant')),
     'open_messages',(select count(*) from public.messages m where not m.is_test and (m.to_tambon_id=t.id or m.from_tambon_id=t.id) and m.status not in ('closed','resolved'))),
   'tasks',coalesce((select jsonb_agg(to_jsonb(w) order by w.updated_at desc) from (select * from public.agent_work_items where tambon_id=t.id and (case when p_status='open' then status<>'done' else status=p_status end) order by updated_at desc,id limit 100 offset p_offset) w),'[]'::jsonb),
   'task_counts',(select jsonb_build_object('todo',count(*) filter(where status='todo'),'doing',count(*) filter(where status='doing'),'waiting',count(*) filter(where status='waiting'),'done',count(*) filter(where status='done')) from public.agent_work_items where tambon_id=t.id),
   'events',coalesce((select jsonb_agg(to_jsonb(e) order by e.created_at desc) from (select id,task_id,action,status,note,created_at from public.agent_work_events where tambon_id=t.id order by created_at desc limit 50) e),'[]'::jsonb),
   'orders',coalesce((select jsonb_agg(to_jsonb(o) order by o.created_at) from (select id,type,status,customer_paid_at is not null as paid,payment_method<>'เงินสดปลายทาง' as needs_payment,merchant_accepted_at is not null as shop_accepted,food_ready_at is not null as food_ready,driver_id is not null as driver_assigned,is_drill,created_at from public.orders where tambon_id=t.id and (not is_test or is_drill) and status in ('pending','accepted','in_progress') order by created_at limit 20) o),'[]'::jsonb)
 ) into result from public.tambons t where t.id=p_tambon_id;
 return result;
end;
$function$
;
-- <<< agent_dashboard(uuid,text,integer)

-- >>> ai_is_admin_profile(uuid)
CREATE OR REPLACE FUNCTION public.ai_is_admin_profile(p_profile uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.profiles p
                  where p.id = p_profile and coalesce(p.approved, false) and p.role in ('admin', 'superadmin'))
      or exists (select 1 from public.admin_scopes s where s.profile_id = p_profile);
$function$
;
-- <<< ai_is_admin_profile(uuid)

-- >>> can_admin_tambon(uuid)
CREATE OR REPLACE FUNCTION public.can_admin_tambon(t uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select public.has_national_scope()
      or (t is not null and (
            exists (select 1 from public.profiles p
                     where p.id = auth.uid() and p.role = 'admin'
                       and coalesce(p.approved, false) and p.tambon_id = t)
         or exists (select 1 from public.admin_scopes s
                     where s.profile_id = auth.uid() and s.tambon_id = t)));
$function$
;
-- <<< can_admin_tambon(uuid)

-- >>> cashbook_can_access(text,uuid)
CREATE OR REPLACE FUNCTION public.cashbook_can_access(p_scope text, p_owner uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
 select exists(select 1 from public.profiles where id=auth.uid() and suspended_at is null
 and ((p_scope='personal' and p_owner=auth.uid()) or (p_scope='delivery' and role='superadmin' and public.backoffice_session_valid())));
$function$
;
-- <<< cashbook_can_access(text,uuid)

-- >>> customer_food_review(uuid,jsonb,jsonb,text)
CREATE OR REPLACE FUNCTION public.customer_food_review(p_merchant_id uuid, p_items jsonb, p_point jsonb DEFAULT NULL::jsonb, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare p public.profiles%rowtype; m public.merchants%rowtype; i jsonb; normalized jsonb:='[]'; point jsonb; r jsonb;
begin
  select * into p from public.profiles where id=auth.uid();
  if p.id is null or p.line_user_id is null then return jsonb_build_object('ok',false,'error','line_login_required'); end if;
  if p.suspended_at is not null then return jsonb_build_object('ok',false,'error','account_suspended'); end if;
  if nullif(btrim(p.phone),'') is null or length(btrim(coalesce(p.full_name,'')))<2 then return jsonb_build_object('ok',false,'error','registration_required'); end if;
  select mm.* into m from public.merchants mm join public.profiles owner on owner.id=mm.profile_id
    where mm.id=p_merchant_id and owner.approved and owner.suspended_at is null and (mm.is_test=p.is_test or (mm.is_test and p.llp_tester));
  if not found or not public.shop_open_at(m.is_open,m.hours_enabled,m.opening_hours) then return jsonb_build_object('ok',false,'error','shop_closed'); end if;
  if jsonb_typeof(p_items) is distinct from 'array' then return jsonb_build_object('ok',false,'error','bad_items'); end if;
  if jsonb_array_length(p_items) not between 1 and 50 then return jsonb_build_object('ok',false,'error','bad_items'); end if;
  for i in select value from jsonb_array_elements(p_items) loop
    if coalesce(i->>'id','') !~ '^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$' or coalesce(i->>'qty','') !~ '^[0-9]{1,2}$'
      or (i->>'qty')::int not between 1 and 99 then return jsonb_build_object('ok',false,'error','bad_items'); end if;
    if exists(select 1 from jsonb_array_elements(normalized) x where x->>'id'=lower(i->>'id')) then
      return jsonb_build_object('ok',false,'error','bad_items'); end if;
    if not exists(select 1 from public.menu_items mi where mi.id=(i->>'id')::uuid and mi.merchant_id=m.id
      and mi.is_available and not coalesce(mi.is_hidden,false)) then return jsonb_build_object('ok',false,'error','item_unavailable'); end if;
    normalized:=normalized||jsonb_build_array(jsonb_build_object('id',lower(i->>'id'),'qty',(i->>'qty')::int));
  end loop;
  if p_point is not null then
    begin
      if not ((p_point->>'lat')::float8 between -90 and 90) or not ((p_point->>'lng')::float8 between -180 and 180)
        or p_point->>'lat' is null or p_point->>'lng' is null then return jsonb_build_object('ok',false,'error','bad_point'); end if;
      point:=jsonb_build_object('lat',(p_point->>'lat')::float8,'lng',(p_point->>'lng')::float8,
        'label',left(coalesce(nullif(btrim(p_point->>'label'),''),'จุดส่งที่เลือก'),500),'source','shared_location');
    exception when others then return jsonb_build_object('ok',false,'error','bad_point'); end;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('food-chat:'||p.line_user_id,0));
  if p.role='customer' and p.tambon_id is distinct from m.tambon_id then update public.profiles set tambon_id=m.tambon_id where id=p.id; end if;
  insert into public.carts(line_user_id,merchant_id,items,delivery_point,awaiting_location,customer_note)
    values(p.line_user_id,m.id,normalized,point,false,left(p_note,300))
    on conflict(line_user_id) do update set merchant_id=excluded.merchant_id,items=excluded.items,
      delivery_point=coalesce(excluded.delivery_point,carts.delivery_point),awaiting_location=false,
      checkout_quote=null,customer_note=excluded.customer_note,updated_at=now();
  r:=public.food_chat_flow('review',p.line_user_id);
  return r;
end $function$
;
-- <<< customer_food_review(uuid,jsonb,jsonb,text)

-- >>> delivery_catalog()
CREATE OR REPLACE FUNCTION public.delivery_catalog()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select jsonb_build_object(
    'shops', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', m.id, 'name', m.name, 'tambon', t.name, 'category', m.category,
        'is_open', m.is_open, 'hours_enabled', coalesce(m.hours_enabled, false), 'updated_at', m.updated_at,
        'menu', coalesce((
          select jsonb_agg(jsonb_build_object(
            'name', mi.name, 'price', mi.price, 'photo_url', mi.photo_url, 'description', mi.description,
            'is_available', mi.is_available, 'is_hidden', coalesce(mi.is_hidden, false))
            order by coalesce(mi.is_hidden, false), mi.name)
          from public.menu_items mi where mi.merchant_id = m.id), '[]'::jsonb),
        'pending_items', coalesce((
          select jsonb_agg(jsonb_build_object('name', pm.name, 'price', pm.price, 'created_at', pm.created_at)
            order by pm.created_at)
          from public.pending_menu_items pm where pm.merchant_id = m.id), '[]'::jsonb)
      ) order by t.name, m.name)
      from public.merchants m
      left join public.tambons t on t.id = m.tambon_id
     where not coalesce(m.is_test, false)), '[]'::jsonb),
    'drivers', coalesce((
      select jsonb_agg(jsonb_build_object(
        'name', p.full_name, 'tambon', t.name, 'approved', coalesce(p.approved, false),
        'suspended', p.suspended_at is not null,
        'is_online', coalesce(d.is_online, false), 'vehicle_type', d.vehicle_type, 'last_active_at', d.updated_at,
        'jobs_7d', (select count(*) from public.orders o where o.driver_id = p.id and not coalesce(o.is_test, false)
                     and o.created_at > now() - interval '7 days'),
        'delivered_7d', (select count(*) from public.orders o where o.driver_id = p.id and not coalesce(o.is_test, false)
                     and o.status = 'delivered' and o.created_at > now() - interval '7 days'))
        order by t.name, p.full_name)
      from public.profiles p
      left join public.drivers d on d.profile_id = p.id
      left join public.tambons t on t.id = p.tambon_id
     where p.role = 'driver' and not coalesce(p.is_test, false)), '[]'::jsonb)
  );
$function$
;
-- <<< delivery_catalog()

-- >>> delivery_command_execute(text,text)
CREATE OR REPLACE FUNCTION public.delivery_command_execute(p_ticket text, p_signature text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare t jsonb; p jsonb; v_id uuid; v_order public.orders%rowtype;
  v_old private.delivery_command_receipts%rowtype; v_receipt jsonb;
begin
  if auth.uid() is null then
    raise exception 'Delivery login required' using errcode='42501';
  end if;
  if p_ticket is null or octet_length(p_ticket)>8000 or p_signature is null
     or p_signature is distinct from private.d25_sign('approval',p_ticket) then
    raise exception 'invalid approval signature' using errcode='42501';
  end if;
  t := p_ticket::jsonb; p := t->'payload';
  if t->>'issuer' is distinct from 'hermes-d25-v1' or t->>'audience' is distinct from 'delivery-d25-v1'
     or t->>'approved_by' is null or (t->>'expires_at')::bigint is null
     or (t->>'expires_at')::bigint < extract(epoch from clock_timestamp())
     or (t->>'expires_at')::bigint > extract(epoch from clock_timestamp() + interval '6 minutes')
     or p->>'project_id' is distinct from '4ecec344-ba76-48f3-89c1-b7cb230702d6'
     or (p->>'delivery_actor')::uuid is distinct from auth.uid()
     or p->>'action' is null or p->>'action' not in ('order.assign','order.cancel')
     or (p->>'order_id')::bigint is null or (p->>'order_id')::bigint <= 0
     or p->>'reason' is null or length(btrim(p->>'reason')) not between 5 and 500
     or (p->>'action'='order.assign') <> (p->>'driver_id' is not null) then
    raise exception 'invalid approval ticket' using errcode='42501';
  end if;
  v_id := (p->>'command_id')::uuid;
  if v_id is null then raise exception 'command ID required' using errcode='22023'; end if;
  -- Serialize duplicate commands before checking the durable receipt. UUID hash
  -- collisions only serialize unrelated calls; correctness comes from the PK.
  perform pg_advisory_xact_lock(hashtextextended(v_id::text,0));
  select * into v_order from public.orders where id=(p->>'order_id')::bigint for update;
  if not found then raise exception 'order not found' using errcode='P0002'; end if;
  if not exists(select 1 from public.profiles where id=auth.uid()
                and approved and suspended_at is null)
     or not public.can_admin_tambon(v_order.tambon_id) then
    raise exception 'wrong tambon' using errcode='42501';
  end if;
  select * into v_old from private.delivery_command_receipts where command_id=v_id;
  if found then
    if v_old.payload is distinct from p then raise exception 'command payload changed' using errcode='55000'; end if;
    return jsonb_build_object('body',v_old.receipt::text,'signature',private.d25_sign('receipt',v_old.receipt::text));
  end if;
  if p->>'action'='order.assign' then
    perform public.admin_assign_order(v_order.id,(p->>'driver_id')::uuid);
  else
    perform public.admin_cancel_order(v_order.id,p->>'reason');
  end if;
  v_receipt := jsonb_build_object('issuer','delivery-d25-v1','payload',p,
      'status','completed','completed_at',now());
  insert into private.delivery_command_receipts(command_id,payload,receipt) values(v_id,p,v_receipt);
  insert into public.admin_actions(actor_id,target_id,action,note)
  values(auth.uid(),auth.uid(),'command.execute',
      'Hermes command ' || v_id::text || ' ' || (p->>'action') || ' #' || v_order.id);
  return jsonb_build_object('body',v_receipt::text,'signature',private.d25_sign('receipt',v_receipt::text));
end $function$
;
-- <<< delivery_command_execute(text,text)

-- >>> delivery_overview_core()
CREATE OR REPLACE FUNCTION public.delivery_overview_core()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  with real_profiles as (
    select * from public.profiles where not coalesce(is_test, false)
  ),
  real_merchants as (
    select m.*, p.line_user_id is not null as has_line, (nullif(btrim(coalesce(p.promptpay_id, '')), '') is not null or p.payment_qr_path is not null) as has_payout,
           (select count(*) from public.menu_items mi
             where mi.merchant_id = m.id and not coalesce(mi.is_hidden, false)) as menu_count
      from public.merchants m
      left join public.profiles p on p.id = m.profile_id
     where not coalesce(m.is_test, false)
  ),
  real_drivers as (
    select p.id, p.tambon_id, p.full_name, coalesce(p.approved, false) as approved,
           p.line_user_id is not null as has_line,
           coalesce(d.is_online, false) as is_online, d.vehicle_type, (nullif(btrim(coalesce(p.promptpay_id, '')), '') is not null or p.payment_qr_path is not null) as has_payout
      from real_profiles p
      left join public.drivers d on d.profile_id = p.id
     where p.role = 'driver'
  ),
  -- "วันนี้" ตามเวลาไทย เหมือน tambon_daily_stats
  bkk_day as (
    select (date_trunc('day', (now() at time zone 'Asia/Bangkok')) at time zone 'Asia/Bangkok') as ts
  ),
  tambon_admins as (
    select p.tambon_id, p.id, p.full_name from real_profiles p
     where p.role = 'admin' and coalesce(p.approved, false) and p.tambon_id is not null
    union
    select s.tambon_id, p.id, p.full_name from public.admin_scopes s
      join real_profiles p on p.id = s.profile_id
  )
  select jsonb_build_object(
    'generated_at', now(),
    'db_size_bytes', pg_catalog.pg_database_size(pg_catalog.current_database()),
    'superadmins', (select count(*) from real_profiles where role = 'superadmin'),
    'tambons', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', t.id, 'name', t.name, 'district', t.district, 'province', t.province,
        'slug', t.slug, 'is_active', t.is_active,
        'customers', (select jsonb_build_object(
            'total', count(*), 'with_line', count(*) filter (where line_user_id is not null))
          from real_profiles where role = 'customer' and tambon_id = t.id),
        'merchants', (select jsonb_build_object(
            'total', count(*),
            'open', count(*) filter (where is_open),
            'with_line', count(*) filter (where has_line),
            'with_gps', count(*) filter (where lat is not null and lng is not null),
            'with_menu', count(*) filter (where menu_count > 0), 'with_payout', count(*) filter (where has_payout),
            'list', coalesce(jsonb_agg(jsonb_build_object(
                'name', name, 'is_open', is_open, 'has_line', has_line,
                'has_gps', lat is not null and lng is not null, 'menu_count', menu_count, 'has_payout', has_payout)
              order by name), '[]'::jsonb))
          from real_merchants where tambon_id = t.id),
        'drivers', (select jsonb_build_object(
            'total', count(*),
            'approved', count(*) filter (where approved),
            'with_line', count(*) filter (where has_line),
            'online', count(*) filter (where is_online), 'with_payout', count(*) filter (where has_payout),
            'list', coalesce(jsonb_agg(jsonb_build_object(
                'name', full_name, 'approved', approved, 'has_line', has_line,
                'is_online', is_online, 'vehicle_type', vehicle_type, 'has_payout', has_payout)
              order by full_name), '[]'::jsonb))
          from real_drivers where tambon_id = t.id),
        'admins', (select jsonb_build_object(
            'total', count(distinct id),
            'list', coalesce(jsonb_agg(distinct jsonb_build_object('name', full_name)), '[]'::jsonb))
          from tambon_admins where tambon_id = t.id),
        'web_applications_pending', (select count(*) from public.web_applications w
                                      where w.tambon_id = t.id and w.status = 'pending'),
        'orders_7d', (select count(*) from public.orders o
                       where o.tambon_id = t.id and not coalesce(o.is_test, false)
                         and o.created_at > now() - interval '7 days'),
        'money', jsonb_build_object(
          'has_promptpay', t.settlement_promptpay_id is not null,
          'intake_blocked', coalesce(t.intake_blocked, false),
          'slips', (select jsonb_build_object(
              'pending', count(*) filter (where o.slip_submitted_at is not null
                                            and o.customer_paid_at is null and o.payment_rejected_at is null),
              'pending_over_12h', count(*) filter (where o.slip_submitted_at is not null
                                            and o.customer_paid_at is null and o.payment_rejected_at is null
                                            and o.slip_submitted_at < now() - interval '12 hours'),
              'rejected_waiting', count(*) filter (where o.payment_rejected_at is not null and o.customer_paid_at is null),
              'awaiting_slip', count(*) filter (where o.status = 'delivered' and o.payment_method = 'พร้อมเพย์'
                                            and o.slip_submitted_at is null and o.customer_paid_at is null),
              'verified_today', count(*) filter (where o.customer_paid_at >= (select ts from bkk_day)),
              'verified_today_amount', coalesce(sum(public.order_customer_total(o))
                                         filter (where o.customer_paid_at >= (select ts from bkk_day)), 0),
              'verified_7d', count(*) filter (where o.customer_paid_at > now() - interval '7 days'),
              'verified_7d_amount', coalesce(sum(public.order_customer_total(o))
                                      filter (where o.customer_paid_at > now() - interval '7 days'), 0))
            from public.orders o
           where o.tambon_id = t.id and not coalesce(o.is_test, false)),
          'payouts', (select jsonb_build_object(
              'owed', count(*) filter (where s.paid_out_at is null),
              'owed_amount', coalesce(sum(s.amount) filter (where s.paid_out_at is null), 0),
              'overdue', count(*) filter (where s.paid_out_at is null and s.due_at < now()),
              'overdue_amount', coalesce(sum(s.amount) filter (where s.paid_out_at is null and s.due_at < now()), 0),
              'awaiting_confirm', count(*) filter (where s.paid_out_at is not null and s.confirmed_at is null),
              'awaiting_confirm_amount', coalesce(sum(s.amount)
                                           filter (where s.paid_out_at is not null and s.confirmed_at is null), 0),
              'confirmed_7d_amount', coalesce(sum(s.amount) filter (where s.confirmed_at > now() - interval '7 days'), 0))
            from public.settlements s
           where s.tambon_id = t.id))
      ) order by t.name)
      from public.tambons t), '[]'::jsonb),
    'tambon_applications_pending', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', a.id, 'tambon_name', a.tambon_name, 'district', a.district, 'province', a.province,
        'applicant_name', a.applicant_name, 'merchant_count', a.merchant_count,
        'driver_count', a.driver_count, 'created_at', a.created_at) order by a.created_at)
      from public.tambon_applications a where a.status = 'pending'), '[]'::jsonb)
  );
$function$
;
-- <<< delivery_overview_core()

-- >>> dhamma_begin(text,text,text)
CREATE OR REPLACE FUNCTION public.dhamma_begin(p_user text, p_cmd text, p_text text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'dhamma'
AS $function$
declare
  acc jsonb := (select value from dhamma.settings where key = 'access');
  allowed boolean;
  st dhamma.user_state;
  t text := btrim(coalesce(p_text, ''));
  intro boolean := false;
  v_len int;
begin
  allowed := coalesce(acc->>'mode', 'test') = 'open'
          or exists (select 1 from public.profiles p
                     where p.line_user_id = p_user
                       and ((p.role = 'admin' and coalesce(p.approved, false))
                            or exists (select 1 from public.admin_scopes a where a.profile_id = p.id)))
          or exists (select 1 from public.staff_line_accounts s
                     where s.line_user_id = p_user and s.level::text = coalesce(acc->>'allowed_staff_level', 'superadmin'));
  -- answer-length chips: postback dhamma=len:<chars>; also keeps the dhamma session open for the next question
  if p_cmd like 'len:%' then
    if not allowed then
      return jsonb_build_object('handled', true, 'allowed', false, 'reply', acc->>'blocked_reply');
    end if;
    v_len := case when substring(p_cmd from 5) in ('500', '1000', '3000', '6000', '12000') then substring(p_cmd from 5)::int else 3000 end;
    if (select mode from dhamma.user_state where line_user_id = p_user) = 'counsel' then
      insert into dhamma.user_prefs (line_user_id, length_pref, counsel_length) values (p_user, null, v_len)
        on conflict (line_user_id) do update set counsel_length = excluded.counsel_length, updated_at = now();
    else
      insert into dhamma.user_prefs (line_user_id, length_pref) values (p_user, v_len)
        on conflict (line_user_id) do update set length_pref = excluded.length_pref, updated_at = now();
    end if;
    insert into dhamma.user_state (line_user_id, mode)
      values (p_user, coalesce((select mode from dhamma.user_state where line_user_id = p_user), 'buddhayana'))
      on conflict (line_user_id) do update set updated_at = now();
    return jsonb_build_object('handled', true, 'allowed', true, 'mode', (select mode from dhamma.user_state where line_user_id = p_user), 'length_pref', v_len,
      'reply', 'ตั้งความยาวคำตอบประมาณ ' || translate(to_char(v_len, 'FM99,999'), '0123456789', '๐๑๒๓๔๕๖๗๘๙') || ' ตัวอักษรแล้วครับ พิมพ์คำถามได้เลย');
  end if;
  if p_cmd in ('counsel', 'learn', 'buddhayana') then
    if not allowed then
      return jsonb_build_object('handled', true, 'allowed', false, 'reply', acc->>'blocked_reply');
    end if;
    insert into dhamma.user_state (line_user_id, mode) values (p_user, p_cmd)
      on conflict (line_user_id) do update set mode = excluded.mode, updated_at = now();
    if p_cmd = 'counsel' then
      update dhamma.user_prefs set counsel_length = null where line_user_id = p_user;
    end if;
    intro := true;
  else
    select * into st from dhamma.user_state where line_user_id = p_user
      and updated_at > '1970-01-01T00:00:00Z'::timestamptz;
    if st.line_user_id is null or not allowed then
      return jsonb_build_object('handled', false);
    end if;
    if t in ('ออก', 'จบ', 'ออกจากโหมด', 'กลับเมนูหลัก') then
      delete from dhamma.user_state where line_user_id = p_user;
      return jsonb_build_object('handled', true, 'allowed', true, 'exit', true,
        'reply', 'ออกจากโหมดธรรมะแล้วครับ กดปุ่มในเมนูเพื่อกลับมาได้ทุกเมื่อ 🙏');
    end if;
    if st.mode = 'learn' and t in ('ต่อ', 'บทต่อไป', 'ถัดไป') then
      update dhamma.user_state set lesson_seq = lesson_seq + 1, updated_at = now() where line_user_id = p_user;
    else
      update dhamma.user_state set updated_at = now() where line_user_id = p_user;
    end if;
  end if;
  select * into st from dhamma.user_state where line_user_id = p_user;
  return jsonb_build_object(
    'handled', true, 'allowed', true, 'intro', intro, 'mode', st.mode, 'lesson_seq', st.lesson_seq,
    'consent', st.consent_at is not null,
    'length_pref', case when st.mode = 'counsel'
        then coalesce((select counsel_length from dhamma.user_prefs where line_user_id = p_user), 500)
        else coalesce((select length_pref from dhamma.user_prefs where line_user_id = p_user), 3000) end,
    'prompt_common', (select body from dhamma.prompts where mode = 'common' and active),
    'prompt_mode', (select body from dhamma.prompts where mode = st.mode and active),
    'prompt_version', (select version from dhamma.prompts where mode = st.mode and active),
    -- template for questions that start with "นิยาม" (any mode)
    'prompt_define', (select body from dhamma.prompts where mode = 'define' and active),
    'lesson', (select to_jsonb(l) from dhamma.lessons l where l.seq = st.lesson_seq),
    'lesson_count', (select count(*) from dhamma.lessons),
    'history', coalesce((select jsonb_agg(jsonb_build_object('q', q.question, 'a', q.answer) order by q.created_at)
                         from (select * from dhamma.turns where line_user_id = p_user and mode = st.mode
                               and created_at > now() - interval '2 hours' order by created_at desc limit 6) q), '[]'::jsonb));
end $function$
;
-- <<< dhamma_begin(text,text,text)

-- >>> directive_flow(text,text)
CREATE OR REPLACE FUNCTION public.directive_flow(p_user text, p_input text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_in text := btrim(coalesce(p_input, '')); v_parts text[]; v_act text; v_ticket text; v_tid uuid; v_dec text; v_note text;
  v_prof record; v_sess public.message_sessions; v_scope uuid[]; v_d public.directives; v_t public.directive_targets;
  v_tn text; v_state text; v_by text; v_push jsonb := '[]'::jsonb; v_open int;
begin
  select * into v_sess from public.message_sessions where line_user_id = p_user;
  if v_sess.updated_at < now() - interval '30 minutes' then v_sess.step := null; v_sess.draft := '{}'::jsonb; end if;

  if v_in like 'dir|%' then
    v_parts := string_to_array(v_in, '|'); v_act := v_parts[2]; v_ticket := v_parts[3];
    begin v_tid := v_parts[4]::uuid; exception when others then v_tid := null; end;
  elsif v_sess.step = 'await_dnote' then
    if v_in = 'ยกเลิก' then
      update public.message_sessions set step = null, draft = '{}', updated_at = now() where line_user_id = p_user;
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ยกเลิกแล้ว ยังไม่ได้บันทึกการตัดสินใจ กดปุ่มในข้อความคำขอเพื่อตัดสินใหม่ได้'));
    end if;
    v_act := 'note'; v_note := v_in; v_ticket := v_sess.draft ->> 'dir_ticket'; v_dec := v_sess.draft ->> 'dir_decision';
    begin v_tid := (v_sess.draft ->> 'dir_tambon')::uuid; exception when others then v_tid := null; end;
  else
    return jsonb_build_object('ok', true, 'handled', false);
  end if;

  select p.id, p.role::text as role, p.full_name, p.tambon_id, p.approved into v_prof from public.profiles p where p.line_user_id = p_user limit 1;
  v_scope := array(select x from (
      select v_prof.tambon_id as x where v_prof.role = 'admin' and coalesce(v_prof.approved, false)
      union select s.tambon_id from public.admin_scopes s where s.profile_id = v_prof.id) q where x is not null);
  if v_prof.id is null or v_tid is null or not (v_tid = any (v_scope)) then
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ปุ่มนี้สำหรับตัวแทนของตำบลนั้นเท่านั้น'));
  end if;

  select * into v_d from public.directives where ticket_no = v_ticket;
  select * into v_t from public.directive_targets where directive_id = v_d.id and tambon_id = v_tid;
  if v_d.id is null or v_t.id is null then
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ไม่พบคำขอนี้'));
  end if;
  if v_d.status <> 'active' then
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'คำขอ ' || v_d.ticket_no || ' ปิดแล้ว'));
  end if;
  if v_d.deadline_at is not null and v_d.deadline_at < now() and v_t.state = 'pending' then
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'คำขอ ' || v_d.ticket_no || ' เลยกำหนดตอบแล้ว กรุณาติดต่อทีมบวรไทย'));
  end if;
  if v_t.state <> 'pending' then
    select coalesce(full_name, 'ตัวแทน') into v_by from public.profiles where id = v_t.decided_by;
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text',
      'ตำบลนี้ตัดสินใจไปแล้ว: ' || public._dir_state_th(v_t.state) || ' โดย ' || coalesce(v_by, 'ตัวแทน')));
  end if;

  if v_act in ('cond', 'reject') then
    update public.message_sessions set step = 'await_dnote', updated_at = now(),
      draft = jsonb_build_object('dir_ticket', v_d.ticket_no, 'dir_tambon', v_tid, 'dir_decision', v_act)
     where line_user_id = p_user;
    insert into public.message_sessions(line_user_id, step, draft) values
      (p_user, 'await_dnote', jsonb_build_object('dir_ticket', v_d.ticket_no, 'dir_tambon', v_tid, 'dir_decision', v_act))
      on conflict do nothing;
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text',
      case v_act when 'cond' then 'พิมพ์เงื่อนไขที่ต้องการ (ไม่เกิน 300 ตัวอักษร) หรือพิมพ์ ยกเลิก' else 'พิมพ์เหตุผลที่ไม่อนุมัติ (ไม่เกิน 300 ตัวอักษร) หรือพิมพ์ ยกเลิก' end));
  end if;

  if v_act = 'note' then
    if char_length(v_note) > 300 or char_length(v_note) < 2 then
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ข้อความต้องยาว 2–300 ตัวอักษร กรุณาพิมพ์ใหม่ หรือพิมพ์ ยกเลิก'));
    end if;
    v_state := case v_dec when 'cond' then 'conditional' else 'rejected' end;
  elsif v_act = 'approve' then v_state := 'approved'; v_note := null;
  elsif v_act = 'ack' then v_state := 'ack'; v_note := null;
  else
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'คำสั่งไม่ถูกต้อง'));
  end if;
  if v_d.kind = 'policy' and v_state <> 'ack' then
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'นโยบายนี้ใช้ได้เฉพาะปุ่ม รับทราบ'));
  end if;
  if v_d.kind <> 'policy' and v_state = 'ack' then
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'คำขอนี้ต้องเลือก อนุมัติ/เงื่อนไข/ไม่อนุมัติ'));
  end if;

  update public.directive_targets set state = v_state, note = v_note, decided_by = v_prof.id, decided_at = now()
   where id = v_t.id and state = 'pending';
  update public.message_sessions set step = null, draft = '{}', updated_at = now() where line_user_id = p_user;

  select regexp_replace(name, '^ตำบล', '') into v_tn from public.tambons where id = v_tid;
  select count(*) into v_open from public.directive_targets where directive_id = v_d.id and state = 'pending';
  if v_open = 0 then update public.directives set status = 'closed' where id = v_d.id; end if;

  v_push := jsonb_build_array(jsonb_build_object('to', to_jsonb(coalesce(public.central_admin_line_ids(), '{}'::text[])), 'text',
    'ตำบล' || v_tn || ' ตอบ ' || v_d.ticket_no || ': ' || public._dir_state_th(v_state)
    || case when v_note is not null then E'\nเหตุผล/เงื่อนไข: ' || v_note else '' end
    || E'\n' || v_d.title || case when v_open = 0 then E'\n\nครบทุกตำบลแล้ว' else E'\n\nรอตอบอีก ' || v_open || ' ตำบล' end));
  return jsonb_build_object('ok', true, 'handled', true,
    'reply', jsonb_build_object('text', 'บันทึกแล้ว: ' || public._dir_state_th(v_state) || ' (' || v_d.ticket_no || ')'), 'push', v_push);
end $function$
;
-- <<< directive_flow(text,text)

-- >>> find_agri_owner(double precision,double precision,uuid,text,boolean)
CREATE OR REPLACE FUNCTION public.find_agri_owner(p_order_lat double precision, p_order_lng double precision, p_tambon_id uuid, p_vehicle_type text DEFAULT NULL::text, p_is_test boolean DEFAULT false)
 RETURNS TABLE(profile_id uuid, line_user_id text, vehicle_type text, distance_km double precision)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  -- เจ้าของรถเกษตร: ไม่ต้องออนไลน์ แต่ต้องอนุมัติแล้วและผูก LINE · ใกล้แปลงก่อน (ไม่มีพิกัดไว้ท้าย)
  select d.profile_id, p.line_user_id, d.vehicle_type::text,
         case when d.lat is not null and d.lng is not null then public.haversine_km(p_order_lat, p_order_lng, d.lat, d.lng) end as distance_km
  from public.drivers d
  join public.profiles p on p.id = d.profile_id
  where p.line_user_id is not null
    and coalesce(p.approved, false) = true
    and (p_vehicle_type is null or d.vehicle_type::text = p_vehicle_type)
    and (p.tambon_id is null or p_tambon_id is null or p.tambon_id = p_tambon_id)
    -- นโยบาย D28 ข้อ 4 (แทนการดูคำนำหน้า LINE) — ตัวกรองคำนำหน้าเดิมยังใช้กับออเดอร์จริง
    and p.is_test = coalesce(p_is_test, false)
    and (coalesce(p_is_test, false)
         or (p.line_user_id not like 'U_driver_sim%' and p.line_user_id not like 'TEST%'))
  order by distance_km asc nulls last
  limit 1;
$function$
;
-- <<< find_agri_owner(double precision,double precision,uuid,text,boolean)

-- >>> find_nearest_driver(double precision,double precision,uuid,text,boolean)
CREATE OR REPLACE FUNCTION public.find_nearest_driver(p_order_lat double precision, p_order_lng double precision, p_tambon_id uuid, p_vehicle_type text DEFAULT NULL::text, p_is_test boolean DEFAULT false)
 RETURNS TABLE(profile_id uuid, line_user_id text, vehicle_type text, distance_km double precision)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  select d.profile_id, p.line_user_id, d.vehicle_type::text, public.haversine_km(p_order_lat, p_order_lng, d.lat, d.lng) as distance_km
  from public.drivers d
  join public.profiles p on p.id = d.profile_id
  where d.is_online = true
    and d.lat is not null and d.lng is not null
    -- แชร์ตำแหน่งล่าสุดไม่เกิน 8 ชม. (ลืมกดปิดรับงานก็ไม่ถูกส่งงาน)
    and d.location_updated_at > now() - interval '8 hours'
    and p.line_user_id is not null
    and (p_vehicle_type is null or d.vehicle_type::text = p_vehicle_type)
    and (p.tambon_id is null or p_tambon_id is null or p.tambon_id = p_tambon_id)
    -- นโยบาย D28 ข้อ 4: ออเดอร์ทดสอบถึงไรเดอร์ทดสอบเท่านั้น ออเดอร์จริงไม่ถึงไรเดอร์ทดสอบ
    and p.is_test = coalesce(p_is_test, false)
    -- D36: ออเดอร์จริงถึงเฉพาะไรเดอร์ที่แอดมินอนุมัติแล้ว
    and (coalesce(p.approved, false) or coalesce(p_is_test, false))
  order by distance_km asc nulls last
  limit 1;
$function$
;
-- <<< find_nearest_driver(double precision,double precision,uuid,text,boolean)

-- >>> food_chat_flow(text,text,text)
CREATE OR REPLACE FUNCTION public.food_chat_flow(p_action text, p_user text, p_arg text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare c public.carts; r jsonb; fresh jsonb; q jsonb; point jsonb; previous jsonb; profile_id uuid;
  m record; order_id bigint; new_point jsonb;
begin
  if p_action='partner' then return public.line_partner_flow(p_user,p_arg); end if;
  if coalesce(btrim(p_user),'')='' then return jsonb_build_object('ok',false,'error','no_user'); end if;
  perform pg_advisory_xact_lock(hashtextextended('food-chat:'||p_user,0));
  select * into c from public.carts where line_user_id=p_user for update;
  if p_action='location' then
    if c.line_user_id is null or not c.awaiting_location then return jsonb_build_object('ok',true,'handled',false); end if;
    begin
      new_point := p_arg::jsonb;
      if not ((new_point->>'lat')::double precision between -90 and 90)
        or not ((new_point->>'lng')::double precision between -180 and 180)
        or new_point->>'lat' is null or new_point->>'lng' is null then
        return jsonb_build_object('ok',false,'handled',true,'error','bad_point');
      end if;
    exception when others then return jsonb_build_object('ok',false,'handled',true,'error','bad_point'); end;
    update public.carts set delivery_point=jsonb_build_object('lat',(new_point->>'lat')::double precision,
      'lng',(new_point->>'lng')::double precision,'label',left(coalesce(nullif(btrim(new_point->>'label'),''),'จุดส่งที่เลือก'),500),
      'source','shared_location'), awaiting_location=false,checkout_quote=null,updated_at=now() where line_user_id=p_user;
    r := public.food_chat_flow('review',p_user);
    return r||jsonb_build_object('handled',true);
  elsif p_action='request_location' then
    if c.line_user_id is null or coalesce((public._cart_json(p_user)->>'count')::int,0)=0 then
      return jsonb_build_object('ok',false,'error','empty_cart');
    end if;
    update public.carts set awaiting_location=true,checkout_quote=null,updated_at=now() where line_user_id=p_user;
    return jsonb_build_object('ok',true,'view','need_location','cart',public._cart_json(p_user));
  elsif p_action in ('review','checkout') then
    -- Old checkout buttons become review buttons. No order exists at this point.
    r := public.food_chat_quote(p_user);
    if r->>'view'='need_location' or r->>'error'='too_far' then
      update public.carts set awaiting_location=true,checkout_quote=null,updated_at=now() where line_user_id=p_user;
    elsif (r->>'ok')::boolean then
      q := (r->'quote')||jsonb_build_object('token',gen_random_uuid(),'expires_at',now()+interval '10 minutes');
      update public.carts set checkout_quote=q,delivery_point=q->'point',updated_at=now() where line_user_id=p_user;
      r := jsonb_set(r,'{quote}',q);
    end if;
    return r;
  elsif p_action='confirm' then
    -- Only the same LINE user can replay this token; retries never create a second order.
    if c.last_checkout->>'token'=p_arg then
      order_id := (c.last_checkout->>'order_id')::bigint;
      if not exists(select 1 from public.orders where id=order_id and status<>'cancelled') then
        return jsonb_build_object('ok',false,'error','order_cancelled');
      end if;
      return (c.last_checkout->'result')||jsonb_build_object('duplicate',true,'payment',public.line_payment_instructions(order_id));
    end if;
    q := c.checkout_quote;
    if q is null or q->>'token' is distinct from p_arg then
      return jsonb_build_object('ok',false,'error','review_required','cart',public._cart_json(p_user));
    end if;
    -- Keep availability and prices stable from the final check through order creation.
    perform 1 from public.merchants where id=c.merchant_id for share;
    perform 1 from public.tambons where id=(select tambon_id from public.merchants where id=c.merchant_id) for share;
    perform 1 from public.menu_items where id in (select (i->>'id')::uuid from jsonb_array_elements(c.items) i) order by id for share;
    fresh := public.food_chat_quote(p_user);
    if not coalesce((fresh->>'ok')::boolean,false) or fresh->>'view'<>'review' then return fresh; end if;
    if (q->>'expires_at')::timestamptz<now() or (q-'token'-'expires_at') is distinct from fresh->'quote' then
      r := public.food_chat_flow('review',p_user);
      return r||jsonb_build_object('notice','ยอดหรือรายการเปลี่ยน กรุณาตรวจแล้วกดยืนยันอีกครั้ง');
    end if;
    select id into profile_id from public.profiles where line_user_id=p_user;
    select * into m from public.merchants where id=(q->>'merchant_id')::uuid;
    if profile_id is null then
      insert into public.profiles(role,full_name,line_user_id,tambon_id)
      values('customer','ลูกค้า LINE',p_user,m.tambon_id) returning id into profile_id;
    end if;
    point := q->'point';
    insert into public.orders(type,status,tambon_id,customer_id,merchant_id,items_subtotal,note,
      dropoff,dropoff_lat,dropoff_lng,pickup_lat,pickup_lng,delivery_fee,price)
    values('food','pending',m.tambon_id,profile_id,m.id,(q->>'items_total')::numeric,concat_ws(E'\n','สั่งผ่าน LINE (ยืนยันยอด)',nullif(q->>'customer_note','')),
      point->>'label',(point->>'lat')::double precision,(point->>'lng')::double precision,m.lat,m.lng,
      (q->>'delivery_fee')::numeric,(q->>'delivery_fee')::numeric) returning id into order_id;
    insert into public.order_items(order_id,menu_item_id,name,qty,price)
    select order_id,(i->>'id')::uuid,i->>'name',(i->>'qty')::int,(i->>'price')::numeric from jsonb_array_elements(q->'items') i;
    r := jsonb_build_object('ok',true,'view','confirmed','order_id',order_id,'shop_name',m.name,'items',q->'items',
      'items_total',q->'items_total','delivery_fee',q->'delivery_fee','grand_total',q->'grand_total','point',point,
      'payment',public.line_payment_instructions(order_id));
    update public.carts set items='[]',customer_note=null,checkout_quote=null,awaiting_location=false,updated_at=now(),
      last_checkout=jsonb_build_object('token',p_arg,'order_id',order_id,'result',r-'payment') where line_user_id=p_user;
    return r;
  elsif p_action='clear' then
    update public.carts set items='[]',customer_note=null,checkout_quote=null,awaiting_location=false,updated_at=now() where line_user_id=p_user;
    return jsonb_build_object('ok',true,'cart',public._cart_json(p_user));
  elsif p_action='remove' then
    -- A sold-out item can still be removed from its owner's cart.
    update public.carts set items=coalesce((select jsonb_agg(case when i->>'id'=p_arg
        then jsonb_set(i,'{qty}',to_jsonb((i->>'qty')::int-1)) else i end)
      from jsonb_array_elements(c.items) i where i->>'id'<>p_arg or (i->>'qty')::int>1),'[]'),
      checkout_quote=null,updated_at=now() where line_user_id=p_user;
    return jsonb_build_object('ok',true,'action','remove','item_name',(select name from public.menu_items where id=p_arg::uuid),
      'cart',public._cart_json(p_user));
  elsif p_action='add' then
    if exists(select 1 from jsonb_array_elements(coalesce(c.items,'[]')) i where i->>'id'=p_arg and (i->>'qty')::int>=99) then
      return jsonb_build_object('ok',false,'error','qty_limit','cart',public._cart_json(p_user));
    end if;
  end if;
  if p_action not in ('shops','menu','search','add','remove','cart','clear','tambons','set_tambon') then
    return jsonb_build_object('ok',false,'error','unknown_action');
  end if;
  r := public.food_flow(p_action,p_user,p_arg);
  if p_action in ('add','remove','clear','set_tambon') then
    update public.carts set checkout_quote=null,updated_at=now() where line_user_id=p_user;
  end if;
  -- A single available shop opens its menu immediately, preserving the existing tambon choice.
  if p_action in ('shops','set_tambon') and coalesce((r->>'ok')::boolean,false) and jsonb_array_length(r->'shops')=1 then
    previous := r;
    r := public.food_flow('menu',p_user,r->'shops'->0->>'id');
    r := r||jsonb_build_object('view','menu','tambon',previous->'tambon');
  end if;
  return r;
end $function$
;
-- <<< food_chat_flow(text,text,text)

-- >>> food_chat_quote(text)
CREATE OR REPLACE FUNCTION public.food_chat_quote(p_user text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare c public.carts; p record; m record; t record; j jsonb; point jsonb; km double precision; fee numeric; effective_tambon uuid;
begin
  select * into c from public.carts where line_user_id=p_user;
  j := public._cart_json(p_user);
  if coalesce((j->>'count')::int,0)=0 then return jsonb_build_object('ok',false,'error','empty_cart','cart',j); end if;
  select id,coalesce(is_test,false) as is_test,tambon_id,role,llp_tester into p from public.profiles where line_user_id=p_user;
  effective_tambon := p.tambon_id;
  if effective_tambon is null then
    select case when count(*)=1 then (array_agg(id))[1] end into effective_tambon from public.tambons where is_active;
  end if;
  if effective_tambon is null then
    return public.food_flow('tambons',p_user)||jsonb_build_object('ok',false,'error','need_tambon');
  end if;
  select mm.* into m from public.merchants mm join public.profiles owner on owner.id=mm.profile_id
    where mm.id=c.merchant_id and public.shop_open_at(mm.is_open,mm.hours_enabled,mm.opening_hours) and (mm.is_test=coalesce(p.is_test,false) or (mm.is_test and p.llp_tester)) and owner.approved;
  if not found then return jsonb_build_object('ok',false,'error','shop_closed','cart',j); end if;
  select * into t from public.tambons where id=m.tambon_id;
  if not (t.is_active or p.is_test) then return jsonb_build_object('ok',false,'error','tambon_unavailable','cart',j); end if;
  if coalesce(t.intake_blocked,false) then return jsonb_build_object('ok',false,'error','intake_blocked','cart',j); end if;
  if jsonb_array_length(c.items) <> jsonb_array_length(j->'items') or exists(
    select 1 from jsonb_array_elements(j->'items') i where (i->>'qty')::int not between 1 and 99
  ) then return jsonb_build_object('ok',false,'error','cart_changed','cart',j); end if;
  point := c.delivery_point;
  if point is null then
    select jsonb_build_object('lat',o.dropoff_lat,'lng',o.dropoff_lng,
      'label',coalesce(nullif(btrim(o.dropoff),''),'จุดส่งเดิมที่เคยแชร์'),'source','previous_order') into point
      from public.orders o where o.customer_id=p.id and o.type='food' and o.is_test=p.is_test
        and o.dropoff_lat between -90 and 90 and o.dropoff_lng between -180 and 180
      order by o.created_at desc,o.id desc limit 1;
  end if;
  if point is null or c.awaiting_location then
    return jsonb_build_object('ok',true,'view','need_location','cart',j);
  end if;
  if m.lat is null or m.lng is null then
    return jsonb_build_object('ok',false,'error','shop_no_pin','cart',j);
  end if;
  km := public.haversine_km(m.lat,m.lng,(point->>'lat')::double precision,(point->>'lng')::double precision);
  if km>30 then return jsonb_build_object('ok',false,'error','too_far','cart',j); end if;
  km := round(km::numeric,1)::double precision;
  fee := public.delivery_fee_for(m.tambon_id,km);
  return jsonb_build_object('ok',true,'view','review','cart',j,'quote',jsonb_build_object(
    'customer_note',c.customer_note,'merchant_id',m.id,'items',j->'items','items_total',(j->>'total')::numeric,'delivery_fee',fee,
    'grand_total',(j->>'total')::numeric+fee,'distance_km',km,'point',point));
end $function$
;
-- <<< food_chat_quote(text)

-- >>> food_flow(text,text,text)
CREATE OR REPLACE FUNCTION public.food_flow(p_action text, p_user text, p_arg text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_item record; v_cart public.carts; v_items jsonb; v_found boolean := false; v_reset boolean := false;
  v_profile uuid; v_order bigint; v_json jsonb; v_shop record;
  v_is_test boolean;
  v_role public.user_role; v_tambon uuid; v_tambon_ok boolean; v_new record; v_active jsonb;
begin
  if p_user is null or p_user = '' then return jsonb_build_object('ok', false, 'error', 'no_user'); end if;

  -- นโยบาย D28 ข้อ 3–4: บัญชีทดสอบเห็นเฉพาะร้านทดสอบ ลูกค้าจริงเห็นเฉพาะร้านจริง
  select p.id, coalesce(p.is_test, false), p.role, p.tambon_id
    into v_profile, v_is_test, v_role, v_tambon
    from public.profiles p where p.line_user_id = p_user limit 1;
  v_is_test := coalesce(v_is_test, false);

  -- ตำบลที่เปิดบริการ (ใช้ทั้งการ์ดเลือกตำบลและกรณีมีตำบลเดียว)
  v_active := coalesce((
    select jsonb_agg(jsonb_build_object('id', t.id, 'slug', t.slug, 'name', t.name,
                                        'district', t.district, 'province', t.province) order by t.created_at)
      from public.tambons t where t.is_active and t.slug is not null), '[]'::jsonb);

  if p_action = 'tambons' then
    return jsonb_build_object('ok', true, 'tambons', v_active, 'current', v_tambon);
  end if;

  if p_action = 'set_tambon' then
    select t.id, t.name into v_new from public.tambons t
     where t.slug = btrim(coalesce(p_arg, '')) and (t.is_active or v_is_test);
    if not found then
      return jsonb_build_object('ok', false, 'error', 'tambon_unavailable', 'tambons', v_active);
    end if;
    if v_profile is null then
      insert into public.profiles(role, full_name, line_user_id, tambon_id)
      values ('customer', 'ลูกค้า LINE', p_user, v_new.id) returning id into v_profile;
    elsif v_role = 'customer' then
      update public.profiles set tambon_id = v_new.id where id = v_profile;
    elsif v_tambon is distinct from v_new.id then
      return jsonb_build_object('ok', false, 'error', 'role_fixed_tambon', 'tambons', v_active);
    end if;
    return public.food_flow('shops', p_user) || jsonb_build_object('tambon_set', v_new.name);
  end if;

  -- ยังไม่มีตำบล และเปิดบริการอยู่ตำบลเดียว: ใช้ตำบลนั้นไปก่อน (ไม่เขียนข้อมูล)
  if v_tambon is null and jsonb_array_length(v_active) = 1 then
    v_tambon := (v_active -> 0 ->> 'id')::uuid;
  end if;
  v_tambon_ok := v_tambon is not null
    and exists (select 1 from public.tambons t where t.id = v_tambon and (t.is_active or v_is_test));

  if not v_tambon_ok and p_action in ('shops', 'search', 'menu', 'add', 'remove', 'checkout') then
    return jsonb_build_object('ok', false, 'error', 'need_tambon', 'tambons', v_active,
                              'cart', public._cart_json(p_user));
  end if;

  if p_action = 'shops' then
    return jsonb_build_object('ok', true, 'tambon', (select t.name from public.tambons t where t.id = v_tambon),
      'shops', coalesce((
      select jsonb_agg(s order by s->>'name') from (
        select jsonb_build_object('id', m.id, 'name', m.name, 'category', m.category,
          'count', count(mi.id), 'photo', max(mi.photo_url)) s
        from public.merchants m
        join public.profiles p on p.id = m.profile_id and p.approved
        join public.menu_items mi on mi.merchant_id = m.id and mi.is_available and not coalesce(mi.is_hidden,false)
        where public.shop_open_at(m.is_open,m.hours_enabled,m.opening_hours) and m.is_test = v_is_test and m.tambon_id = v_tambon
        group by m.id, m.name, m.category
        limit 10) q), '[]'::jsonb));

  elsif p_action = 'menu' then
    select m.id, m.name, m.category into v_shop from public.merchants m
     where m.id = p_arg::uuid and public.shop_open_at(m.is_open,m.hours_enabled,m.opening_hours) and m.is_test = v_is_test and m.tambon_id = v_tambon;
    if not found then return jsonb_build_object('ok', false, 'error', 'shop_closed'); end if;
    return jsonb_build_object('ok', true, 'shop', jsonb_build_object('id', v_shop.id, 'name', v_shop.name, 'category', v_shop.category),
      'items', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'name', name, 'price', price, 'photo', photo_url) order by (photo_url is null), name)
        from (select * from public.menu_items where merchant_id = v_shop.id and is_available and not coalesce(is_hidden,false) order by (photo_url is null), name limit 11) t), '[]'::jsonb),
      'cart', public._cart_json(p_user));

  elsif p_action = 'search' then
    -- ค้นเองแทน search_menu (ซึ่งซ่อนร้านทดสอบเสมอ) เพื่อให้บัญชีทดสอบค้นร้านทดสอบได้
    return jsonb_build_object('ok', true, 'term', p_arg, 'items', coalesce((
      select jsonb_agg(jsonb_build_object('id', r.item_id, 'name', r.item_name, 'price', r.price, 'photo', r.photo_url, 'shop_id', r.merchant_id, 'shop_name', r.merchant_name))
      from (select m.id as merchant_id, m.name as merchant_name, mi.id as item_id, mi.name as item_name, mi.price, mi.photo_url
              from public.menu_items mi
              join public.merchants m on m.id = mi.merchant_id
             where public.shop_open_at(m.is_open,m.hours_enabled,m.opening_hours) and m.is_test = v_is_test and m.tambon_id = v_tambon
               and mi.is_available and not coalesce(mi.is_hidden, false)
               and length(btrim(coalesce(p_arg, ''))) >= 2
               and (mi.name ilike '%' || btrim(p_arg) || '%'
                    -- ponytail: สแกนเมนูในพื้นที่เดียวโดยไม่มีดัชนี trigram เพิ่มดัชนีเมื่อเมนูต่อตำบลเป็นพันรายการ
                    or (not exists (select 1 from public.menu_items x join public.merchants y on y.id = x.merchant_id
                                     where public.shop_open_at(y.is_open,y.hours_enabled,y.opening_hours) and y.is_test = v_is_test and y.tambon_id = v_tambon
                                       and x.is_available and not coalesce(x.is_hidden, false)
                                       and x.name ilike '%' || btrim(p_arg) || '%')
                        and greatest(extensions.word_similarity(btrim(p_arg), mi.name), extensions.word_similarity(mi.name, btrim(p_arg)),
                          extensions.word_similarity(translate(btrim(p_arg), 'ผ่้๊๋์ั็', 'ผ'), translate(mi.name, 'ผ่้๊๋์ั็', 'ผ')),
                          extensions.word_similarity(translate(mi.name, 'ผ่้๊๋์ั็', 'ผ'), translate(btrim(p_arg), 'ผ่้๊๋์ั็', 'ผ'))) >= 0.4))
             order by greatest(extensions.word_similarity(btrim(p_arg), mi.name), extensions.word_similarity(mi.name, btrim(p_arg)),
                          extensions.word_similarity(translate(btrim(p_arg), 'ผ่้๊๋์ั็', 'ผ'), translate(mi.name, 'ผ่้๊๋์ั็', 'ผ')),
                          extensions.word_similarity(translate(mi.name, 'ผ่้๊๋์ั็', 'ผ'), translate(btrim(p_arg), 'ผ่้๊๋์ั็', 'ผ'))) desc, mi.price asc, mi.name asc
             limit 10) r), '[]'::jsonb));

  elsif p_action in ('add', 'remove') then
    select mi.id, mi.name, mi.merchant_id into v_item from public.menu_items mi join public.merchants m on m.id = mi.merchant_id
     where mi.id = p_arg::uuid and mi.is_available and not coalesce(mi.is_hidden,false) and public.shop_open_at(m.is_open,m.hours_enabled,m.opening_hours) and m.is_test = v_is_test
       and m.tambon_id = v_tambon;
    if not found then return jsonb_build_object('ok', false, 'error', 'item_unavailable', 'cart', public._cart_json(p_user)); end if;
    select * into v_cart from public.carts where line_user_id = p_user for update;
    if not found then
      insert into public.carts(line_user_id, merchant_id, items) values (p_user, v_item.merchant_id, '[]') returning * into v_cart;
    elsif v_cart.merchant_id is distinct from v_item.merchant_id then
      v_reset := jsonb_array_length(v_cart.items) > 0;
      update public.carts set merchant_id = v_item.merchant_id, items = '[]' where line_user_id = p_user returning * into v_cart;
    end if;
    select coalesce(jsonb_agg(case when (e->>'id')::uuid = v_item.id
             then jsonb_build_object('id', e->>'id', 'qty', (e->>'qty')::int + case when p_action = 'add' then 1 else -1 end) else e end), '[]')
      into v_items from jsonb_array_elements(v_cart.items) e;
    v_found := exists (select 1 from jsonb_array_elements(v_cart.items) e where (e->>'id')::uuid = v_item.id);
    if not v_found and p_action = 'add' then v_items := v_items || jsonb_build_array(jsonb_build_object('id', v_item.id, 'qty', 1)); end if;
    select coalesce(jsonb_agg(e), '[]') into v_items from jsonb_array_elements(v_items) e where (e->>'qty')::int > 0;
    update public.carts set items = v_items, updated_at = now() where line_user_id = p_user;
    return jsonb_build_object('ok', true, 'action', p_action, 'item_name', v_item.name, 'reset', v_reset, 'cart', public._cart_json(p_user));

  elsif p_action = 'cart' then
    return jsonb_build_object('ok', true, 'cart', public._cart_json(p_user));

  elsif p_action = 'clear' then
    delete from public.carts where line_user_id = p_user;
    return jsonb_build_object('ok', true, 'cart', public._cart_json(p_user));

  elsif p_action = 'checkout' then
    v_json := public._cart_json(p_user);
    if coalesce((v_json->>'count')::int, 0) = 0 then return jsonb_build_object('ok', false, 'error', 'empty_cart', 'cart', v_json); end if;
    select m.id, m.name, m.tambon_id, pr.line_user_id into v_shop from public.merchants m left join public.profiles pr on pr.id = m.profile_id
     where m.id = (v_json->>'merchant_id')::uuid and public.shop_open_at(m.is_open,m.hours_enabled,m.opening_hours) and m.is_test = v_is_test and m.tambon_id = v_tambon;
    if not found then return jsonb_build_object('ok', false, 'error', 'shop_closed', 'cart', v_json); end if;
    if v_profile is null then
      insert into public.profiles(role, full_name, line_user_id, tambon_id) values ('customer', 'ลูกค้า LINE', p_user, v_shop.tambon_id) returning id into v_profile;
    end if;
    insert into public.orders(type, status, tambon_id, customer_id, merchant_id, items_subtotal, note)
      values ('food', 'pending', v_shop.tambon_id, v_profile, v_shop.id, (v_json->>'total')::numeric, 'สั่งผ่าน LINE (ตะกร้า)')
      returning id into v_order;
    insert into public.order_items(order_id, menu_item_id, name, qty, price)
      select v_order, (i->>'id')::uuid, i->>'name', (i->>'qty')::int, (i->>'price')::numeric from jsonb_array_elements(v_json->'items') i;
    delete from public.carts where line_user_id = p_user;
    return jsonb_build_object('ok', true, 'order_id', v_order, 'shop_name', v_shop.name, 'merchant_line_user_id', v_shop.line_user_id,
      'items', v_json->'items', 'total', v_json->'total', 'count', v_json->'count');
  end if;
  return jsonb_build_object('ok', false, 'error', 'unknown_action');
end $function$
;
-- <<< food_flow(text,text,text)

-- >>> has_national_scope()
CREATE OR REPLACE FUNCTION public.has_national_scope()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select exists (select 1 from public.profiles p
                  where p.id = auth.uid() and p.role = 'superadmin')
      or exists (select 1 from public.admin_scopes s
                  where s.profile_id = auth.uid() and s.tambon_id is null);
$function$
;
-- <<< has_national_scope()

-- >>> is_admin()
CREATE OR REPLACE FUNCTION public.is_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select public.has_national_scope()
      or exists (select 1 from public.profiles p
                  where p.id = auth.uid() and p.role = 'admin' and coalesce(p.approved, false))
      or exists (select 1 from public.admin_scopes s where s.profile_id = auth.uid());
$function$
;
-- <<< is_admin()

-- >>> is_approved_driver_in(uuid)
CREATE OR REPLACE FUNCTION public.is_approved_driver_in(t uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select t is not null and exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.role = 'driver'
      and coalesce(p.approved, false) and p.tambon_id = t
  );
$function$
;
-- <<< is_approved_driver_in(uuid)

-- >>> is_superadmin()
CREATE OR REPLACE FUNCTION public.is_superadmin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.role = 'superadmin'
  );
$function$
;
-- <<< is_superadmin()

-- >>> is_tambon_admin(uuid)
CREATE OR REPLACE FUNCTION public.is_tambon_admin(t uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid()
      and p.role = 'admin'
      and coalesce(p.approved, false)
      and p.tambon_id = t
  );
$function$
;
-- <<< is_tambon_admin(uuid)

-- >>> liff_order(text,text)
CREATE OR REPLACE FUNCTION public.liff_order(p_user text, p_text text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_max_km constant double precision := 30;
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  c_coord constant text := '^-?[0-9]{1,3}(\.[0-9]{1,8})?$';
  v_code text;
  v_kv jsonb := '{}'::jsonb;
  v_pair text;
  v_eq int;
  v_shop_id uuid;
  v_lat double precision;
  v_lng double precision;
  v_has_pin boolean := false;
  v_wanted jsonb := '{}'::jsonb;
  v_item text;
  v_m text[];
  v_id text;
  v_qty int;
  v_profile uuid;
  v_is_test boolean;
  v_role public.user_role;
  v_ptambon uuid;
  v_shop record;
  v_area record;
  v_lines jsonb;
  v_subtotal numeric;
  v_found int;
  v_address text;
  v_note text;
  v_km double precision;
  v_fee numeric := 0;
  v_order bigint;
  v_sig text;
  v_dup record;
  v_duplicate boolean := false;
  v_pay jsonb;
begin
  if coalesce(btrim(p_user), '') = '' then
    return jsonb_build_object('ok', false, 'error', 'no_user');
  end if;
  if p_text is null or char_length(p_text) > 4000 then
    return jsonb_build_object('ok', false, 'error', 'bad_message');
  end if;

  -- 1) อ่านรหัสบรรทัดสุดท้าย [order:v1 ...]
  v_code := (regexp_match(p_text, '\[order:v1\s+([^\]]*)\]'))[1];
  if v_code is null then
    return jsonb_build_object('ok', false, 'error', 'bad_message');
  end if;
  for v_pair in select unnest(regexp_split_to_array(btrim(v_code), '\s+')) loop
    v_eq := position('=' in v_pair);
    if v_eq > 1 then
      v_kv := v_kv || jsonb_build_object(substr(v_pair, 1, v_eq - 1), substr(v_pair, v_eq + 1));
    end if;
  end loop;

  if coalesce(v_kv->>'shop', '') !~* c_uuid then
    return jsonb_build_object('ok', false, 'error', 'bad_message');
  end if;
  v_shop_id := (v_kv->>'shop')::uuid;

  -- รายการ: <uuid>x<จำนวน> คั่นด้วย , (จำนวน 1-99 รวมรายการซ้ำ ไม่เกิน 30 เมนู)
  for v_item in select unnest(string_to_array(coalesce(v_kv->>'items', ''), ',')) loop
    v_m := regexp_match(v_item, '^([0-9a-fA-F-]{36})x([0-9]{1,3})$');
    if v_m is null or lower(v_m[1]) !~ c_uuid then
      return jsonb_build_object('ok', false, 'error', 'bad_message');
    end if;
    v_id := lower(v_m[1]);
    v_qty := coalesce((v_wanted->>v_id)::int, 0) + v_m[2]::int;
    if v_m[2]::int < 1 or v_qty > 99 then
      return jsonb_build_object('ok', false, 'error', 'bad_message');
    end if;
    v_wanted := v_wanted || jsonb_build_object(v_id, v_qty);
  end loop;
  if v_wanted = '{}'::jsonb or (select count(*) from jsonb_object_keys(v_wanted)) > 30 then
    return jsonb_build_object('ok', false, 'error', 'bad_message');
  end if;

  -- ตำแหน่ง (ไม่บังคับ): ต้องถูกรูปแบบและอยู่ในช่วงพิกัดโลก ไม่งั้นถือว่าไม่ได้ปัก
  if coalesce(v_kv->>'lat', '') ~ c_coord and coalesce(v_kv->>'lng', '') ~ c_coord then
    v_lat := (v_kv->>'lat')::double precision;
    v_lng := (v_kv->>'lng')::double precision;
    if v_lat between -90 and 90 and v_lng between -180 and 180 then
      v_has_pin := true;
    end if;
  end if;

  -- ที่อยู่ (บังคับ อย่างน้อย 5 ตัวอักษร) และหมายเหตุ จากบรรทัดที่คนอ่าน
  v_address := btrim(coalesce((regexp_match(p_text, '(?n)^จุดส่ง: (.*)$'))[1], ''), E' \t\r\n');
  v_note := nullif(btrim(coalesce((regexp_match(p_text, '(?n)^หมายเหตุ: (.*)$'))[1], ''), E' \t\r\n'), '');
  if char_length(v_address) < 5 then
    return jsonb_build_object('ok', false, 'error', 'bad_address');
  end if;
  v_address := left(v_address, 500);
  v_note := left(v_note, 300);

  -- 2) บัญชีลูกค้า (ยังไม่สร้างหรือแก้อะไรจนกว่าข้อมูลทุกอย่างผ่าน)
  select p.id, coalesce(p.is_test, false), p.role, p.tambon_id
    into v_profile, v_is_test, v_role, v_ptambon
    from public.profiles p where p.line_user_id = p_user limit 1;
  v_is_test := coalesce(v_is_test, false);

  -- 3) ร้านและตำบล
  select m.id, m.name, m.tambon_id, m.lat, m.lng, pr.line_user_id as line_user_id
    into v_shop
    from public.merchants m
    join public.profiles pr on pr.id = m.profile_id
   where m.id = v_shop_id and m.is_open and m.is_test = v_is_test and pr.approved;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'shop_closed');
  end if;

  select t.id, t.name, t.is_active, coalesce(t.intake_blocked, false) as intake_blocked
    into v_area from public.tambons t where t.id = v_shop.tambon_id;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'tambon_unavailable');
  end if;
  if not (v_area.is_active or v_is_test) then
    return jsonb_build_object('ok', false, 'error', 'tambon_unavailable');
  end if;
  if v_area.intake_blocked then
    return jsonb_build_object('ok', false, 'error', 'intake_blocked');
  end if;
  if v_profile is not null and v_role not in ('customer', 'superadmin') and not exists (select 1 from public.profiles x where x.id = v_profile and x.can_order_as_customer) and v_ptambon is distinct from v_shop.tambon_id then
    return jsonb_build_object('ok', false, 'error', 'role_fixed_tambon');
  end if;

  -- 4) รายการสินค้า: ต้องเป็นของร้านนี้ ขายอยู่ และไม่ซ่อน ราคาอ่านจากฐานข้อมูล
  select jsonb_agg(jsonb_build_object('id', mi.id, 'name', mi.name, 'price', mi.price,
                                      'qty', (v_wanted->>(mi.id::text))::int,
                                      'line_total', mi.price * (v_wanted->>(mi.id::text))::int) order by mi.name),
         coalesce(sum(mi.price * (v_wanted->>(mi.id::text))::int), 0),
         count(*)
    into v_lines, v_subtotal, v_found
    from public.menu_items mi
   where mi.merchant_id = v_shop.id
     and mi.is_available and not coalesce(mi.is_hidden, false)
     and jsonb_exists(v_wanted, mi.id::text);
  if v_found <> (select count(*) from jsonb_object_keys(v_wanted)) then
    return jsonb_build_object('ok', false, 'error', 'item_unavailable');
  end if;

  -- 5) ค่าส่งเมื่อมีพิกัด: สูตรของตำบล × ระยะเส้นตรง (ร้านยังไม่ปักหมุด = ค่าส่งเริ่มต้น)
  if v_has_pin then
    if v_shop.lat is not null and v_shop.lng is not null then
      v_km := public.haversine_km(v_shop.lat, v_shop.lng, v_lat, v_lng);
      if v_km > c_max_km then
        return jsonb_build_object('ok', false, 'error', 'too_far', 'distance_km', round(v_km::numeric, 1));
      end if;
      v_km := round(v_km::numeric, 1)::double precision;
    end if;
    v_fee := public.delivery_fee_for(v_shop.tambon_id, v_km);
  end if;

  -- 6) ผ่านการตรวจทั้งหมด: สร้างโปรไฟล์/ย้ายตำบล (ถ้าจำเป็น) แล้วสร้างออเดอร์
  if v_profile is null then
    insert into public.profiles(role, full_name, line_user_id, tambon_id)
    values ('customer', 'ลูกค้า LINE', p_user, v_shop.tambon_id) returning id into v_profile;
  elsif v_role = 'customer' and v_ptambon is distinct from v_shop.tambon_id then
    update public.profiles set tambon_id = v_shop.tambon_id where id = v_profile;
  end if;

  v_sig := (select string_agg(k || 'x' || v, ',' order by k) from jsonb_each_text(v_wanted) as t(k, v));
  select o.id, o.delivery_fee, o.dropoff_lat, o.dropoff_lng
    into v_dup
    from public.orders o
   where o.customer_id = v_profile and o.merchant_id = v_shop.id and o.status = 'pending'
     and o.created_at > now() - interval '10 minutes'
     and (select string_agg(oi.menu_item_id::text || 'x' || oi.qty, ',' order by oi.menu_item_id::text)
            from public.order_items oi where oi.order_id = o.id) = v_sig
   order by o.created_at desc limit 1;

  if found then
    -- ส่งซ้ำ: คืนออเดอร์เดิม ไม่สร้างใหม่
    v_duplicate := true;
    v_order := v_dup.id;
    v_has_pin := v_dup.dropoff_lat is not null;
    v_fee := coalesce(v_dup.delivery_fee, 0);
    v_km := case when v_has_pin and v_shop.lat is not null and v_shop.lng is not null
                 then round(public.haversine_km(v_shop.lat, v_shop.lng, v_dup.dropoff_lat, v_dup.dropoff_lng)::numeric, 1)::double precision
            end;
  else
    insert into public.orders(type, status, tambon_id, customer_id, merchant_id, items_subtotal, note,
                              dropoff, dropoff_lat, dropoff_lng, pickup_lat, pickup_lng, delivery_fee, price)
    values ('food', 'pending', v_shop.tambon_id, v_profile, v_shop.id, v_subtotal,
            'สั่งผ่าน LINE (LIFF)' || coalesce(' · ' || v_note, ''),
            v_address,
            case when v_has_pin then v_lat end, case when v_has_pin then v_lng end,
            case when v_has_pin then v_shop.lat end, case when v_has_pin then v_shop.lng end,
            case when v_has_pin then v_fee else 0 end, case when v_has_pin then v_fee else 0 end)
    returning id into v_order;

    insert into public.order_items(order_id, menu_item_id, name, qty, price)
    select v_order, (l->>'id')::uuid, l->>'name', (l->>'qty')::int, (l->>'price')::numeric
      from jsonb_array_elements(v_lines) l;
  end if;

  -- วิธีชำระเงินของตำบล (ข้อความ + QR พร้อมเพย์ตามยอดรวม) มีเมื่อรู้ค่าส่งแล้วเท่านั้น
  if v_has_pin then
    v_pay := public.line_payment_instructions(v_order);
  end if;

  return jsonb_build_object(
    'ok', true,
    'duplicate', v_duplicate,
    'order_id', v_order,
    'shop_name', v_shop.name,
    'merchant_line_user_id', v_shop.line_user_id,
    'tambon', v_area.name,
    'items', v_lines,
    'items_total', v_subtotal,
    'has_pin', v_has_pin,
    'distance_km', v_km,
    'delivery_fee', case when v_has_pin then v_fee end,
    'grand_total', v_subtotal + case when v_has_pin then v_fee else 0 end,
    'no_merchant_gps', v_has_pin and (v_shop.lat is null or v_shop.lng is null),
    'payment', v_pay
  );
end;
$function$
;
-- <<< liff_order(text,text)

-- >>> line_answer_context(text)
CREATE OR REPLACE FUNCTION public.line_answer_context(p_line_user_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  started timestamptz := clock_timestamp();
  level_data jsonb;
  staff_data jsonb := null;
  public_data jsonb;
  towns uuid[];
  suspended boolean;
begin
  select coalesce(bool_or(p.suspended_at is not null),false) into suspended
    from public.profiles p where p.line_user_id=p_line_user_id;
  level_data := case when suspended then jsonb_build_object('level',null)
    else public.line_staff_level(p_line_user_id) end;
  if level_data->>'level' is not null then
    staff_data := public.line_staff_context(p_line_user_id);
    select coalesce(array_agg(t.id),'{}'::uuid[]) into towns
      from public.tambons t where exists (
        select 1 from jsonb_array_elements(staff_data->'tambons') x where x->>'slug'=t.slug);
    staff_data := staff_data || jsonb_build_object(
      'people', (select coalesce(jsonb_agg(jsonb_build_object(
        'id',p.id,'name',p.full_name,'role',p.role,'approved',coalesce(p.approved,false),
        'is_agent',((p.role='admin' and coalesce(p.approved,false) and p.tambon_id=any(towns))
          or exists(select 1 from public.admin_scopes s where s.profile_id=p.id and s.tambon_id=any(towns))),
        'with_line',p.line_user_id is not null,'online',coalesce(d.is_online,false),
        'areas',case when p.role='admin' or exists(select 1 from public.admin_scopes s where s.profile_id=p.id and s.tambon_id=any(towns))
          then (select coalesce(jsonb_agg(t.slug),'[]'::jsonb) from public.tambons t where t.id=any(towns) and
             ((p.role='admin' and coalesce(p.approved,false) and p.tambon_id=t.id)
              or exists(select 1 from public.admin_scopes s where s.profile_id=p.id and s.tambon_id=t.id)))
          else (select coalesce(jsonb_agg(t.slug),'[]'::jsonb) from public.tambons t where t.id=p.tambon_id and t.id=any(towns)) end
      ) order by p.id),'[]'::jsonb)
      from public.profiles p left join public.drivers d on d.profile_id=p.id
       where not coalesce(p.is_test,false) and p.suspended_at is null
         and (p.role in ('admin','driver') or exists(select 1 from public.admin_scopes ax where ax.profile_id=p.id and ax.tambon_id=any(towns)))
        and (p.tambon_id=any(towns) or exists(select 1 from public.admin_scopes s where s.profile_id=p.id and s.tambon_id=any(towns)))),
      'settings',(select coalesce(jsonb_agg(jsonb_build_object('slug',t.slug,'name',t.name,
        'payout_cutoff',to_char(t.payout_cutoff_time,'HH24:MI'),'deposit_recorded',t.deposit_amount,
        'customers_total',(select count(*) from public.profiles cp where cp.tambon_id=t.id and cp.role='customer' and not coalesce(cp.is_test,false)),
        'merchants_total',(select count(*) from public.merchants mp where mp.tambon_id=t.id and not coalesce(mp.is_test,false))) order by t.slug),'[]'::jsonb)
        from public.tambons t where t.id=any(towns)));
    if level_data->>'level' in ('superadmin','admin') then
      staff_data := staff_data || jsonb_build_object('staff_list', (
        select coalesce(jsonb_agg(jsonb_build_object('name',x.name,'level',x.lvl) order by x.lvl,x.name),'[]'::jsonb) from (
          select coalesce(nullif(btrim(p.full_name),''),'(ไม่มีชื่อ)') as name,
            coalesce(sla.level, case
              when p.role='superadmin' then 'superadmin'
              when exists(select 1 from public.admin_scopes s where s.profile_id=p.id and s.tambon_id is null) then 'admin'
              when (p.role='admin' and coalesce(p.approved,false) and p.tambon_id is not null)
                or exists(select 1 from public.admin_scopes s where s.profile_id=p.id) then 'tambon_agent' end) as lvl
          from public.profiles p left join public.staff_line_accounts sla on sla.line_user_id=p.line_user_id
          where not coalesce(p.is_test,false) and p.suspended_at is null) x
        where x.lvl is not null));
    end if;
  end if;
  with shops as (
    select m.id,m.name,m.category,m.is_open,m.tambon_id,t.slug,t.is_active
      from public.merchants m join public.profiles p on p.id=m.profile_id join public.tambons t on t.id=m.tambon_id
     where not coalesce(m.is_test,false) and not coalesce(p.is_test,false)
       and coalesce(p.approved,false) and p.suspended_at is null
  ), catalog as (
    select mi.id,mi.name,mi.price,s.name as merchant,s.slug
      from public.menu_items mi join shops s on s.id=mi.merchant_id
     where s.is_active and s.is_open and coalesce(mi.is_available,true) and not coalesce(mi.is_hidden,false)
  )
  select jsonb_build_object(
    'tambons',(select coalesce(jsonb_agg(jsonb_build_object('name',t.name,'slug',t.slug,'district',t.district,'province',t.province,'active',t.is_active,
      'opened_at',t.opened_at,'delivery_fee_base',t.delivery_fee_base,'delivery_fee_per_km',t.delivery_fee_per_km,
      'payout_cutoff',to_char(t.payout_cutoff_time,'HH24:MI')) order by t.name),'[]'::jsonb) from public.tambons t),
    'merchants',(select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'name',s.name,'slug',s.slug,'open',s.is_open,'active',s.is_active) order by s.name),'[]'::jsonb) from shops s),
    'catalog',(select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'price',c.price,'merchant',c.merchant,'slug',c.slug)),'[]'::jsonb) from (select * from catalog order by name,id limit 80) c),
    'catalog_complete',(select count(*)<=80 from catalog)
  ) into public_data;
  return level_data || jsonb_build_object('live_delivery',jsonb_build_object(
    'schema_version',1,'source','delivery_database','generated_at',now(),
    'query_ms',extract(epoch from clock_timestamp()-started)*1000,
    'public',public_data,'staff',staff_data));
end;
$function$
;
-- <<< line_answer_context(text)

-- >>> line_central_staff_ids()
CREATE OR REPLACE FUNCTION public.line_central_staff_ids()
 RETURNS text[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select coalesce(array(
    select distinct x from (
      select s.line_user_id as x from public.staff_line_accounts s
       where s.level in ('superadmin', 'admin') and s.line_user_id is not null
      union
      select p.line_user_id from public.profiles p
       where p.approved and p.suspended_at is null and p.line_user_id is not null
         and (p.role = 'superadmin' or exists (select 1 from public.admin_scopes a where a.profile_id = p.id and a.tambon_id is null))
      union
      select unnest(public.central_admin_line_ids())
    ) u where x is not null
  ), '{}'::text[]);
$function$
;
-- <<< line_central_staff_ids()

-- >>> line_driver_set_online(text,boolean)
CREATE OR REPLACE FUNCTION public.line_driver_set_online(p_line_user_id text, p_online boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_pid uuid; v_role text; v_active int;
begin
  if coalesce(auth.role(), '') <> 'service_role' then raise exception 'ไม่มีสิทธิ์'; end if;
  select id, role::text into v_pid, v_role from public.profiles where line_user_id = p_line_user_id;
  if v_pid is null or v_role <> 'driver' then return jsonb_build_object('ok', false, 'reason', 'not_driver'); end if;
  if p_online then
    return jsonb_build_object('ok', true, 'online', (select is_online and location_updated_at > now() - interval '8 hours' from public.drivers where profile_id = v_pid));
  end if;
  update public.drivers set is_online = false where profile_id = v_pid;
  select count(*) into v_active from public.orders where driver_id = v_pid and status in ('accepted', 'in_progress');
  return jsonb_build_object('ok', true, 'online', false, 'active_jobs', v_active);
end $function$
;
-- <<< line_driver_set_online(text,boolean)

-- >>> line_job_apply(text,bigint,text,text,text)
CREATE OR REPLACE FUNCTION public.line_job_apply(p_line_user_id text, p_post_id bigint, p_name text, p_phone text, p_note text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  p public.tambon_board_posts%rowtype;
  v_app bigint;
  v_employer text;
  v_agents text[];
begin
  if coalesce(auth.role(), '') <> 'service_role' then raise exception 'ไม่มีสิทธิ์'; end if;
  select * into p from public.tambon_board_posts where id = p_post_id;
  if not found or p.kind <> 'job' or p.status <> 'approved' or (p.expires_at is not null and p.expires_at <= now()) then
    return jsonb_build_object('ok', false, 'reason', 'post_closed');
  end if;

  insert into public.tambon_job_applications (post_id, tambon_id, line_user_id, applicant_name, applicant_phone, note)
  values (p.id, p.tambon_id, p_line_user_id, btrim(coalesce(p_name, '')),
          regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g'), left(coalesce(p_note, ''), 500))
  on conflict (post_id, line_user_id) do nothing
  returning id into v_app;
  if v_app is null then return jsonb_build_object('ok', false, 'reason', 'already_applied'); end if;

  select employer_line_user_id into v_employer from public.tambon_board_contacts where post_id = p.id;
  select coalesce(array_agg(distinct pr.line_user_id), '{}') into v_agents
    from public.profiles pr
   where pr.line_user_id is not null
     and (exists (select 1 from public.admin_scopes s where s.profile_id = pr.id and s.tambon_id = p.tambon_id)
          or (pr.role = 'admin' and coalesce(pr.approved, false) and pr.tambon_id = p.tambon_id));

  return jsonb_build_object('ok', true, 'application_id', v_app, 'post_id', p.id, 'title', p.title,
                            'org_name', p.org_name, 'employer_line_user_id', v_employer, 'agent_line_user_ids', to_jsonb(v_agents));
end;
$function$
;
-- <<< line_job_apply(text,bigint,text,text,text)

-- >>> line_finance_flow(text,jsonb)
CREATE OR REPLACE FUNCTION public.line_finance_flow(p_line_user_id text, a jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  scope uuid[] := public.line_finance_tambons(p_line_user_id);
  tb public.tambons%rowtype; slips jsonb; payees jsonb; others jsonb; target uuid; upto bigint; payee record; actor uuid;
  v_total numeric; v_count int; want uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' then raise exception 'ไม่มีสิทธิ์' using errcode = '42501'; end if;
  if cardinality(scope) = 0 then return jsonb_build_object('ok', false, 'error', 'not_staff'); end if;
  begin want := nullif(a->>'tambon_id', '')::uuid;
  exception when others then return jsonb_build_object('ok', false, 'error', 'bad_action'); end;
  select * into tb from public.tambons t where t.id = any (scope)
   order by (t.id = want) desc,
            (t.id = (select p.tambon_id from public.profiles p where p.line_user_id = p_line_user_id)) desc, t.name
   limit 1;
  if want is not null and tb.id <> want then return jsonb_build_object('ok', false, 'error', 'not_staff'); end if;

  if a->>'action' in ('payout_prompt', 'payout_sent') then
    -- upto = รหัสรายการล่าสุดที่ตัวแทนเห็นตอนกด ยอดที่เกิดใหม่ระหว่างนั้นไม่ถูกปิดไปด้วย
    begin target := (a->>'payee_id')::uuid; upto := (a->>'upto')::bigint;
    exception when others then return jsonb_build_object('ok', false, 'error', 'bad_action'); end;
    select p.full_name, p.role::text as role, sum(s.amount) as amount, count(*)::int as n into payee
      from public.settlements s join public.profiles p on p.id = s.payee_profile_id
     where s.payee_profile_id = target and s.paid_out_at is null and s.id <= upto and s.tambon_id = tb.id
     group by p.id;
    if payee.n is null then
      return jsonb_build_object('ok', true, 'view', 'partner_result', 'tambon_id', tb.id, 'text', 'รายการนี้บันทึกโอนแล้ว ไม่มียอดค้าง');
    end if;
    if a->>'action' = 'payout_prompt' then
      return jsonb_build_object('ok', true, 'view', 'finance_payout_confirm', 'payee_id', target, 'upto', upto, 'tambon_id', tb.id,
        'tambon', tb.name, 'name', payee.full_name, 'role', payee.role, 'amount', payee.amount, 'count', payee.n);
    end if;

    with u as (
      update public.settlements set paid_out_at = now()
       where payee_profile_id = target and paid_out_at is null and id <= upto and tambon_id = tb.id
      returning amount)
    select coalesce(sum(amount), 0), count(*) into v_total, v_count from u;
    perform public.refresh_intake_block(tb.id);
    select id into actor from public.profiles where line_user_id = p_line_user_id;
    insert into public.admin_actions (actor_id, target_id, action, note)
    values (coalesce(actor, target), target, 'settlement.paid_out_line',
            'บันทึกโอน ' || v_count || ' รายการ ' || v_total || ' บาท ให้ ' || coalesce(payee.full_name, '-') || ' (' || tb.name || ') ผ่าน LINE');
    return jsonb_build_object('ok', true, 'view', 'partner_result', 'tambon_id', tb.id,
      'text', 'บันทึกโอน ' || to_char(v_total, 'FM999,999,990.##') || ' บาท ให้ ' || coalesce(payee.full_name, '-') || ' (' || tb.name || ') แล้ว'
              || E'\nผู้รับจะเห็นปุ่ม ตรวจพบเงินเข้าแล้ว ในงานของตัวเอง');
  end if;

  select coalesce(jsonb_agg(x order by x.slip_at), '[]') into slips from (
    select o.id as order_id, public.order_customer_total(o) as total, o.slip_submitted_at as slip_at
      from public.orders o
     where o.tambon_id = tb.id and not o.is_test and o.status <> 'cancelled'
       and o.slip_submitted_at is not null and o.customer_paid_at is null and o.payment_rejected_at is null
     order by o.slip_submitted_at limit 5) x;

  select coalesce(jsonb_agg(x order by x.due_at), '[]') into payees from (
    select p.id as payee_id, p.full_name as name, p.role::text as role, p.promptpay_id, p.payment_bank_name as bank,
           sum(s.amount) as amount, count(*) as n, max(s.id) as upto, min(s.due_at) as due_at,
           string_agg('#' || s.order_id, ' ' order by s.order_id) as orders
      from public.settlements s join public.profiles p on p.id = s.payee_profile_id
     where s.paid_out_at is null and s.tambon_id = tb.id
     group by p.id order by min(s.due_at) limit 8) x;

  select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by t.name), '[]') into others
    from public.tambons t where t.id = any (scope) and t.id <> tb.id;

  return jsonb_build_object('ok', true, 'view', 'finance', 'title', 'การเงิน' || regexp_replace(tb.name, '^ตำบล', '') ,
    'tambon_id', tb.id, 'tambon', tb.name, 'account', tb.settlement_promptpay_id, 'others', others, 'slips', slips, 'payees', payees);
end $function$
;
-- <<< line_finance_flow(text,jsonb)

-- >>> line_link_profile(text,text)
CREATE OR REPLACE FUNCTION public.line_link_profile(p_line_user_id text, p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_code text := upper(regexp_replace(coalesce(p_code, ''), '\s', '', 'g'));
  c public.profile_link_codes%rowtype;
  t public.profiles%rowtype;
  o public.profiles%rowtype;
  v_tambon text;
  v_shops text;
  v_test_partner boolean;
begin
  if coalesce(auth.role(), '') <> 'service_role' then raise exception 'ไม่มีสิทธิ์'; end if;
  if coalesce(btrim(p_line_user_id), '') = '' then return jsonb_build_object('ok', false, 'reason', 'no_line_user'); end if;

  if (select count(*) from public.profile_link_attempts
       where line_user_id = p_line_user_id and not ok and created_at > now() - interval '1 hour') >= 5 then
    return jsonb_build_object('ok', false, 'reason', 'too_many_attempts');
  end if;

  select * into c from public.profile_link_codes where code = v_code for update;
  if not found or c.revoked_at is not null or c.used_at is not null or c.expires_at < now() then
    insert into public.profile_link_attempts (line_user_id, ok) values (p_line_user_id, false);
    return jsonb_build_object('ok', false, 'reason',
      case when c.code is null then 'not_found' when c.used_at is not null then 'used'
           when c.revoked_at is not null then 'revoked' else 'expired' end);
  end if;

  select * into t from public.profiles where id = c.profile_id for update;
  if t.suspended_at is not null then
    return jsonb_build_object('ok', false, 'reason', 'suspended');
  end if;

  if t.line_user_id is distinct from p_line_user_id then
    select * into o from public.profiles where line_user_id = p_line_user_id and id <> t.id for update;
    if found then
      -- บัญชีทดสอบของร้าน/ไรเดอร์ (เช่นตำบลบุ่งไหม) ปลดได้เสมอ ถ้าไม่ใช่ตัวแทนตำบล
      v_test_partner := coalesce(o.is_test, false)
         or exists (select 1 from public.merchants where profile_id = o.id and is_test);
      if not exists (select 1 from public.admin_scopes where profile_id = o.id)
         and (v_test_partner
              or (o.role = 'customer'
                  and not exists (select 1 from public.orders where customer_id = o.id)
                  and not exists (select 1 from public.merchants where profile_id = o.id)
                  and not exists (select 1 from public.drivers where profile_id = o.id))) then
        update public.profiles set line_user_id = null where id = o.id;
      else
        insert into public.profile_link_attempts (line_user_id, ok) values (p_line_user_id, false);
        return jsonb_build_object('ok', false, 'reason', 'line_in_use', 'other_name', o.full_name, 'other_role', o.role);
      end if;
    end if;
    update public.profiles set line_user_id = p_line_user_id where id = t.id;
  end if;

  update public.profile_link_codes set used_at = now(), used_by_line_user_id = p_line_user_id where code = c.code;
  insert into public.profile_link_attempts (line_user_id, ok) values (p_line_user_id, true);
  insert into public.admin_actions (actor_id, target_id, action, note)
  values (t.id, t.id, 'profile.line_linked',
          left(format('ผูก LINE กับ %s (%s) ด้วยรหัส %s%s', t.full_name, t.role, c.code,
                      case when o.id is not null then ' · ปลด LINE จากบัญชีเดิม (ทดสอบ/ลูกค้าอัตโนมัติ) ' || o.full_name || ' ' || o.id else '' end), 1000));

  select name into v_tambon from public.tambons where id = t.tambon_id;
  select string_agg(name, ', ' order by name) into v_shops from public.merchants where profile_id = t.id;
  return jsonb_build_object('ok', true, 'role', t.role, 'full_name', t.full_name, 'tambon', v_tambon,
                            'shops', v_shops, 'approved', coalesce(t.approved, false));
end $function$
;
-- <<< line_link_profile(text,text)

-- >>> line_menu_context(text)
CREATE OR REPLACE FUNCTION public.line_menu_context(p_line_user_id text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select jsonb_build_object(
    'memory', coalesce((select m.notes from public.customer_memory m where m.line_user_id = p_line_user_id), ''),
    'status', jsonb_build_object(
      'open_tambons', (select coalesce(jsonb_agg(t.name order by t.name), '[]'::jsonb) from public.tambons t where t.is_active),
      'not_open_tambons', (select coalesce(jsonb_agg(t.name order by t.name), '[]'::jsonb) from public.tambons t where not t.is_active),
      'approved_merchants', (select count(*) from public.merchants m join public.profiles p on p.id = m.profile_id
        where not coalesce(m.is_test, false) and not coalesce(p.is_test, false) and coalesce(p.approved, false)),
      'open_merchants', (select count(*) from public.merchants m join public.profiles p on p.id = m.profile_id
        where not coalesce(m.is_test, false) and not coalesce(p.is_test, false) and coalesce(p.approved, false) and m.is_open),
      'menu_items', (select count(*) from public.menu_items mi join public.merchants m on m.id = mi.merchant_id
        where not coalesce(m.is_test, false) and coalesce(mi.is_available, true) and not coalesce(mi.is_hidden, false)),
      'approved_vehicles', (select coalesce(jsonb_object_agg(x.vt, x.n), '{}'::jsonb) from (
        select d.vehicle_type::text vt, count(*) n from public.drivers d join public.profiles p on p.id = d.profile_id
         where not coalesce(p.is_test, false) and coalesce(p.approved, false) group by 1) x),
      'drivers_online', (select count(*) from public.drivers d join public.profiles p on p.id = d.profile_id
         where d.is_online and not coalesce(p.is_test, false) and coalesce(p.approved, false)),
      'job_seekers', (select count(*) from public.job_seekers),
      'job_posts', (select count(*) from public.tambon_board_posts),
      'places', (select count(*) from public.places),
      'places_verified', (select count(*) from public.places where verified)
    ));
$function$
;
-- <<< line_menu_context(text)

-- >>> line_my_status(text)
CREATE OR REPLACE FUNCTION public.line_my_status(p_line_user_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  p record;
  d record;
  m_names text;
  o record;
  lines text[] := '{}';
  n int; rs record; sl_n int; sl_total numeric; py_n int; py_total numeric; ptb uuid; ptest boolean;
  orders jsonb := '[]'::jsonb;
  st text;
  pay text;
begin
  select id, role::text as role, full_name, approved, suspended_at
    into p from public.profiles
   where line_user_id = p_line_user_id
   limit 1;

  if p.id is null then
    if exists (select 1 from public.job_seekers where line_user_id = p_line_user_id) then
      return jsonb_build_object('linked', false, 'role', 'job_seeker',
        'text', 'ระบบได้รับข้อมูลสมัครงานของคุณแล้วครับ เมื่อมีนายจ้างในตำบลที่ตรงกับคุณ ทีมงานจะติดต่อกลับครับ');
    end if;
    return jsonb_build_object('linked', false, 'role', null,
      'text', 'ยังไม่พบบัญชีที่ผูกกับ LINE นี้ครับ ถ้าเป็นร้านค้าหรือไรเดอร์ พิมพ์ "ผูกบัญชี" ตามด้วยรหัสที่ได้จากตัวแทนตำบล หรือกดสั่งอาหารเพื่อเริ่มใช้งานครับ');
  end if;

  if p.suspended_at is not null then
    lines := lines || 'บัญชีของคุณถูกระงับชั่วคราว กรุณาติดต่อตัวแทนตำบลครับ'::text;
  elsif not p.approved then
    lines := lines || 'ใบสมัครของคุณยังรอตัวแทนตำบลตรวจและอนุมัติครับ'::text;
  end if;

  if p.role = 'driver' then
    select is_online, today_jobs, today_earn, location_updated_at into d
      from public.drivers where profile_id = p.id;
    if d is not null then
      lines := lines || format('สถานะรับงาน: %s · วันนี้ %s งาน รายได้ %s บาท',
        case when d.is_online then 'เปิดรับงาน' else 'ปิดรับงาน' end,
        coalesce(d.today_jobs, 0), coalesce(d.today_earn, 0)::numeric(12,0));
    end if;
  elsif p.role = 'merchant' then
    select string_agg(name || case when is_open then ' (เปิดร้าน)' else ' (ปิดร้าน)' end, ', ')
      into m_names from public.merchants where profile_id = p.id;
    if m_names is not null then
      lines := lines || ('ร้าน: ' || m_names);
    end if;
  end if;

  for o in
    select o2.*, public.order_customer_total(o2) as total,
           (select max(e.created_at) from public.order_events e where e.order_id = o2.id) as last_event_at
      from public.orders o2
     where (p.role = 'customer' and o2.customer_id = p.id)
        or (p.role = 'driver' and o2.driver_id = p.id and o2.status in ('accepted', 'in_progress'))
        or (p.role = 'merchant' and o2.status in ('pending', 'accepted', 'in_progress')
            and o2.merchant_id in (select id from public.merchants where profile_id = p.id))
     order by o2.created_at desc, o2.id desc
     limit 3
  loop
    st := case o.status::text
      when 'pending' then case when o.type = 'food' then 'รอร้านรับออเดอร์' else 'รอคนรับงาน' end
      when 'accepted' then 'รับงานแล้ว กำลังเตรียม'
      when 'in_progress' then 'กำลังไปส่ง'
      when 'delivered' then 'ส่งถึงแล้ว'
      when 'cancelled' then 'ยกเลิกแล้ว'
      else o.status::text end;
    pay := case
      when o.status = 'cancelled' then ''
      when o.customer_paid_at is not null then 'ชำระแล้ว'
      when o.payment_rejected_at is not null then 'สลิปไม่ผ่าน' || coalesce(': ' || o.payment_reject_reason, '')
      when o.slip_submitted_at is not null then 'ส่งสลิปแล้ว รอตรวจ'
      when o.payment_method like 'เงินสด%' then 'จ่ายเงินสดปลายทาง'
      else 'ยังไม่ชำระ' end;
    lines := lines || format('ออเดอร์ #%s (%s) %s%s%s',
      o.id, to_char(o.created_at at time zone 'Asia/Bangkok', 'DD/MM HH24:MI'), st,
      case when coalesce(o.total, 0) > 0 then format(' · %s บาท', o.total::numeric(12,0)) else '' end,
      case when pay <> '' then ' · ' || pay else '' end);
    orders := orders || jsonb_build_object('id', o.id, 'type', o.type, 'status', o.status,
      'status_th', st, 'payment_th', pay, 'total', o.total, 'created_at', o.created_at,
      'last_event_at', o.last_event_at);
  end loop;

  if jsonb_array_length(orders) = 0 then
    lines := lines || case p.role
      when 'driver' then 'ตอนนี้ไม่มีงานที่ค้างอยู่ครับ'
      when 'merchant' then 'ตอนนี้ไม่มีออเดอร์ที่ค้างอยู่ครับ'
      else 'ยังไม่มีออเดอร์ครับ' end;
  end if;

  -- อ่านอย่างเดียว: งานค้างตามบทบาท
  if p.approved and p.suspended_at is null then
    select pr.tambon_id, pr.is_test into ptb, ptest from public.profiles pr where pr.id = p.id;
    if p.role = 'merchant' then
      select count(*) into n from public.orders ord
       where ord.merchant_id in (select mer.id from public.merchants mer where mer.profile_id = p.id)
         and ord.status in ('pending', 'accepted', 'in_progress');
      lines := lines || format('งานค้างของร้านตอนนี้ %s รายการ', n);
    elsif p.role = 'driver' and coalesce((select dr.is_online from public.drivers dr where dr.profile_id = p.id), false) then
      select count(*) into n from public.orders ord
       where ord.tambon_id = ptb and ord.is_test = ptest and ord.status = 'pending' and ord.driver_id is null
         and (ord.type <> 'food' or ord.customer_paid_at is not null)
         and (ord.required_vehicle_type is null or ord.required_vehicle_type = (select dr.vehicle_type from public.drivers dr where dr.profile_id = p.id));
      lines := lines || format('งานที่รับได้ตอนนี้ในตำบล %s รายการ', n);
    end if;

    for rs in
      select tbn.id, tbn.name from public.tambons tbn
       where tbn.id = any (public.line_finance_tambons(p_line_user_id))
       order by tbn.name
    loop
      select count(*), coalesce(sum(public.order_customer_total(ord)), 0) into sl_n, sl_total
        from public.orders ord
       where ord.tambon_id = rs.id and not ord.is_test and ord.status <> 'cancelled'
         and ord.slip_submitted_at is not null and ord.customer_paid_at is null and ord.payment_rejected_at is null;
      select count(distinct st.payee_profile_id), coalesce(sum(st.amount), 0) into py_n, py_total
        from public.settlements st
       where st.tambon_id = rs.id and st.paid_out_at is null;
      if sl_n > 0 or py_n > 0 then lines := lines || format('ตำบล%s: สลิปรอตรวจ %s รายการ (%s บาท) · ค้างโอนผู้รับ %s ราย (%s บาท)',
        regexp_replace(rs.name, '^ตำบล', ''), sl_n, sl_total::numeric(12,0), py_n, py_total::numeric(12,0)); end if;
    end loop;
  end if;

  return jsonb_build_object('linked', true, 'role', p.role, 'approved', p.approved,
    'orders', orders, 'text', array_to_string(lines, E'\n'));
end;
$function$
;
-- <<< line_my_status(text)

-- >>> line_partner_flow(text,text)
CREATE OR REPLACE FUNCTION public.line_partner_flow(p_line_user_id text, p_arg text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare p public.profiles%rowtype; a jsonb; result jsonb; jobs jsonb; shop public.merchants%rowtype; payouts jsonb; hours jsonb;
  base constant text:='https://delivery-tambon-app-v3.vercel.app'; target bigint;
  txtout text; ctx jsonb; staff_lvl text; scope_ids uuid[]; n_total int; n_open int;
begin
  if coalesce(auth.role(),'')<>'service_role' then raise exception 'ไม่มีสิทธิ์' using errcode='42501'; end if;
  begin a:=coalesce(p_arg::jsonb,'{}'); exception when others then return jsonb_build_object('ok',false,'error','bad_action'); end;
  if a->>'action' in ('shop_query','shop_list','staff_shop','staff_rider') then return public.line_partner_ext(p_line_user_id,a); end if;
  select * into p from public.profiles where line_user_id=p_line_user_id;
  if a->>'action'='register' or p.id is null then
    return jsonb_build_object('ok',true,'view','partner','title','สมัครลูกค้าใหม่','text','สมัครครั้งเดียว เลือกตำบล ชื่อ และเบอร์ติดต่อจัดส่ง','links',jsonb_build_object('สมัครลูกค้า',base||'/liff/register'));
  end if;
  if p.suspended_at is not null then return jsonb_build_object('ok',false,'error','account_suspended'); end if;
  if a->>'action' in ('finance','payout_prompt','payout_sent') then
    return public.line_finance_flow(p_line_user_id,a);
  elsif a->>'action'='reject_shop_prompt' then
    if p.role<>'merchant' or not p.approved then return jsonb_build_object('ok',false,'error','not_approved'); end if;
    begin target:=(a->>'order_id')::bigint; exception when others then return jsonb_build_object('ok',false,'error','bad_action'); end;
    if not exists(select 1 from public.orders o join public.merchants m on m.id=o.merchant_id where o.id=target and m.profile_id=p.id
      and o.status='pending' and o.customer_paid_at is null and o.slip_submitted_at is null and o.driver_id is null) then
      return jsonb_build_object('ok',false,'error','contact_agent');
    end if;
    return jsonb_build_object('ok',true,'view','partner_reject_confirm','order_id',target);
  end if;
  if a->>'action' in ('accept_shop','ready','reject_shop','accept_driver','pickup','deliver') then
    begin
      result:=public.partner_order_action_core(p.id,(a->>'order_id')::bigint,a->>'action',(a->>'action_id')::uuid);
    exception when invalid_text_representation then return jsonb_build_object('ok',false,'error','bad_action'); end;
    return result||jsonb_build_object('view','partner_result');
  elsif a->>'action' in ('open_shop','close_shop') then
    if p.role<>'merchant' or not p.approved then return jsonb_build_object('ok',false,'error','not_approved'); end if;
    update public.merchants set is_open=(a->>'action'='open_shop') where profile_id=p.id;
    return jsonb_build_object('ok',found,'view','partner_result','text',case when a->>'action'='open_shop' then 'เปิดรับออเดอร์แล้ว (ตามเวลาร้านที่ตั้งไว้)' else 'พักรับออเดอร์ใหม่แล้ว งานเดิมยังทำต่อได้' end);
  elsif a->>'action'='set_hours' then
    if p.role<>'merchant' or not p.approved then return jsonb_build_object('ok',false,'error','not_approved'); end if;
    if a->>'mode'='off' then
      update public.merchants set hours_enabled=false where profile_id=p.id;
      return jsonb_build_object('ok',found,'view','partner_result','text','ปิดตารางเวลาแล้ว ใช้กดเปิด–พักรับงานด้วยมือ');
    end if;
    if coalesce(a->>'open','')='' or coalesce(a->>'close','')='' then return jsonb_build_object('ok',false,'error','bad_action'); end if;
    select jsonb_agg(jsonb_build_object('enabled',true,'open',a->>'open','close',a->>'close') order by n) into hours from generate_series(0,6) n;
    if not public.valid_shop_hours(hours) then return jsonb_build_object('ok',false,'error','bad_action'); end if;
    update public.merchants set opening_hours=hours, hours_enabled=true where profile_id=p.id;
    return jsonb_build_object('ok',found,'view','partner_result','text','ตั้งเวลาแล้ว ทุกวัน '||(a->>'open')||'–'||(a->>'close')||' (ร้านต้องกดเปิดร้านไว้ด้วย)');
  elsif a->>'action' in ('stock','item_on','item_off') then
    if p.role<>'merchant' or not p.approved then return jsonb_build_object('ok',false,'error','not_approved'); end if;
    select * into shop from public.merchants where profile_id=p.id limit 1;
    if a->>'action'<>'stock' then
      begin
        update public.menu_items set is_available=(a->>'action'='item_on') where id=(a->>'item_id')::uuid and merchant_id=shop.id;
      exception when invalid_text_representation then return jsonb_build_object('ok',false,'error','bad_action'); end;
    end if;
    select coalesce(jsonb_agg(jsonb_build_object('id',m.id,'name',m.name,'available',m.is_available) order by m.name),'[]') into jobs
      from (select * from public.menu_items where merchant_id=shop.id and not is_hidden order by name limit 20) m;
    return jsonb_build_object('ok',true,'view','stock','title','ของหมด / มีของ','items',jobs);
  elsif a->>'action' in ('go_online','go_offline') then
    if p.role<>'driver' or not p.approved then return jsonb_build_object('ok',false,'error','not_approved'); end if;
    update public.drivers set is_online=(a->>'action'='go_online'), updated_at=now() where profile_id=p.id;
    if not found then return jsonb_build_object('ok',false,'error','not_approved'); end if;
    return jsonb_build_object('ok',true,'view','partner_result','text',case when a->>'action'='go_online'
      then 'ออนไลน์แล้ว งานใหม่ในตำบลจะขึ้นใน งานไรเดอร์' else 'ออฟไลน์แล้ว ไม่รับงานใหม่ งานเดิมยังทำต่อได้' end);
  elsif a->>'action'='confirm_payout' then
    begin target:=(a->>'settlement_id')::bigint; exception when others then return jsonb_build_object('ok',false,'error','bad_action'); end;
    perform 1 from public.settlements where id=target and payee_profile_id=p.id and paid_out_at is not null for update;
    if not found then return jsonb_build_object('ok',false,'error','not_your_payout'); end if;
    update public.settlements set confirmed_at=now() where id=target and confirmed_at is null;
    return jsonb_build_object('ok',true,'view','partner_result','text','บันทึกว่าคุณตรวจพบเงินเข้าบัญชีแล้ว');
  end if;
  ctx:=public.line_staff_context(p_line_user_id);
  if coalesce((ctx->>'is_staff')::boolean,false) and coalesce(p.role::text,'') not in ('merchant','driver') and coalesce(a->>'action','home') in ('home','shop_status') then
    staff_lvl:=ctx->>'level';
    if staff_lvl not in ('superadmin','admin') then
      select array_agg(distinct x) into scope_ids from (select p.tambon_id as x where p.role='admin' and p.tambon_id is not null union all select s.tambon_id from public.admin_scopes s where s.profile_id=p.id and s.tambon_id is not null) q;
    end if;
    select count(*), count(*) filter (where public.shop_open_at(mm.is_open,mm.hours_enabled,mm.opening_hours)) into n_total, n_open
      from public.merchants mm where not mm.is_test and (staff_lvl in ('superadmin','admin') or mm.tambon_id=any(coalesce(scope_ids,'{}')));
    return jsonb_build_object('ok',true,'view','partner','role',coalesce(staff_lvl,p.role::text),'title','เช็กร้าน',
      'text','ร้านเปิดรับตอนนี้ '||n_open||' จาก '||n_total||' ร้าน'||E'\n'||'ถามได้เลย เช่น "ร้านแอน เปิดไหม"');
  end if;
  if p.role='merchant' and p.approved then
    select * into shop from public.merchants where profile_id=p.id limit 1;
    select coalesce(jsonb_agg(j),'[]') into jobs from (
      select o.id,o.status,o.merchant_accepted_at,o.food_ready_at,o.customer_paid_at,
        o.note,o.items_subtotal,o.dropoff,o.slip_submitted_at,o.driver_id,
        (select jsonb_agg(jsonb_build_object('name',oi.name,'qty',oi.qty)) from public.order_items oi where oi.order_id=o.id) items
      from public.orders o where o.merchant_id=shop.id and o.status in ('pending','accepted','in_progress') order by o.created_at limit 10
    ) j;
    select coalesce(jsonb_agg(j),'[]') into payouts from (select id,amount from public.settlements where payee_profile_id=p.id and paid_out_at is not null and confirmed_at is null order by paid_out_at limit 10) j;
    txtout:='ตอนนี้: '||case when not coalesce(shop.is_open,false) then 'ปิด (กดพักรับงานไว้)' when public.shop_open_at(shop.is_open,shop.hours_enabled,shop.opening_hours) then 'เปิดรับอยู่' else 'นอกเวลาเปิด' end
      ||E'\n'||'เวลา: '||public.shop_hours_text(shop.hours_enabled,shop.opening_hours)
      ||E'\n'||'ตั้งเวลาเอง: พิมพ์ "ตั้งเวลา 9:00-20:00"';
    return jsonb_build_object('ok',true,'view','partner','role','merchant','title','งานร้าน '||shop.name,'text',txtout,'jobs',jobs,'payouts',payouts,'shop_open',shop.is_open,
      'links',jsonb_build_object('ตั้งเวลา / เมนู',base||'/merchant','QR รับเงิน',base||'/account','ออเดอร์และเสียง',base||'/merchant/orders'));
  elsif p.role='driver' and p.approved then
    select coalesce(jsonb_agg(j),'[]') into jobs from (
      select o.id,o.status,o.driver_id,o.pickup,o.dropoff,o.delivery_fee,o.customer_paid_at from public.orders o
      where o.tambon_id=p.tambon_id and o.is_test=p.is_test and (
        (o.driver_id=p.id and o.status in ('accepted','in_progress')) or
        (o.status='pending' and o.driver_id is null and (o.type<>'food' or o.customer_paid_at is not null) and exists(select 1 from public.drivers dr where dr.profile_id=p.id and dr.is_online and (o.required_vehicle_type is null or dr.vehicle_type=o.required_vehicle_type))))
      order by (o.driver_id=p.id) desc nulls last,o.created_at limit 10
    ) j;
    select coalesce(jsonb_agg(j),'[]') into payouts from (select id,amount from public.settlements where payee_profile_id=p.id and paid_out_at is not null and confirmed_at is null order by paid_out_at limit 10) j;
    return jsonb_build_object('ok',true,'view','partner','role','driver','online',(select d.is_online from public.drivers d where d.profile_id=p.id),'title','งานไรเดอร์ในตำบลของคุณ','jobs',jobs,'payouts',payouts,
      'links',jsonb_build_object('ออนไลน์ / ตำแหน่ง / เสียง',base||'/driver','QR รับเงิน',base||'/account'));
  elsif coalesce((ctx->>'is_staff')::boolean,false) then
    return public.line_finance_flow(p_line_user_id,a);
  else
    return jsonb_build_object('ok',true,'view','partner','title','บัญชีลูกค้า','links',jsonb_build_object('เลือกอาหาร',base||'/liff','บัญชีของฉัน',base||'/account'));
  end if;
end $function$
;
-- <<< line_partner_flow(text,text)

-- >>> line_pwa_links(text)
CREATE OR REPLACE FUNCTION public.line_pwa_links(p_line_user_id text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  with base as (select 'https://delivery-tambon-app-v3.vercel.app' as url),
  t as (
    select t.id, t.slug, t.is_active,
           (case when t.name like 'ตำบล%' or t.name like 'แขวง%' then t.name
                 when coalesce(t.province, '') like 'กรุงเทพ%' then 'แขวง' || t.name
                 else 'ตำบล' || t.name end) as label,
           nullif(concat_ws(' ', t.district, t.province), '') as area
    from public.tambons t where t.slug is not null
  ),
  me as (select p.tambon_id from public.profiles p where p.line_user_id = p_line_user_id)
  select jsonb_build_object(
    'home', (select url || '/delivery' from base),
    'my', (select jsonb_build_object('slug', t.slug, 'label', t.label, 'area', t.area, 'active', t.is_active,
                                     'url', (select url from base) || '/t/' || t.slug)
             from t join me on me.tambon_id = t.id),
    'tambons', coalesce((select jsonb_agg(jsonb_build_object('slug', t.slug, 'label', t.label, 'area', t.area, 'active', t.is_active,
                                                             'url', (select url from base) || '/t/' || t.slug)
                                          order by t.is_active desc, t.label) from t), '[]'::jsonb)
  );
$function$
;
-- <<< line_pwa_links(text)

-- >>> line_shop_query(text,text)
CREATE OR REPLACE FUNCTION public.line_shop_query(p_line_user_id text, p_name text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare ctx jsonb; lvl text; staff boolean; scope uuid[]; pr record; qname text; lines text[]:='{}'; m record; i int;
begin
  qname:=btrim(coalesce(p_name,''));
  for i in 1..2 loop
    qname:=regexp_replace(qname,'^(?:ตอนนี้|วันนี้|พรุ่งนี้|คืนนี้|เช้านี้|ขอถาม(?:หน่อย)?(?:ว่า)?|อยากรู้(?:ว่า)?|สอบถาม(?:ว่า)?|ไม่ทราบว่า|ช่วย(?:ดู|เช็ก|เช็ค)?(?:ให้)?(?:หน่อย)?(?:ว่า)?)\s*','');
    qname:=regexp_replace(qname,'\s*(?:ตอนนี้|วันนี้|พรุ่งนี้|คืนนี้|ครับ|ค่ะ|คะ|จ้า|จ้ะ|นะ)$','');
  end loop;
  qname:=btrim(regexp_replace(qname,'^ร้าน\s*',''));
  -- ไม่ระบุชื่อร้าน หรือถามแบบรวม ("มีร้านไหน" "ร้านอะไรบ้าง") → รายชื่อร้านในตำบลของผู้ถาม
  if qname='' or qname ~ '^(มี|ตอนนี้|ใน|ตำบล|ร้าน|ไหน|อะไร|บ้าง|ทั้งหมด|ทุก|ที่|ยัง|อยู่|\s)*$' then
    return public.line_shop_list(p_line_user_id);
  end if;
  ctx:=public.line_staff_context(p_line_user_id);
  staff:=coalesce((ctx->>'is_staff')::boolean,false);
  lvl:=ctx->>'level';
  if staff and lvl not in ('superadmin','admin') then
    select id,role,tambon_id into pr from public.profiles where line_user_id=p_line_user_id limit 1;
    select array_agg(distinct x) into scope from (
      select pr.tambon_id as x where pr.role='admin' and pr.tambon_id is not null
      union all select s.tambon_id from public.admin_scopes s where s.profile_id=pr.id and s.tambon_id is not null) q;
  end if;
  for m in select mm.name, tb.name as tname, mm.is_open, mm.hours_enabled,
      public.shop_open_at(mm.is_open,mm.hours_enabled,mm.opening_hours) as live, public.shop_hours_text(mm.hours_enabled,mm.opening_hours) as hrs
    from public.merchants mm join public.tambons tb on tb.id=mm.tambon_id
    where not mm.is_test
      and (mm.name ilike '%'||qname||'%' or qname ilike '%'||btrim(regexp_replace(mm.name,'^ร้าน\s*',''))||'%')
      and (case when not staff then tb.is_active when lvl in ('superadmin','admin') then true else mm.tambon_id=any(coalesce(scope,'{}')) end)
    order by (mm.name ilike '%'||qname||'%') desc, mm.name limit 5 loop
    lines:=array_append(lines,m.name||' ('||m.tname||')'||E'\n'||'  ตอนนี้: '||case when not m.is_open then 'ปิดด้วยมือ' when m.live then 'เปิดรับอยู่' when m.hours_enabled then 'นอกเวลาเปิด' else 'เปิดอยู่' end||E'\n'||'  เวลา: '||m.hrs);
  end loop;
  if coalesce(array_length(lines,1),0)=0 then
    return jsonb_build_object('ok',true,'view','partner','title','เช็กร้าน','text','ไม่พบร้าน "'||qname||'"'||E'\n'||'ลองพิมพ์ชื่อสั้นลง เช่น "ร้านแอน เปิดไหม" หรือถาม "ร้านไหนเปิดอยู่บ้าง"');
  end if;
  return jsonb_build_object('ok',true,'view','partner','title','เช็กร้าน','text',array_to_string(lines,E'\n'));
end $function$
;
-- <<< line_shop_query(text,text)

-- >>> line_signup_customer(text,text,text,uuid)
CREATE OR REPLACE FUNCTION public.line_signup_customer(p_line_user_id text, p_name text, p_phone text, p_tambon_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare p public.profiles%rowtype; phone_no text;
begin
  if coalesce(p_line_user_id,'') !~ '^U[0-9a-f]{32}$' then return jsonb_build_object('ok',false,'error','line_login_required'); end if;
  if length(btrim(coalesce(p_name,''))) not between 2 and 100 then return jsonb_build_object('ok',false,'error','bad_name'); end if;
  phone_no:=regexp_replace(coalesce(p_phone,''),'[^0-9]','','g');
  if phone_no ~ '^0[0-9]{9}$' then phone_no:='66'||substr(phone_no,2); end if;
  if phone_no !~ '^66[0-9]{9}$' then return jsonb_build_object('ok',false,'error','bad_phone'); end if;
  if not exists(select 1 from public.tambons where id=p_tambon_id and is_active) then return jsonb_build_object('ok',false,'error','area_unavailable'); end if;
  perform pg_advisory_xact_lock(hashtextextended('line-signup-customer:'||p_line_user_id,0));
  select * into p from public.profiles where line_user_id=p_line_user_id for update;
  if p.id is not null and p.role<>'customer' then return jsonb_build_object('ok',false,'error','use_existing_account'); end if;
  if p.id is not null and p.suspended_at is not null then return jsonb_build_object('ok',false,'error','account_suspended'); end if;
  if p.id is not null then
    update public.profiles set full_name=btrim(p_name), phone=phone_no, tambon_id=p_tambon_id where id=p.id;
    return jsonb_build_object('ok',true,'updated',true,'tambon_id',p_tambon_id);
  end if;
  insert into public.profiles(id,role,full_name,phone,tambon_id,line_user_id)
    values(gen_random_uuid(),'customer',btrim(p_name),phone_no,p_tambon_id,p_line_user_id);
  return jsonb_build_object('ok',true,'updated',false,'tambon_id',p_tambon_id);
end $function$
;
-- <<< line_signup_customer(text,text,text,uuid)

-- >>> line_slip_target(text)
CREATE OR REPLACE FUNCTION public.line_slip_target(p_line_user_id text)
 RETURNS TABLE(profile_role text, order_id bigint, tambon_id uuid, tambon_slug text, total numeric, slip_state text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  with p as (
    select id, role::text as role from public.profiles
     where line_user_id = p_line_user_id
     limit 1
  )
  select p.role,
         o.id,
         o.tambon_id,
         t.slug,
         o.total,
         case when o.id is null then null
              when o.payment_rejected_at is not null then 'rejected'
              when o.slip_submitted_at is not null then 'submitted'
              else 'none' end
  from p
  left join lateral (
    select o2.id, o2.tambon_id, o2.payment_rejected_at, o2.slip_submitted_at,
           public.order_customer_total(o2) as total
      from public.orders o2
      join public.tambons t2 on t2.id = o2.tambon_id and t2.settlement_promptpay_id is not null
     where o2.customer_id = p.id
       and o2.status in ('pending', 'accepted', 'in_progress', 'delivered')
       and o2.customer_paid_at is null
     order by o2.created_at desc, o2.id desc
     limit 1
  ) o on true
  left join public.tambons t on t.id = o.tambon_id;
$function$
;
-- <<< line_slip_target(text)

-- >>> line_staff_context(text)
CREATE OR REPLACE FUNCTION public.line_staff_context(p_line_user_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  p record;
  lvl text;
  scope uuid[];
  global boolean := false;
  per_tambon jsonb;
begin
  select level into lvl from public.staff_line_accounts where line_user_id = p_line_user_id;
  select id, role::text as role, full_name, tambon_id, approved into p
    from public.profiles where line_user_id = p_line_user_id limit 1;

  if lvl is null and p.id is not null then
    if p.role = 'superadmin' then
      lvl := 'superadmin';
    elsif exists (select 1 from public.admin_scopes s where s.profile_id = p.id and s.tambon_id is null) then
      lvl := 'admin';
    elsif (p.role = 'admin' and coalesce(p.approved, false) and p.tambon_id is not null)
       or exists (select 1 from public.admin_scopes s where s.profile_id = p.id) then
      lvl := 'tambon_agent';
    end if;
  end if;

  if lvl is null then
    return jsonb_build_object('is_staff', false);
  end if;

  global := lvl in ('superadmin', 'admin');
  if global then
    select array_agg(id) into scope from public.tambons;
  else
    select array_agg(distinct x) into scope from (
      select p.tambon_id as x where p.role = 'admin' and p.tambon_id is not null
      union all
      select s.tambon_id from public.admin_scopes s where s.profile_id = p.id and s.tambon_id is not null
    ) q;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
      'tambon', t.name,
      'active', t.is_active,
      'orders_today', (select count(*) from public.orders o where o.tambon_id = t.id and not o.is_test
                         and o.created_at >= date_trunc('day', now() at time zone 'Asia/Bangkok') at time zone 'Asia/Bangkok'),
      'orders_open_by_status', (select coalesce(jsonb_object_agg(status, c), '{}'::jsonb) from (
                         select o.status, count(*) c from public.orders o where o.tambon_id = t.id and not o.is_test
                            and o.status in ('pending', 'accepted', 'in_progress') group by o.status) s),
      'orders_pending_over_15min', (select count(*) from public.orders o where o.tambon_id = t.id and not o.is_test
                         and o.status = 'pending' and o.created_at < now() - interval '15 minutes'),
      'slips_waiting_verify', (select count(*) from public.orders o where o.tambon_id = t.id and not o.is_test
                         and o.slip_submitted_at is not null and o.customer_paid_at is null and o.payment_rejected_at is null),
      'settlements_unpaid', (select jsonb_build_object('count', count(*), 'amount', coalesce(sum(amount), 0))
                         from public.settlements st where st.tambon_id = t.id and st.paid_out_at is null),
      'merchants', (select jsonb_build_object('total', count(*), 'open_now', count(*) filter (where m.is_open))
                         from public.merchants m where m.tambon_id = t.id and not m.is_test),
      'drivers_online', (select count(*) from public.drivers d join public.profiles dp on dp.id = d.profile_id
                         where dp.tambon_id = t.id and d.is_online and not dp.is_test),
      'pending_approvals', (select jsonb_object_agg(role, c) from (
                         select pp.role::text as role, count(*) c from public.profiles pp
                          where pp.tambon_id = t.id and not pp.approved and not pp.is_test group by pp.role) a),
      'complaints_open', (select count(*) from public.complaints c where c.tambon_id = t.id and not c.is_test
                         and c.status not in ('closed', 'resolved', 'rejected'))
    ) || public.staff_tambon_detail(t.id) || jsonb_build_object('agent_names', (
        select coalesce(jsonb_agg(ap.full_name order by ap.full_name,ap.id), '[]'::jsonb)
        from public.profiles ap
        where (ap.role='admin' and coalesce(ap.approved,false) and ap.tambon_id=t.id)
           or exists (select 1 from public.admin_scopes axs where axs.profile_id=ap.id and axs.tambon_id=t.id)
      )) order by t.name), '[]'::jsonb)
    into per_tambon
    from public.tambons t where t.id = any(coalesce(scope, '{}'));

  return jsonb_build_object(
    'is_staff', true,
    'level', lvl,
    'level_th', case lvl when 'superadmin' then 'ผู้ดูแลสูงสุด' when 'admin' then 'แอดมินกลาง' else 'ตัวแทนตำบล' end,
    'name', p.full_name,
    'generated_at', now(),
    'tambons', per_tambon,
    'web_applications_pending', case when global
      then (select count(*) from public.web_applications w where w.status = 'pending') end,
    'tambon_applications_pending', case when lvl = 'superadmin'
      then (select count(*) from public.tambon_applications ta where ta.status = 'pending') end,
    'tambon_applications', case when lvl = 'superadmin'
      then (select coalesce(jsonb_agg(jsonb_build_object('tambon', ta.tambon_name, 'district', ta.district, 'province', ta.province,
              'status', ta.status, 'created_at', ta.created_at, 'merchant_count', ta.merchant_count, 'driver_count', ta.driver_count,
              'deposit_received', ta.deposit_received_at is not null, 'review_note', ta.review_note) order by ta.created_at desc), '[]'::jsonb)
            from (select * from public.tambon_applications order by created_at desc limit 10) ta) end,
    'links', jsonb_build_object(
      'หน้าแอดมิน', 'https://delivery-tambon-app-v3.vercel.app/admin',
      'ออเดอร์ (แอดมิน)', 'https://delivery-tambon-app-v3.vercel.app/admin/orders',
      'อนุมัติร้าน/ไรเดอร์', 'https://delivery-tambon-app-v3.vercel.app/admin/approvals',
      'ตั้งค่าตำบล', 'https://delivery-tambon-app-v3.vercel.app/admin/settings',
      'ประกาศ/บอร์ดตำบล', 'https://delivery-tambon-app-v3.vercel.app/admin/board',
      'ขอเปิดตำบลใหม่', 'https://delivery-tambon-app-v3.vercel.app/apply-tambon',
      'สมัครร้านค้า/ไรเดอร์', 'https://delivery-tambon-app-v3.vercel.app/signup',
      'หน้าแรกบริการ', 'https://delivery-tambon-app-v3.vercel.app/delivery')
  );
end;
$function$
;
-- <<< line_staff_context(text)

-- >>> line_staff_headcount(text)
CREATE OR REPLACE FUNCTION public.line_staff_headcount(p_line_user_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_level text;
  v_result jsonb;
begin
  v_level := public.line_staff_level(p_line_user_id) ->> 'level';
  if v_level is null or v_level not in ('superadmin', 'admin') then
    return jsonb_build_object('allowed', false);
  end if;

  with people as (
    select p.id::text as key, p.role::text as role, p.tambon_id, sl.level as staff_level,
      exists (select 1 from public.admin_scopes s where s.profile_id = p.id and s.tambon_id is null) as national,
      exists (select 1 from public.admin_scopes s where s.profile_id = p.id) as any_scope
    from public.profiles p
    left join public.staff_line_accounts sl on sl.line_user_id = p.line_user_id
    where coalesce(p.approved, false)
      and p.suspended_at is null
      and not coalesce(p.is_test, false)
  ), unmatched as (
    select sl.line_user_id as key, null::text as role, null::uuid as tambon_id, sl.level as staff_level,
      false as national, false as any_scope
    from public.staff_line_accounts sl
    where not exists (select 1 from public.profiles p where p.line_user_id = sl.line_user_id)
  ), tiers as (
    select case
      when role = 'superadmin' or staff_level = 'superadmin' then 'superadmin'
      when national or staff_level = 'admin' then 'admin'
      when (role = 'admin' and tambon_id is not null) or any_scope then 'tambon_agent'
    end as tier
    from (select * from people union all select * from unmatched) all_people
  )
  select jsonb_build_object(
    'allowed', true,
    'superadmin', count(*) filter (where tier = 'superadmin'),
    'admin', count(*) filter (where tier = 'admin'),
    'tambon_agent', count(*) filter (where tier = 'tambon_agent'),
    'total', count(*) filter (where tier is not null)
  ) into v_result
  from tiers;

  return v_result;
end;
$function$
;
-- <<< line_staff_headcount(text)

-- >>> line_staff_level(text)
CREATE OR REPLACE FUNCTION public.line_staff_level(p_line_user_id text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select jsonb_build_object('level', coalesce(
    (select level from public.staff_line_accounts where line_user_id = p_line_user_id),
    (select case
       when p.role = 'superadmin' then 'superadmin'
       when exists (select 1 from public.admin_scopes s where s.profile_id = p.id and s.tambon_id is null) then 'admin'
       when (p.role = 'admin' and coalesce(p.approved, false) and p.tambon_id is not null)
         or exists (select 1 from public.admin_scopes s where s.profile_id = p.id) then 'tambon_agent'
     end
     from public.profiles p where p.line_user_id = p_line_user_id limit 1)
  ));
$function$
;
-- <<< line_staff_level(text)

-- >>> line_staff_resolve(text,text,text)
CREATE OR REPLACE FUNCTION public.line_staff_resolve(p_line_user_id text, p_text text, p_kind text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare sc jsonb; q text; toks text[]; res jsonb;
begin
  if p_kind='shop' then return public.line_staff_shop_resolve(p_line_user_id,p_text); end if;
  if p_kind<>'rider' then return jsonb_build_object('ok',false,'error','bad_action'); end if;
  sc:=public.line_staff_scope(p_line_user_id);
  if not (sc->>'staff')::boolean then return jsonb_build_object('ok',false,'error','not_staff'); end if;
  q:=regexp_replace(coalesce(p_text,''),'(ช่วย|ให้|ไรเดอร์|คนส่ง|คนขับ|ออนไลน์|ออฟไลน์|เปิด|ปิด|รับงาน|หยุด|งาน|หน่อย|ครับ|ค่ะ|คะ|นะ|จ้า|ตอนนี้|วันนี้|ก่อน|แล้ว|ได้|คุณ|พี่|น้อง|นาย|นาง|สาว)',' ','g');
  q:=btrim(regexp_replace(q,'\s+',' ','g'));
  toks:=array_remove(string_to_array(q,' '),'');
  if coalesce(array_length(toks,1),0)=0 then return jsonb_build_object('ok',true,'q','','matches','[]'::jsonb); end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',x.id,'name',x.full_name,'tambon',x.tname) order by x.full_name),'[]'::jsonb) into res from (
    select p.id, p.full_name, tb.name as tname from public.profiles p join public.drivers d on d.profile_id=p.id left join public.tambons tb on tb.id=p.tambon_id
    where p.role='driver' and p.approved and not p.is_test
      and ((sc->>'global')::boolean or p.tambon_id in (select (jsonb_array_elements_text(sc->'scope'))::uuid))
      and (select bool_and(p.full_name ilike '%'||t||'%') from unnest(toks) t)
    order by p.full_name limit 6) x;
  return jsonb_build_object('ok',true,'q',q,'matches',res);
end $function$
;
-- <<< line_staff_resolve(text,text,text)

-- >>> line_staff_rider_action(text,jsonb)
CREATE OR REPLACE FUNCTION public.line_staff_rider_action(p_line_user_id text, a jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare sc jsonb; p public.profiles%rowtype; op text:=a->>'op'; on_ boolean;
begin
  sc:=public.line_staff_scope(p_line_user_id);
  if not (sc->>'staff')::boolean then return jsonb_build_object('ok',false,'error','not_staff'); end if;
  if sc->>'profile_id' is null then return jsonb_build_object('ok',true,'view','partner_result','text','ทำไม่ได้: บัญชี LINE นี้ยังไม่มีโปรไฟล์ในระบบ'); end if;
  if op not in ('rider_online','rider_offline') then return jsonb_build_object('ok',false,'error','bad_action'); end if;
  begin select * into p from public.profiles where id=(a->>'driver_profile_id')::uuid and role='driver';
  exception when others then return jsonb_build_object('ok',false,'error','bad_action'); end;
  if p.id is null then return jsonb_build_object('ok',true,'view','partner_result','text','ไม่พบไรเดอร์นี้แล้ว'); end if;
  if not ((sc->>'global')::boolean or p.tambon_id in (select (jsonb_array_elements_text(sc->'scope'))::uuid)) then
    return jsonb_build_object('ok',true,'view','partner_result','text','ทำไม่ได้: ไรเดอร์นี้ไม่อยู่ในพื้นที่ที่คุณดูแล');
  end if;
  on_:=op='rider_online';
  if on_ and (p.suspended_at is not null or not p.approved) then
    return jsonb_build_object('ok',true,'view','partner_result','text','ทำไม่ได้: ไรเดอร์ '||p.full_name||' ยังไม่ได้รับอนุมัติหรือถูกระงับ');
  end if;
  update public.drivers set is_online=on_, updated_at=now() where profile_id=p.id;
  insert into public.admin_actions(actor_id,target_id,action,note)
  values ((sc->>'profile_id')::uuid, p.id, case when on_ then 'driver.online' else 'driver.offline' end,
          'LINE: '||case when on_ then 'ตั้งออนไลน์' else 'ตั้งออฟไลน์' end||' · ไรเดอร์ '||p.full_name);
  return jsonb_build_object('ok',true,'view','partner_result','text','ไรเดอร์ '||p.full_name||': '||case when on_ then 'ออนไลน์แล้ว รับงานใหม่ได้' else 'ออฟไลน์แล้ว ไม่รับงานใหม่ งานเดิมยังทำต่อได้' end);
end $function$
;
-- <<< line_staff_rider_action(text,jsonb)

-- >>> line_staff_scope(text)
CREATE OR REPLACE FUNCTION public.line_staff_scope(p_line_user_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare ctx jsonb; lvl text; pr record; scope uuid[];
begin
  ctx:=public.line_staff_context(p_line_user_id);
  if not coalesce((ctx->>'is_staff')::boolean,false) then return jsonb_build_object('staff',false); end if;
  lvl:=ctx->>'level';
  select id,role,tambon_id into pr from public.profiles where line_user_id=p_line_user_id limit 1;
  if lvl not in ('superadmin','admin') then
    select array_agg(distinct x) into scope from (
      select pr.tambon_id as x where pr.role='admin' and pr.tambon_id is not null
      union all select s.tambon_id from public.admin_scopes s where s.profile_id=pr.id and s.tambon_id is not null) q;
  end if;
  return jsonb_build_object('staff',true,'level',lvl,'global',lvl in ('superadmin','admin'),'profile_id',pr.id,'scope',to_jsonb(coalesce(scope,'{}')));
end $function$
;
-- <<< line_staff_scope(text)

-- >>> line_tambon_open_items(uuid)
CREATE OR REPLACE FUNCTION public.line_tambon_open_items(p_tambon uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  with t as (select * from public.tambons where id = p_tambon),
  shops as (
    select m.* from public.merchants m
      join public.profiles p on p.id = m.profile_id
     where m.tambon_id = p_tambon and not coalesce(m.is_test, false)
       and p.approved and p.suspended_at is null and p.line_user_id is not null
  ),
  agents as (
    select p.id from public.profiles p
     where p.approved and p.suspended_at is null and p.line_user_id is not null
       and (exists (select 1 from public.admin_scopes s where s.profile_id = p.id and s.tambon_id = p_tambon)
            or (p.role = 'admin' and p.tambon_id = p_tambon))
  ),
  drivers as (
    select p.id from public.profiles p
     where p.tambon_id = p_tambon and p.role = 'driver' and not coalesce(p.is_test, false)
       and p.approved and p.suspended_at is null and p.line_user_id is not null
  ),
  stocked as (
    select s.id from shops s
     where exists (select 1 from public.menu_items mi where mi.merchant_id = s.id and mi.is_available and not mi.is_hidden)
  )
  select jsonb_build_array(
    jsonb_build_object('key','agent','label','ตัวแทนผูก LINE แล้ว','pass', (select count(*) from agents) >= 1,
                       'detail', (select count(*) from agents)::text || ' คน'),
    jsonb_build_object('key','shop_menu','label','ร้านและเมนูพร้อมขาย','pass', (select count(*) from stocked) >= 1,
                       'detail', (select count(*) from stocked)::text || ' ร้าน'),
    jsonb_build_object('key','driver','label','ไรเดอร์อนุมัติและผูก LINE แล้ว','pass', (select count(*) from drivers) >= 1,
                       'detail', (select count(*) from drivers)::text || ' คน'),
    jsonb_build_object('key','shop_coords','label','พิกัดร้าน','pass', (select count(*) from shops where lat is not null and lng is not null) >= 1,
                       'detail', (select count(*) from shops where lat is not null and lng is not null)::text || ' ร้านมีพิกัด'),
    jsonb_build_object('key','shop_open','label','ร้านเปิดรับออเดอร์','pass', (select count(*) from shops where is_open) >= 1,
                       'detail', (select count(*) from shops where is_open)::text || ' ร้านเปิด'),
    jsonb_build_object('key','fee','label','ค่าส่งของตำบล','pass', exists (select 1 from t where delivery_fee_base is not null and delivery_fee_per_km is not null),
                       'detail', ''),
    jsonb_build_object('key','payout','label','บัญชีรับเงินของตำบล','pass', exists (select 1 from t where settlement_promptpay_id is not null and settlement_account_name is not null),
                       'detail', '')
  );
$function$
;
-- <<< line_tambon_open_items(uuid)

-- >>> line_targets_for_new_order(bigint)
CREATE OR REPLACE FUNCTION public.line_targets_for_new_order(p_order_id bigint)
 RETURNS TABLE(line_user_id text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select p.line_user_id
  from public.orders o
  join public.profiles p on p.tambon_id = o.tambon_id
  where o.id = p_order_id
    and p.role = 'driver'
    and coalesce(p.approved, false)
    and p.line_user_id is not null
    -- ไม่ส่งหาคนสั่งเอง เผื่อลูกค้าเป็นไรเดอร์ด้วย
    and p.id <> o.customer_id
    -- นโยบาย D28 ข้อ 4: ออเดอร์ทดสอบถึงไรเดอร์ทดสอบเท่านั้น ออเดอร์จริงไม่ถึงไรเดอร์ทดสอบ
    and p.is_test = o.is_test;
$function$
;
-- <<< line_targets_for_new_order(bigint)

-- >>> line_targets_for_tambon_admin(uuid)
CREATE OR REPLACE FUNCTION public.line_targets_for_tambon_admin(p_tambon_id uuid)
 RETURNS TABLE(line_user_id text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select distinct p.line_user_id
  from public.profiles p
  where p.line_user_id is not null
    and (
      (p.role = 'admin' and coalesce(p.approved, false) and p.tambon_id = p_tambon_id)
      or exists (select 1 from public.admin_scopes s
                  where s.profile_id = p.id
                    and (s.tambon_id = p_tambon_id or s.tambon_id is null))
    );
$function$
;
-- <<< line_targets_for_tambon_admin(uuid)

-- >>> line_whoami(text)
CREATE OR REPLACE FUNCTION public.line_whoami(p_line_user_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare p record; ctx jsonb;
begin
  select role::text as role, coalesce(approved,false) as approved, suspended_at is not null as suspended into p
    from public.profiles where line_user_id=p_line_user_id limit 1;
  ctx:=public.line_staff_context(p_line_user_id);
  return jsonb_build_object(
    'registered', p.role is not null,
    'role', coalesce(p.role,'none'),
    'approved', coalesce(p.approved,false),
    'suspended', coalesce(p.suspended,false),
    'merchant', coalesce(p.role='merchant' and p.approved,false),
    'driver', coalesce(p.role='driver' and p.approved,false),
    'staff', coalesce((ctx->>'is_staff')::boolean,false),
    'staff_level', ctx->>'level');
end $function$
;
-- <<< line_whoami(text)

-- >>> nova_boworn_summary()
CREATE OR REPLACE FUNCTION public.nova_boworn_summary()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_day timestamptz := date_trunc('day', now() at time zone 'Asia/Bangkok') at time zone 'Asia/Bangkok';
begin
  if not exists (select 1 from public.nova_readers r where r.profile_id = auth.uid()) then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  return jsonb_build_object(
    'generated_at', now(),
    'orders_today_by_status', (
      select coalesce(jsonb_object_agg(s.status, s.cnt), '{}'::jsonb)
      from (select status::text as status, count(*) as cnt
              from public.orders
             where not is_test and created_at >= v_day
             group by status) s
    ),
    'orders_all_by_status', (
      select coalesce(jsonb_object_agg(s.status, s.cnt), '{}'::jsonb)
      from (select status::text as status, count(*) as cnt
              from public.orders
             where not is_test
             group by status) s
    ),
    'slips_waiting_verify', (
      select count(*) from public.orders
       where not is_test
         and slip_submitted_at is not null
         and payment_verified_by is null
         and payment_rejected_at is null
         and status::text <> 'cancelled'
    ),
    'complaints_by_status', (
      select coalesce(jsonb_object_agg(s.status, s.cnt), '{}'::jsonb)
      from (select status, count(*) as cnt from public.complaints where not is_test group by status) s
    ),
    'tambon_applications_by_status', (
      select coalesce(jsonb_object_agg(s.status, s.cnt), '{}'::jsonb)
      from (select status, count(*) as cnt from public.tambon_applications group by status) s
    ),
    'merchants_pending_approval', (
      select count(*) from public.profiles
       where role = 'merchant' and approved = false and not is_test
    ),
    'drivers_pending_approval', (
      select count(*) from public.profiles
       where role = 'driver' and approved = false and not is_test
    ),
    'settlements_unpaid', (
      select jsonb_build_object('count', count(*), 'amount', coalesce(sum(amount), 0))
        from public.settlements
       where paid_out_at is null
    )
  );
end;
$function$
;
-- <<< nova_boworn_summary()

-- >>> orders_guard_delete()
CREATE OR REPLACE FUNCTION public.orders_guard_delete()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor  uuid;
  v_reason text := btrim(coalesce(current_setting('delivery.delete_reason', true), ''));
begin
  if coalesce(current_setting('delivery.allow_order_delete', true), '') <> 'on' then
    raise exception 'ห้ามลบออเดอร์ถาวร (นโยบาย D28 ข้อ 5) — ให้ยกเลิกพร้อมเหตุผลแทน หรือขออนุมัติเจ้าของ'
      using errcode = '42501';
  end if;

  v_actor := coalesce(auth.uid(),
                      nullif(current_setting('delivery.delete_actor', true), '')::uuid);
  if v_actor is null or not exists (
       select 1 from public.profiles p where p.id = v_actor and p.role = 'superadmin') then
    raise exception 'การลบออเดอร์ต้องระบุผู้อนุมัติที่เป็น superadmin (delivery.delete_actor)'
      using errcode = '42501';
  end if;
  if char_length(v_reason) < 10 then
    raise exception 'การลบออเดอร์ต้องมีเหตุผลอย่างน้อย 10 ตัวอักษร (delivery.delete_reason)'
      using errcode = '22023';
  end if;

  insert into public.admin_actions (actor_id, target_id, action, note)
  values (v_actor, null, 'order.delete',
          left(format('order #%s (%s, %s, is_test=%s) — %s',
                      old.id, old.type, old.status, old.is_test, v_reason), 1000));
  return old;
end;
$function$
;
-- <<< orders_guard_delete()

-- >>> partner_order_action_core(uuid,bigint,text,uuid)
CREATE OR REPLACE FUNCTION public.partner_order_action_core(p_actor uuid, p_order_id bigint, p_action text, p_action_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare p public.profiles%rowtype; o public.orders%rowtype; m public.merchants%rowtype;
begin
  select * into p from public.profiles where id=p_actor;
  if p.id is null or not p.approved or p.suspended_at is not null then return jsonb_build_object('ok',false,'error','not_approved'); end if;
  select * into o from public.orders where id=p_order_id for update;
  if not found then return jsonb_build_object('ok',false,'error','not_found'); end if;
  select * into m from public.merchants where id=o.merchant_id;
  if p_action in ('accept_shop','ready','reject_shop') then
    if p.role<>'merchant' or m.profile_id is distinct from p.id then return jsonb_build_object('ok',false,'error','not_your_shop'); end if;
    if o.status in ('cancelled','delivered','in_progress') then return jsonb_build_object('ok',false,'error','closed_order'); end if;
    if p_action='reject_shop' then
      if o.customer_paid_at is not null or o.slip_submitted_at is not null or o.driver_id is not null then
        return jsonb_build_object('ok',false,'error','contact_agent','text','ออเดอร์มีสลิป/รับเงิน/มอบหมายไรเดอร์แล้ว ให้ตัวแทนตรวจและจัดการคืนเงินก่อนยกเลิก');
      end if;
      update public.orders set status='cancelled' where id=o.id;
    elsif p_action='ready' then
      if o.customer_paid_at is null then return jsonb_build_object('ok',false,'error','payment_required'); end if;
      if o.food_ready_at is not null then return jsonb_build_object('ok',true,'duplicate',true); end if;
      update public.orders set merchant_accepted_at=coalesce(merchant_accepted_at,now()),food_ready_at=now() where id=o.id;
    else
      if o.merchant_accepted_at is not null then return jsonb_build_object('ok',true,'duplicate',true); end if;
      update public.orders set merchant_accepted_at=now() where id=o.id;
    end if;
  elsif p_action in ('accept_driver','pickup','deliver') then
    if p.role<>'driver' or p.tambon_id is distinct from o.tambon_id or p.is_test is distinct from o.is_test then return jsonb_build_object('ok',false,'error','not_driver'); end if;
    -- Serialize claims by this driver as well as by order, across browser/LINE callers.
    perform 1 from public.drivers where profile_id=p.id for update;
    if p_action='accept_driver' then
      if o.driver_id=p.id and o.status in ('accepted','in_progress','delivered') then return jsonb_build_object('ok',true,'duplicate',true); end if;
      if o.status<>'pending' or o.driver_id is not null or (o.type='food' and o.customer_paid_at is null) then return jsonb_build_object('ok',false,'error','job_not_ready'); end if;
      if not exists(select 1 from public.drivers d where d.profile_id=p.id and d.is_online
        and (o.required_vehicle_type is null or d.vehicle_type=o.required_vehicle_type)) then return jsonb_build_object('ok',false,'error','driver_offline'); end if;
      if (select count(*) from public.orders where driver_id=p.id and status in ('accepted','in_progress')) >= 3 then return jsonb_build_object('ok',false,'error','active_job'); end if; -- ไรเดอร์ถือได้สูงสุด 3 งานพร้อมกัน (12 ต.ค. 2569)
      update public.orders set driver_id=p.id,status='accepted' where id=o.id;
    else
      if o.driver_id is distinct from p.id then return jsonb_build_object('ok',false,'error','not_your_job'); end if;
      if o.status='delivered' or (p_action='pickup' and o.status='in_progress') then return jsonb_build_object('ok',true,'duplicate',true); end if;
      if (p_action='pickup' and o.status<>'accepted') or (p_action='deliver' and o.status<>'in_progress') then return jsonb_build_object('ok',false,'error','wrong_step'); end if;
      update public.orders set status=case when p_action='pickup' then 'in_progress'::public.order_status else 'delivered'::public.order_status end,
        delivered_at=case when p_action='deliver' then now() else delivered_at end where id=o.id;
    end if;
  else return jsonb_build_object('ok',false,'error','bad_action'); end if;
  -- The canonical order trigger may already have logged this status in this transaction.
  -- Append the action audit to that event; never insert the same (order,status,created_at) twice.
  update public.order_events set note=concat_ws(E'\n',nullif(note,''),'partner:'||p_action||' actor='||p.id||' action='||coalesce(p_action_id::text,''))
    where id=(select e.id from public.order_events e join public.orders ord on ord.id=e.order_id
      where e.order_id=o.id and e.status=ord.status and e.created_at=now() order by e.id desc limit 1);
  if not found then
    insert into public.order_events(order_id,status,note) select id,status,'partner:'||p_action||' actor='||p.id||' action='||coalesce(p_action_id::text,'') from public.orders where id=o.id;
  end if;
  return jsonb_build_object('ok',true,'order_id',o.id,'action',p_action);
end $function$
;
-- <<< partner_order_action_core(uuid,bigint,text,uuid)

-- >>> push_broadcast_targets()
CREATE OR REPLACE FUNCTION public.push_broadcast_targets()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth, 'kind', s.kind)), '[]'::jsonb)
    from public.push_subscriptions s join public.profiles p on p.id = s.profile_id
   where coalesce(p.approved, false) and p.suspended_at is null
$function$
;
-- <<< push_broadcast_targets()

-- >>> push_targets(bigint,text)
CREATE OR REPLACE FUNCTION public.push_targets(p_order_id bigint, p_event text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare o public.orders%rowtype; v_merchant_profile uuid; v_shop text; v_tambon text;
begin
  if p_event is null or p_event not in ('new', 'paid') then return jsonb_build_object('ok', false, 'reason', 'bad_event'); end if;
  select * into o from public.orders where id = p_order_id;
  if not found then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  select m.profile_id, m.name into v_merchant_profile, v_shop from public.merchants m where m.id = o.merchant_id;
  select t.name into v_tambon from public.tambons t where t.id = o.tambon_id;
  return jsonb_build_object(
    'ok', true,
    'order', jsonb_build_object('id', o.id, 'type', o.type::text, 'is_test', o.is_test, 'is_drill', o.is_drill, 'event', p_event, 'shop', v_shop, 'tambon', v_tambon),
    'targets', coalesce((
      select jsonb_agg(jsonb_build_object('id', s.id, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth, 'kind', s.kind))
        from public.push_subscriptions s
        join public.profiles p on p.id = s.profile_id
       where coalesce(p.approved, false) and p.suspended_at is null
         and p.id <> o.customer_id
         and (o.is_drill or p.is_test = o.is_test)
         and (s.endpoint not like 'fcm:%' or o.is_drill or o.is_test)
         and (
              (s.kind = 'merchant' and p.id = v_merchant_profile and (p_event = 'new' or o.type = 'food'))
           or (s.kind = 'agent' and p_event = 'new' and (
                 p.role = 'superadmin'
              or (p.role = 'admin' and p.tambon_id = o.tambon_id)
              or exists (select 1 from public.admin_scopes a where a.profile_id = p.id and a.tambon_id = o.tambon_id)))
           or (s.kind = 'driver' and p.role = 'driver' and p.tambon_id = o.tambon_id
               and ((p_event = 'new' and (o.type <> 'food' or o.customer_paid_at is not null)) or (p_event = 'paid' and o.type = 'food'))
               and exists (select 1 from public.drivers d where d.profile_id = p.id and d.is_online))
         )), '[]'::jsonb));
end $function$
;
-- <<< push_targets(bigint,text)

-- >>> register_line_customer(text,text,uuid)
CREATE OR REPLACE FUNCTION public.register_line_customer(p_name text, p_phone text, p_tambon_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare u uuid:=auth.uid(); line_id text; p public.profiles%rowtype; phone_no text;
begin
  if u is null then return jsonb_build_object('ok',false,'error','login_required'); end if;
  select raw_app_meta_data->>'line_user_id' into line_id from auth.users where id=u;
  if coalesce(line_id,'') !~ '^U[0-9a-f]{32}$' then return jsonb_build_object('ok',false,'error','line_login_required'); end if;
  if length(btrim(coalesce(p_name,''))) not between 2 and 100 then return jsonb_build_object('ok',false,'error','bad_name'); end if;
  phone_no:=regexp_replace(coalesce(p_phone,''),'[^0-9]','','g');
  if phone_no ~ '^0[0-9]{9}$' then phone_no:='66'||substr(phone_no,2); end if;
  if phone_no !~ '^66[0-9]{9}$' then return jsonb_build_object('ok',false,'error','bad_phone'); end if;
  if not exists(select 1 from public.tambons where id=p_tambon_id and is_active) then return jsonb_build_object('ok',false,'error','area_unavailable'); end if;
  perform pg_advisory_xact_lock(hashtextextended('customer-registration:'||u::text,0));
  select * into p from public.profiles where id=u for update;
  if p.id is not null and p.suspended_at is not null then return jsonb_build_object('ok',false,'error','account_suspended'); end if;
  if p.id is not null and p.line_user_id is not null and p.line_user_id<>line_id then
    return jsonb_build_object('ok',false,'error','identity_mismatch');
  end if;
  if exists(select 1 from public.profiles where line_user_id=line_id and id<>u) then
    return jsonb_build_object('ok',false,'error','identity_in_use');
  end if;
  if p.id is not null then
    update public.profiles set full_name=btrim(p_name), phone=phone_no, line_user_id=line_id,
      tambon_id=case when p.role='customer' then p_tambon_id else p.tambon_id end
      where id=u;
    return jsonb_build_object('ok',true,'tambon_id',p_tambon_id);
  end if;
  insert into public.profiles(id,role,full_name,phone,tambon_id,line_user_id)
    values(u,'customer',btrim(p_name),phone_no,p_tambon_id,line_id);
  return jsonb_build_object('ok',true,'tambon_id',p_tambon_id);
end $function$
;
-- <<< register_line_customer(text,text,uuid)

-- >>> shop_is_open(uuid)
CREATE OR REPLACE FUNCTION public.shop_is_open(p_merchant_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select coalesce((select public.shop_open_at(m.is_open,m.hours_enabled,m.opening_hours)
    from public.merchants m join public.profiles p on p.id=m.profile_id
    where m.id=p_merchant_id and p.approved and p.suspended_at is null
      and (not m.is_test or m.profile_id=auth.uid() or public.can_admin_tambon(m.tambon_id)
        or exists(select 1 from public.profiles me where me.id=auth.uid() and (me.is_test or me.llp_tester) and me.tambon_id=m.tambon_id)
        or coalesce(auth.role(),'')='service_role')),false);
$function$
;
-- <<< shop_is_open(uuid)

-- >>> staff_tambon_detail(uuid)
CREATE OR REPLACE FUNCTION public.staff_tambon_detail(p_tambon_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  with base as (select 'https://delivery-tambon-app-v3.vercel.app' as url),
  t as (select * from public.tambons where id = p_tambon_id),
  m as (
    select mm.id, mm.name, mm.is_open, (mm.lat is not null and mm.lng is not null) as has_gps,
           coalesce(pp.approved, false) as approved, (pp.line_user_id is not null) as has_line,
           (select count(*) from public.menu_items mi where mi.merchant_id = mm.id
             and coalesce(mi.is_available, true) and not coalesce(mi.is_hidden, false)) as menu_count
      from public.merchants mm left join public.profiles pp on pp.id = mm.profile_id
     where mm.tambon_id = p_tambon_id and not mm.is_test
  ),
  d as (
    select dp.full_name, d.vehicle_type::text as vehicle, d.is_online, coalesce(dp.approved, false) as approved,
           (dp.line_user_id is not null) as has_line, (dp.suspended_at is not null) as suspended
      from public.drivers d join public.profiles dp on dp.id = d.profile_id
     where dp.tambon_id = p_tambon_id and not dp.is_test
  ),
  a as (
    select distinct p.id, (p.line_user_id is not null) as has_line
      from public.profiles p
     where (p.role = 'admin' and coalesce(p.approved, false) and p.tambon_id = p_tambon_id)
        or exists (select 1 from public.admin_scopes s where s.profile_id = p.id and s.tambon_id = p_tambon_id)
  ),
  chk as (
    select jsonb_build_array(
      jsonb_build_object('item', 'เปิดบริการ (is_active)', 'ok', t.is_active),
      jsonb_build_object('item', 'ตั้ง PromptPay บัญชีกลางตำบล (รับโอนลูกค้า)', 'ok', t.settlement_promptpay_id is not null),
      jsonb_build_object('item', 'ตั้งค่าส่งพื้นฐาน', 'ok', t.delivery_fee_base is not null),
      jsonb_build_object('item', 'มีร้านค้าอนุมัติแล้วและมีเมนูอย่างน้อย 1 ร้าน', 'ok', exists (select 1 from m where approved and menu_count > 0)),
      jsonb_build_object('item', 'ร้านค้าปักหมุด GPS ครบ', 'ok', not exists (select 1 from m where not has_gps) and exists (select 1 from m)),
      jsonb_build_object('item', 'ร้านค้าผูก LINE (รับแจ้งออเดอร์)', 'ok', exists (select 1 from m where has_line)),
      jsonb_build_object('item', 'มีไรเดอร์อนุมัติแล้วและผูก LINE อย่างน้อย 1 คน', 'ok', exists (select 1 from d where approved and has_line and not suspended)),
      jsonb_build_object('item', 'มีตัวแทนตำบลผูก LINE (รับแจ้งเตือน/ยืนยันเงิน)', 'ok', exists (select 1 from a where has_line)),
      jsonb_build_object('item', 'ไม่ถูกระงับรับออเดอร์ (intake_blocked)', 'ok', not coalesce(t.intake_blocked, false))
    ) as items
    from t
  )
  select jsonb_build_object(
    'tambon', t.name, 'slug', t.slug, 'active', t.is_active, 'opened_at', t.opened_at,
    'intake_blocked_reason', t.intake_blocked_reason,
    'delivery_fee_base', t.delivery_fee_base, 'delivery_fee_per_km', t.delivery_fee_per_km, 'deposit_amount', t.deposit_amount,
    'readiness', (select items from chk),
    'missing', (select coalesce(jsonb_agg(e->>'item'), '[]'::jsonb) from chk, jsonb_array_elements(chk.items) e where not (e->>'ok')::boolean),
    'merchants', (select coalesce(jsonb_agg(jsonb_build_object('name', name, 'open', is_open, 'approved', approved,
                     'menu_items', menu_count, 'gps', has_gps, 'line', has_line) order by name), '[]'::jsonb) from (select * from m limit 30) mx),
    'drivers', (select coalesce(jsonb_agg(jsonb_build_object('name', full_name, 'vehicle', vehicle, 'online', is_online,
                     'approved', approved, 'line', has_line, 'suspended', suspended)), '[]'::jsonb) from (select * from d limit 30) dx),
    'agents', jsonb_build_object('total', (select count(*) from a), 'with_line', (select count(*) from a where has_line)),
    'public_page', (select url from base) || '/t/' || t.slug
  )
  from t;
$function$
;
-- <<< staff_tambon_detail(uuid)

-- >>> tambon_daily_stats()
CREATE OR REPLACE FUNCTION public.tambon_daily_stats()
 RETURNS TABLE(tambon_id uuid, tambon_name text, orders_today bigint, delivered_today bigint, pending_now bigint, drivers_online bigint, drivers_total bigint, merchants_open bigint, waiting_approval bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  with day_start as (
    select (date_trunc('day', (now() at time zone 'Asia/Bangkok')) at time zone 'Asia/Bangkok') as ts
  )
  select
    t.id,
    t.name,
    count(o.id) filter (where o.created_at >= (select ts from day_start)),
    count(o.id) filter (where o.created_at >= (select ts from day_start)
                          and o.status = 'delivered'),
    count(o.id) filter (where o.status = 'pending'),
    (select count(*) from public.drivers d
       join public.profiles dp on dp.id = d.profile_id
      where dp.tambon_id = t.id and d.is_online and coalesce(dp.approved, false) and not dp.is_test),
    (select count(*) from public.profiles dp
      where dp.tambon_id = t.id and dp.role = 'driver' and coalesce(dp.approved, false) and not dp.is_test),
    (select count(*) from public.merchants m
      where m.tambon_id = t.id and m.is_open and not m.is_test),
    (select count(*) from public.profiles ap
      where ap.tambon_id = t.id and not coalesce(ap.approved, false)
        and ap.role in ('driver', 'merchant') and not ap.is_test)
  from public.tambons t
  -- นโยบาย D28 ข้อ 4: ไม่นับออเดอร์ทดสอบ
  left join public.orders o on o.tambon_id = t.id and not o.is_test
  where t.is_active
  group by t.id, t.name
  order by t.name;
$function$
;
-- <<< tambon_daily_stats()

-- >>> vehicle_availability()
CREATE OR REPLACE FUNCTION public.vehicle_availability()
 RETURNS TABLE(vehicle_type vehicle_type, ready integer, offline integer, total integer)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select
    d.vehicle_type,
    count(*) filter (where p.approved and d.is_online)::int,
    count(*) filter (where p.approved and not d.is_online)::int,
    count(*) filter (where p.approved)::int
  from public.drivers d
  join public.profiles p on p.id = d.profile_id
  where p.role = 'driver'
    and p.tambon_id is not null
    and p.tambon_id = public.my_tambon_id()
  group by d.vehicle_type;
$function$
;
-- <<< vehicle_availability()

-- >>> message_flow(text,text)
CREATE OR REPLACE FUNCTION public.message_flow(p_user text, p_input text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_in text := btrim(coalesce(p_input, ''));
  v_prof record; v_sess public.message_sessions;
  v_hq boolean; v_scope uuid[]; v_agent boolean; v_role text; v_tambon uuid; v_tname text;
  v_parts text[]; v_act text; v_arg text; v_d jsonb; v_m public.messages; v_orig public.messages;
  v_to_label text; v_btns jsonb; v_warn boolean; v_ticket text; v_recips text[];
  v_push jsonb := '[]'::jsonb; v_text text; v_aud text[]; v_can boolean; v_nick text; v_real text;
  v_list text; v_res jsonb;
begin
  if v_in like 'msg|%' then
    v_parts := string_to_array(v_in, '|'); v_act := v_parts[2]; v_arg := v_parts[3];
  elsif v_in = 'ส่งข้อความ' then v_act := 'start';
  elsif v_in = 'ติดตามข้อความ' then v_act := 'mine';
  elsif v_in = 'กล่องข้อความ' then v_act := 'inbox';
  elsif v_in ~ '^ตั้งชื่อแสดง\s' then v_act := 'nick'; v_arg := btrim(regexp_replace(v_in, '^ตั้งชื่อแสดง\s*', ''));
  end if;

  select * into v_sess from public.message_sessions where line_user_id = p_user;

  -- สอนคำตอบ: superadmin พิมพ์ "สอนคำตอบ" หรือ "สอน" เปล่า ๆ แล้วได้วิธีสอนแบบสั้น (ไม่ใช่เรื่องข้อความ และจบร่างที่ค้างอยู่)
  if v_in in ('สอน','สอนคำตอบ') and (
       exists (select 1 from public.staff_line_accounts s where s.line_user_id = p_user and s.level = 'superadmin')
    or exists (select 1 from public.profiles p where p.line_user_id = p_user and p.role = 'superadmin')) then
    update public.message_sessions set step = null, draft = '{}'::jsonb, updated_at = now() where line_user_id = p_user;
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text',
      'สอนคำตอบผ่าน LINE' || E'\n' ||
      'พิมพ์: สอนคำตอบ : คำถาม/คำตอบ' || E'\n' ||
      'ตัวอย่าง: สอนคำตอบ : ตลาดนัดวันไหน/ตลาดนัดเปิดทุกวันพุธ 16:00-20:00' || E'\n' ||
      'คำตอบที่สอนจะรออนุมัติ กดอนุมัติในการ์ดที่บอทส่งกลับ' || E'\n' ||
      'ดูรายการที่รอสอน: พิมพ์ คำถามรอสอน'));
  end if;

  -- ร่างข้อความที่ค้างอยู่ (พิมพ์เรื่อง/ตอบ/เหตุผล) ต้องไม่กลืนคำสั่งของบริการอื่น เช่น "เพิ่มสินค้า":
  -- จบร่างเดิมแล้วคืน handled=false ให้ LINE OA หลักทำงานตามปกติ
  if v_sess.step is not null and v_act is null and public._is_service_command(p_user, v_in) then
    update public.message_sessions set step = null, draft = '{}'::jsonb, updated_at = now() where line_user_id = p_user;
    return jsonb_build_object('ok', true, 'handled', false);
  end if;

  if v_act is null and (v_in like 'dir|%' or v_sess.step = 'await_dnote') then
    return public.directive_flow(p_user, p_input);
  end if;

  if v_act is null then
    if v_in = 'ยกเลิก' and v_sess.step is not null then v_act := 'cancel';
    elsif v_sess.step in ('await_text','await_reply') and v_in <> '' then v_act := 'text'; v_arg := v_in;
    else return jsonb_build_object('ok', true, 'handled', false);
    end if;
  end if;

  insert into public.message_sessions(line_user_id) values (p_user) on conflict do nothing;
  select * into v_sess from public.message_sessions where line_user_id = p_user;
  select p.id, p.role::text as role, p.full_name, p.tambon_id, p.approved, coalesce(p.is_test, false) as is_test
    into v_prof from public.profiles p where p.line_user_id = p_user limit 1;
  if v_prof.id is null then
    return jsonb_build_object('ok', true, 'handled', true,
      'reply', jsonb_build_object('text', 'ยังไม่พบบัญชีของคุณ กรุณาผูกบัญชี LINE กับร้าน/ไรเดอร์ หรือเลือกตำบลก่อนใช้ส่งข้อความ ค่ะ'));
  end if;

  v_hq := v_prof.role = 'superadmin'
       or exists (select 1 from public.staff_line_accounts s where s.line_user_id = p_user and s.level in ('superadmin','admin'))
       or exists (select 1 from public.admin_scopes s where s.profile_id = v_prof.id and s.tambon_id is null);
  v_scope := array(select x from (
      select v_prof.tambon_id as x where v_prof.role = 'admin' and coalesce(v_prof.approved, false)
      union select s.tambon_id from public.admin_scopes s where s.profile_id = v_prof.id) q where x is not null);
  v_agent := not v_hq and cardinality(v_scope) > 0;
  v_role := case when v_hq then 'hq' when v_agent then 'agent'
                 when v_prof.role in ('customer','merchant','driver') then v_prof.role else 'customer' end;
  v_tambon := coalesce(v_prof.tambon_id, v_scope[1]);
  select regexp_replace(t.name, '^ตำบล', '') into v_tname from public.tambons t where t.id = v_tambon;
  v_d := v_sess.draft;

  if v_act = 'nick' then
    if v_arg = '' or char_length(v_arg) > 30 then
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'พิมพ์ ตั้งชื่อแสดง ตามด้วยชื่อที่ต้องการ (ไม่เกิน 30 ตัวอักษร) เช่น ตั้งชื่อแสดง ป้าบุญ'));
    end if;
    update public.message_sessions set nickname = v_arg, updated_at = now() where line_user_id = p_user;
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object(
      'text', 'ตั้งชื่อที่แสดงเป็น "' || v_arg || '" แล้ว' || case when v_sess.show_real then ' (จะแสดงชื่อจริงต่อท้ายด้วย)' else '' end,
      'buttons', jsonb_build_array(
        jsonb_build_object('label', case when v_sess.show_real then 'ซ่อนชื่อจริง' else 'แสดงชื่อจริงด้วย' end, 'data', 'msg|real|' || case when v_sess.show_real then 'off' else 'on' end))));
  end if;

  if v_act = 'real' then
    update public.message_sessions set show_real = (v_arg = 'on'), updated_at = now() where line_user_id = p_user;
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', case when v_arg = 'on' then 'จะแสดงชื่อจริงต่อท้ายชื่อที่ตั้ง' else 'จะแสดงเฉพาะชื่อที่ตั้ง' end));
  end if;

  if v_act = 'start' then
    update public.message_sessions set step = null, draft = '{}', updated_at = now() where line_user_id = p_user;
    v_btns := case v_role
      when 'hq' then jsonb_build_array(jsonb_build_object('label', 'ส่งถึงตัวแทนตำบล', 'data', 'msg|pick|agent'), jsonb_build_object('label', 'โพสต์ประกาศ', 'data', 'msg|pick|announce'))
      when 'agent' then jsonb_build_array(jsonb_build_object('label', 'ส่งถึงทีมบวรไทย', 'data', 'msg|pick|hq'))
      else jsonb_build_array(jsonb_build_object('label', 'ตัวแทนตำบลของฉัน', 'data', 'msg|pick|agent'), jsonb_build_object('label', 'ทีมบวรไทย', 'data', 'msg|pick|hq')) end;
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ต้องการส่งข้อความถึงใคร', 'buttons', v_btns));
  end if;

  if v_act = 'pick' then
    if v_arg = 'hq' and v_role <> 'hq' then
      v_d := jsonb_build_object('kind', 'tambon_to_hq');
    elsif v_arg = 'agent' and v_role in ('customer','merchant','driver') then
      if v_tambon is null then
        return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ยังไม่ได้เลือกตำบล กรุณาเลือกตำบลก่อนส่งข้อความ'));
      end if;
      v_d := jsonb_build_object('kind', 'in_tambon', 'to_tambon', v_tambon);
    elsif v_arg = 'agent' and v_role = 'hq' then
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'เลือกตำบลปลายทาง',
        'buttons', coalesce((select jsonb_agg(jsonb_build_object('label', t.name, 'data', 'msg|pick|t:' || t.slug) order by t.name)
                              from public.tambons t where t.is_active and t.slug is not null), '[]'::jsonb)));
    elsif v_arg like 't:%' and v_role = 'hq' then
      if not exists (select 1 from public.tambons t where t.slug = substr(v_arg, 3) and t.is_active) then
        return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ไม่พบตำบลนี้'));
      end if;
      v_d := jsonb_build_object('kind', 'hq_to_tambon', 'to_tambon', (select t.id from public.tambons t where t.slug = substr(v_arg, 3)));
    elsif v_arg = 'announce' and v_role = 'hq' then
      update public.message_sessions set step = 'await_audience', draft = jsonb_build_object('kind', 'announce'), updated_at = now() where line_user_id = p_user;
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ประกาศถึงใคร',
        'buttons', jsonb_build_array(
          jsonb_build_object('label', 'ทุกคน', 'data', 'msg|aud|all'), jsonb_build_object('label', 'ลูกค้า', 'data', 'msg|aud|customer'),
          jsonb_build_object('label', 'ร้านค้า', 'data', 'msg|aud|merchant'), jsonb_build_object('label', 'ไรเดอร์', 'data', 'msg|aud|driver'),
          jsonb_build_object('label', 'ตัวแทนตำบล', 'data', 'msg|aud|agent'))));
    else
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ตัวเลือกนี้ใช้ไม่ได้กับบทบาทของคุณ พิมพ์ ส่งข้อความ เพื่อเริ่มใหม่'));
    end if;
    update public.message_sessions set step = 'await_text', draft = v_d, updated_at = now() where line_user_id = p_user;
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'พิมพ์เรื่องที่ต้องการแจ้ง (ไม่เกิน 500 ตัวอักษร) หรือพิมพ์ ยกเลิก'));
  end if;

  if v_act = 'aud' then
    if v_role <> 'hq' or v_sess.step is distinct from 'await_audience' or v_arg not in ('all','customer','merchant','driver','agent') then
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'พิมพ์ ส่งข้อความ เพื่อเริ่มใหม่'));
    end if;
    update public.message_sessions set step = 'await_text', draft = v_d || jsonb_build_object('audience', jsonb_build_array(v_arg)), updated_at = now() where line_user_id = p_user;
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'พิมพ์ข้อความประกาศ (ไม่เกิน 500 ตัวอักษร) หรือพิมพ์ ยกเลิก'));
  end if;

  if v_act = 'text' then
    if char_length(v_arg) > 500 then
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ข้อความยาว ' || char_length(v_arg) || ' ตัวอักษร เกิน 500 กรุณาย่อแล้วพิมพ์ใหม่'));
    end if;
    v_warn := v_arg ~ '(0[0-9]{8,9}|[0-9]{13})';
    v_d := v_d || jsonb_build_object('body', v_arg);
    update public.message_sessions set step = 'confirm', draft = v_d, updated_at = now() where line_user_id = p_user;
    v_to_label := case coalesce(v_d ->> 'kind', 'reply')
      when 'in_tambon' then 'ตัวแทนตำบล' || coalesce(v_tname, '')
      when 'tambon_to_hq' then 'ทีมบวรไทย'
      when 'hq_to_tambon' then 'ตัวแทนตำบล' || coalesce((select regexp_replace(t.name, '^ตำบล', '') from public.tambons t where t.id = (v_d ->> 'to_tambon')::uuid), '')
      when 'announce' then 'ประกาศถึง: ' || (select string_agg(case a when 'all' then 'ทุกคน' else public._msg_role_th(a) end, ', ') from jsonb_array_elements_text(v_d -> 'audience') a)
      else 'ผู้ที่เกี่ยวข้องกับเรื่อง ' || (v_d ->> 'reply_ticket') end;
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object(
      'text', 'ตรวจก่อนส่ง' || E'\nถึง: ' || v_to_label || E'\nจาก: ' || coalesce(v_sess.nickname, v_prof.full_name, 'ไม่ระบุชื่อ')
              || coalesce(' · ตำบล' || v_tname, '') || ' · ' || public._msg_role_th(v_role) || E'\n\n' || v_arg
              || case when v_warn then E'\n\n⚠ ข้อความมีตัวเลขที่คล้ายเบอร์โทรหรือเลขบัตร ตรวจอีกครั้งว่าต้องการส่งจริง' else '' end,
      'buttons', jsonb_build_array(jsonb_build_object('label', 'ส่ง', 'data', 'msg|send'), jsonb_build_object('label', 'แก้ไข', 'data', 'msg|edit'), jsonb_build_object('label', 'ยกเลิก', 'data', 'msg|cancel'))));
  end if;

  if v_act = 'edit' then
    update public.message_sessions set step = case when v_d ? 'reply_ticket' then 'await_reply' else 'await_text' end, updated_at = now() where line_user_id = p_user;
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'พิมพ์ข้อความใหม่ได้เลย'));
  end if;

  if v_act = 'cancel' then
    if v_arg is not null and v_arg like 'MSG-%' then
      update public.messages set status = 'cancelled', updated_at = now()
       where ticket_no = v_arg and from_profile_id = v_prof.id and status = 'sent' and kind <> 'announce' returning * into v_m;
      if v_m.id is null then
        return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ยกเลิกไม่ได้ เพราะผู้รับเปิดอ่านหรือรับเรื่องไปแล้ว'));
      end if;
      insert into public.message_events(message_id, event, actor_profile_id, actor_role, actor_tambon_id) values (v_m.id, 'cancelled', v_prof.id, v_role, v_tambon);
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ยกเลิกเรื่อง ' || v_arg || ' แล้ว'));
    end if;
    update public.message_sessions set step = null, draft = '{}', updated_at = now() where line_user_id = p_user;
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ยกเลิกแล้ว'));
  end if;

  if v_act = 'send' then
    if v_sess.step is distinct from 'confirm' or coalesce(v_d ->> 'body', '') = '' then
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ไม่มีข้อความรอส่ง พิมพ์ ส่งข้อความ เพื่อเริ่มใหม่'));
    end if;
    if v_role <> 'hq' and (select count(*) from public.messages x where x.from_profile_id = v_prof.id and x.created_at > now() - interval '24 hours') >= 10 then
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'วันนี้ส่งครบ 10 เรื่องแล้ว กรุณารอพรุ่งนี้ หรือแจ้งทีมบวรไทย'));
    end if;
    v_nick := v_sess.nickname;
    v_real := case when v_nick is null or v_sess.show_real then v_prof.full_name end;

    if v_d ? 'reply_ticket' then
      select * into v_orig from public.messages where ticket_no = v_d ->> 'reply_ticket' for update;
      v_can := (v_role = 'hq' and v_orig.kind in ('tambon_to_hq','in_tambon'))
            or (v_role = 'agent' and v_orig.to_tambon_id = any (v_scope) and v_orig.kind in ('in_tambon','hq_to_tambon'))
            or v_orig.from_profile_id = v_prof.id;
      if v_orig.id is null or v_orig.status in ('draft','closed','cancelled') or not coalesce(v_can,false) then
        update public.message_sessions set step=null, draft='{}', updated_at=now() where line_user_id=p_user;
        return jsonb_build_object('ok',true,'handled',true,'reply',jsonb_build_object('text','ส่งคำตอบไม่ได้ เรื่องปิดหรือยกเลิกแล้ว หรือคุณไม่มีสิทธิ์ในเรื่องนี้'));
      end if;
      insert into public.message_events(message_id, event, actor_profile_id, actor_role, actor_tambon_id, note)
        values (v_orig.id, 'replied', v_prof.id, v_role, v_tambon, v_d ->> 'body');
      if v_orig.from_profile_id is distinct from v_prof.id then
        update public.messages set status = 'replied', updated_at = now() where id = v_orig.id;
        v_recips := array(select p.line_user_id from public.profiles p where p.id = v_orig.from_profile_id and p.line_user_id is not null);
      else
        update public.messages set updated_at = now() where id = v_orig.id;
        v_recips := public._msg_recipients(v_orig);
      end if;
      v_text := 'ตอบกลับเรื่อง ' || v_orig.ticket_no || E'\nจาก: ' || coalesce(v_nick || coalesce(' (' || v_real || ')', ''), v_real, 'ไม่ระบุชื่อ')
                || coalesce(' · ตำบล' || v_tname, ' · บวรไทย') || ' · ' || public._msg_role_th(v_role) || E'\n\n' || (v_d ->> 'body');
      v_push := jsonb_build_array(jsonb_build_object('to', to_jsonb(array_remove(v_recips, p_user)), 'text', v_text,
        'buttons', jsonb_build_array(jsonb_build_object('label', 'ตอบ', 'data', 'msg|reply|' || v_orig.ticket_no))));
      v_ticket := v_orig.ticket_no;
    else
      v_ticket := 'MSG-' || lpad(nextval('public.messages_ticket_seq')::text, 4, '0');
      insert into public.messages(ticket_no, kind, from_profile_id, from_tambon_id, from_role, from_nickname, from_real_name,
                                  to_tambon_id, to_hq, audience, category, body, status, is_test)
      values (v_ticket, v_d ->> 'kind', v_prof.id, case when v_role = 'hq' then null else v_tambon end, v_role, v_nick, v_real,
              nullif(v_d ->> 'to_tambon', '')::uuid, (v_d ->> 'kind') = 'tambon_to_hq',
              coalesce(array(select jsonb_array_elements_text(v_d -> 'audience')), '{}'),
              case when (v_d ->> 'kind') = 'announce' then 'announce' else 'ask' end, v_d ->> 'body', 'sent', v_prof.is_test)
      returning * into v_m;
      insert into public.message_events(message_id, event, actor_profile_id, actor_role, actor_tambon_id) values (v_m.id, 'sent', v_prof.id, v_role, v_tambon);

      if v_m.kind = 'announce' then
        v_aud := v_m.audience;
        v_recips := array(select p.line_user_id from public.profiles p
          where p.line_user_id is not null and p.line_user_id <> p_user and coalesce(p.is_test, false) = v_prof.is_test
            and ('all' = any (v_aud)
                 or (p.role::text = any (v_aud) and p.role in ('customer','merchant','driver'))
                 or ('agent' = any (v_aud) and ((p.role = 'admin' and coalesce(p.approved, false) and p.tambon_id is not null)
                                                or exists (select 1 from public.admin_scopes s where s.profile_id = p.id)))));
        if coalesce(cardinality(v_recips), 0) > 50 then
          delete from public.messages where id = v_m.id;
          return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text',
            'ประกาศนี้จะส่งถึง ' || cardinality(v_recips) || ' คน เกินที่อนุญาต 50 คนต่อครั้ง (กันโควตา LINE 300 ข้อความ/เดือน) กรุณาเลือกผู้รับเป็นบางประเภท หรือพิมพ์ ยกเลิก'));
        end if;
        v_text := 'ประกาศจากทีมบวรไทย' || E'\nเลขเรื่อง: ' || v_ticket || E'\n\n' || v_m.body;
        v_push := jsonb_build_array(jsonb_build_object('to', to_jsonb(v_recips), 'text', v_text));
      else
        v_recips := array_remove(public._msg_recipients(v_m), p_user);
        v_text := 'ข้อความใหม่' || E'\nจาก: ' || public._msg_label(v_m)
                  || E'\nถึง: ' || case v_m.kind when 'tambon_to_hq' then 'ทีมบวรไทย' else 'ตัวแทนตำบล' || coalesce((select regexp_replace(t.name, '^ตำบล', '') from public.tambons t where t.id = v_m.to_tambon_id), '') end
                  || E'\nเลขเรื่อง: ' || v_ticket || E'\n\n' || v_m.body;
        v_push := jsonb_build_array(jsonb_build_object('to', to_jsonb(v_recips), 'text', v_text,
          'buttons', jsonb_build_array(jsonb_build_object('label', 'รับเรื่อง', 'data', 'msg|accept|' || v_ticket),
                                       jsonb_build_object('label', 'ตอบ', 'data', 'msg|reply|' || v_ticket)
                                       ) || case when v_m.kind = 'in_tambon' then jsonb_build_array(jsonb_build_object('label', 'ส่งต่อบวรไทย', 'data', 'msg|fwd|' || v_ticket)) else '[]'::jsonb end));
      end if;
    end if;

    update public.message_sessions set step = null, draft = '{}', updated_at = now() where line_user_id = p_user;
    return jsonb_build_object('ok', true, 'handled', true, 'ticket', v_ticket,
      'reply', jsonb_build_object('text', 'ส่งแล้ว เลขเรื่อง ' || v_ticket || case when v_m.kind = 'announce' then ' ถึง ' || coalesce(cardinality(v_recips), 0) || ' คน' else '' end || case when coalesce(cardinality(v_recips), 0) = 0 then E'\n⚠ ยังไม่มีผู้รับที่ผูก LINE ไว้ ระบบจะแจ้งทีมบวรไทยหากไม่มีใครรับใน 24 ชม.' else '' end || E'\nพิมพ์ ติดตามข้อความ เพื่อดูสถานะ',
                                  'buttons', case when v_m.kind = 'announce' then '[]'::jsonb else jsonb_build_array(jsonb_build_object('label', 'ยกเลิกเรื่องนี้', 'data', 'msg|cancel|' || v_ticket)) end),
      'push', case when coalesce(cardinality(v_recips), 0) = 0 then '[]'::jsonb else v_push end);
  end if;

  if v_act in ('accept','reply','fwd') then
    select * into v_m from public.messages where ticket_no = v_arg for update;
    if v_m.id is null then
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ไม่พบเรื่อง ' || coalesce(v_arg, '')));
    end if;
    v_can := (v_role = 'hq' and v_m.kind in ('tambon_to_hq','in_tambon'))
          or (v_role = 'agent' and v_m.to_tambon_id = any (v_scope) and v_m.kind in ('in_tambon','hq_to_tambon'));
    if v_act = 'reply' and not v_can and v_m.from_profile_id is distinct from v_prof.id then
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'คุณไม่ได้เกี่ยวข้องกับเรื่องนี้'));
    elsif v_act <> 'reply' and not v_can then
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'คุณไม่มีสิทธิ์จัดการเรื่องนี้'));
    end if;

    if v_act = 'reply' then
      if v_m.status in ('draft','closed','cancelled') then
        return jsonb_build_object('ok',true,'handled',true,'reply',jsonb_build_object('text','เรื่องนี้ปิดหรือยกเลิกแล้ว ไม่สามารถตอบกลับได้'));
      end if;
      update public.message_sessions set step = 'await_reply', draft = jsonb_build_object('reply_ticket', v_m.ticket_no), updated_at = now() where line_user_id = p_user;
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'พิมพ์ข้อความตอบเรื่อง ' || v_m.ticket_no || ' หรือพิมพ์ ยกเลิก'));
    end if;

    if v_act = 'accept' then
      if v_m.status not in ('sent','read','forwarded','overdue') then
        return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'เรื่องนี้สถานะ "' || public._msg_status_th(v_m.status) || '" แล้ว'));
      end if;
      update public.messages set status = 'accepted', updated_at = now() where id = v_m.id;
      insert into public.message_events(message_id, event, actor_profile_id, actor_role, actor_tambon_id) values (v_m.id, 'accepted', v_prof.id, v_role, v_tambon);
      v_recips := array(select p.line_user_id from public.profiles p where p.id = v_m.from_profile_id and p.line_user_id is not null);
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'รับเรื่อง ' || v_m.ticket_no || ' แล้ว'),
        'push', jsonb_build_array(jsonb_build_object('to', to_jsonb(v_recips), 'text', 'เรื่อง ' || v_m.ticket_no || ' ถูกรับแล้ว กำลังดำเนินการ')));
    end if;

    if v_m.kind <> 'in_tambon' or v_m.status in ('closed','cancelled','forwarded') then
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ส่งต่อเรื่องนี้ไม่ได้'));
    end if;
    update public.messages set status = 'forwarded', updated_at = now() where id = v_m.id;
    insert into public.message_events(message_id, event, actor_profile_id, actor_role, actor_tambon_id) values (v_m.id, 'forwarded', v_prof.id, v_role, v_tambon);
    v_recips := array(select p.line_user_id from public.profiles p where p.id = v_m.from_profile_id and p.line_user_id is not null);
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ส่งต่อเรื่อง ' || v_m.ticket_no || ' ให้ทีมบวรไทยแล้ว'),
      'push', jsonb_build_array(
        jsonb_build_object('to', to_jsonb(coalesce(public.central_admin_line_ids(), '{}'::text[])), 'text',
          'เรื่องส่งต่อจากตัวแทนตำบล' || E'\nจาก: ' || public._msg_label(v_m) || E'\nเลขเรื่อง: ' || v_m.ticket_no || E'\n\n' || v_m.body,
          'buttons', jsonb_build_array(jsonb_build_object('label', 'รับเรื่อง', 'data', 'msg|accept|' || v_m.ticket_no), jsonb_build_object('label', 'ตอบ', 'data', 'msg|reply|' || v_m.ticket_no))),
        jsonb_build_object('to', to_jsonb(v_recips), 'text', 'เรื่อง ' || v_m.ticket_no || ' ถูกส่งต่อให้ทีมบวรไทยแล้ว')));
  end if;

  if v_act = 'sweep' then
    if v_role <> 'hq' then
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'ปุ่มนี้สำหรับทีมบวรไทยเท่านั้น'));
    end if;
    v_res := public.message_sweep();
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text',
      'อัปเดตแล้ว: เรื่องเกินเวลา 24 ชม. ' || (v_res ->> 'count') || ' เรื่อง' || case when (v_res ->> 'count') <> '0' then E'\n' || (select string_agg(x, ', ') from jsonb_array_elements_text(v_res -> 'tickets') x) else '' end));
  end if;

  if v_act = 'mine' then
    select string_agg(x.ticket_no || ' · ' || public._msg_status_th(x.status) || ' · ' || to_char(x.created_at at time zone 'Asia/Bangkok', 'DD/MM HH24:MI'), E'\n' order by x.created_at desc)
      into v_list from (select m.ticket_no, m.status, m.created_at from public.messages m where m.from_profile_id = v_prof.id order by m.created_at desc limit 10) x;
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text',
      coalesce('เรื่องของฉัน (10 ล่าสุด)' || E'\n' || v_list, 'ยังไม่มีเรื่องที่ส่ง พิมพ์ ส่งข้อความ เพื่อเริ่ม')));
  end if;

  if v_act = 'inbox' then
    if v_role not in ('agent','hq') then
      return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', 'กล่องข้อความใช้ได้เฉพาะตัวแทนตำบลและทีมบวรไทย'));
    end if;
    with opened as (
      update public.messages m set status = 'read', updated_at = now()
       where m.status = 'sent' and m.is_test = v_prof.is_test and m.kind <> 'announce'
         and ((v_role = 'hq' and (m.kind = 'tambon_to_hq' or (m.kind = 'in_tambon' and exists(
           select 1 from public.message_events e where e.message_id=m.id and e.event in ('forwarded','overdue')))))
           or (v_role = 'agent' and m.kind in ('in_tambon','hq_to_tambon') and m.to_tambon_id = any (v_scope)))
      returning m.id)
    insert into public.message_events(message_id, event, actor_profile_id, actor_role, actor_tambon_id)
      select id, 'read', v_prof.id, v_role, v_tambon from opened;
    select string_agg(x.ticket_no || ' · ' || x.lbl || ' · ' || public._msg_status_th(x.status), E'\n' order by x.created_at desc)
      into v_list from (select m.ticket_no, public._msg_label(m) as lbl, m.status, m.created_at from public.messages m where m.status in ('sent','read','accepted','forwarded','overdue') and m.is_test = v_prof.is_test and m.kind <> 'announce'
        and ((v_role = 'hq' and (m.kind = 'tambon_to_hq' or (m.kind = 'in_tambon' and exists(
           select 1 from public.message_events e where e.message_id=m.id and e.event in ('forwarded','overdue')))))
           or (v_role = 'agent' and m.kind in ('in_tambon','hq_to_tambon') and m.to_tambon_id = any (v_scope)))
        order by m.created_at desc limit 10) x;
    return jsonb_build_object('ok', true, 'handled', true, 'reply', jsonb_build_object('text', coalesce('เรื่องที่รอดำเนินการ' || E'\n' || v_list, 'ไม่มีเรื่องค้าง'),
        'buttons', case when v_role = 'hq' then jsonb_build_array(jsonb_build_object('label', 'อัปเดตเรื่องค้าง', 'data', 'msg|sweep')) else '[]'::jsonb end));
  end if;

  return jsonb_build_object('ok', true, 'handled', false);
end
$function$
;
-- <<< message_flow(text,text)

commit;
