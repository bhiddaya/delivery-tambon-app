-- Shop, rider and dispatch functions read role_grants instead of profiles.role/approved.
-- Each body is the live definition (pg_get_functiondef, 5 Dec 2026) with only the role/approved logic changed
-- (plus the link host and the per-function notes of the plan). Signatures, volatility, SECURITY DEFINER-ness
-- and grants are unchanged (create or replace keeps ACLs).
-- Unchanged on purpose: profiles_suspension_guard (guards writes to the profiles.approved column itself).

-- admin_assign_order: rider must hold an approved driver grant (was role + approved) and be in reach of the pickup (rider_reaches, the same rule as claiming) instead of in the order's tambon; error text unchanged.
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
  if not found or not public.grant_ok(d.id, 'driver') or d.suspended_at is not null
     or not public.rider_reaches(d.id, coalesce(o.pickup_lat, (select m.lat from public.merchants m where m.id = o.merchant_id)),
                                 coalesce(o.pickup_lng, (select m.lng from public.merchants m where m.id = o.merchant_id)), o.tambon_id) then
    raise exception 'เลือกได้เฉพาะไรเดอร์ที่อนุมัติแล้วของตำบลนี้';
  end if;

  update public.orders set driver_id = p_driver_id, status = 'accepted' where id = p_order_id;
  insert into public.admin_actions (actor_id, target_id, action, note)
  values (auth.uid(), p_driver_id, 'order.assign', format('มอบออเดอร์ #%s ให้ %s', o.id, d.full_name));
end;
$function$;

-- admin_issue_link_code: codes for anyone with a merchant/driver grant (not rejected); role shown via legacy_role.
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
  if coalesce(public.grant_of(t.id, 'merchant'),'') not in ('pending','approved','suspended') and coalesce(public.grant_of(t.id, 'driver'),'') not in ('pending','approved','suspended') then raise exception 'ออกรหัสได้เฉพาะร้านค้าและไรเดอร์'; end if;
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
            left(format('ออกรหัสผูก LINE ให้ %s (%s)%s', t.full_name, public.legacy_role(t.id)::text,
                        case when t.line_user_id is not null then ' · บัญชีนี้ผูก LINE อยู่แล้ว จะย้ายไป LINE ใหม่เมื่อใช้รหัส' else '' end), 1000));
  end if;

  return jsonb_build_object('code', v_code, 'profile_id', t.id, 'full_name', t.full_name, 'role', public.legacy_role(t.id)::text,
                            'expires_at', now() + interval '7 days');
end $function$;

-- admin_push_status: shops/riders by approved grant; agents = team members.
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
       where not m.is_test and not p.is_test and public.grant_ok(p.id, 'merchant') and p.suspended_at is null
      union all
      select 'driver', p.full_name, (select count(*) from public.push_subscriptions s where s.profile_id = p.id)
        from public.profiles p
       where public.grant_ok(p.id, 'driver') and not p.is_test and p.suspended_at is null
      union all
      select 'agent', p.full_name, (select count(*) from public.push_subscriptions s where s.profile_id = p.id)
        from public.profiles p
       where public.team_member(p.id)
         and not p.is_test and p.suspended_at is null
    ) x), '[]'::jsonb);
end $function$;

-- admin_send_sound_test: same audience as before: profiles.approved translated from grants (customer/superadmin, or the approved grant of the legacy role), not suspended; search_path was public, vault, extensions, pg_temp (vault and net calls are schema-qualified).
CREATE OR REPLACE FUNCTION public.admin_send_sound_test()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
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
     where p.suspended_at is null and (public.legacy_role(p.id) in ('customer','superadmin') or public.grant_ok(p.id, public.legacy_role(p.id)::text))
     group by s.kind) x;
  insert into public.push_broadcast_log (created_by) values (auth.uid());
  perform net.http_post(url := 'https://kaeoxqiqonwjoqjoiiho.supabase.co/functions/v1/push-notify',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-notify-secret', v_secret),
    body := jsonb_build_object('action', 'broadcast'), timeout_milliseconds := 20000);
  return jsonb_build_object('ok', true, 'devices', v_devices);
end $function$;

-- admin_set_suspended: target needs a merchant/driver grant; anyone with a staff/owner grant (not rejected) needs the owner; restore writes the grant mirror instead of approved = true (no silent approval of a pending grant); role shown via legacy_role.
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
  if coalesce(public.grant_of(t.id, 'driver'),'') not in ('pending','approved','suspended') and coalesce(public.grant_of(t.id, 'merchant'),'') not in ('pending','approved','suspended') then raise exception 'ระงับได้เฉพาะร้านค้าและไรเดอร์'; end if;
  if (public.grant_of(t.id, 'staff') in ('pending','approved','suspended') or public.grant_of(t.id, 'owner') in ('pending','approved','suspended')) and not public.is_superadmin() then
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
    values (auth.uid(), t.id, 'profile.suspend', left(format('ระงับ %s (%s) เหตุผล: %s', t.full_name, public.legacy_role(t.id)::text, v_reason), 1000));
  else
    if t.suspended_at is null then raise exception 'บัญชีนี้ไม่ได้ถูกระงับ'; end if;
    update public.profiles
       set approved = case when public.legacy_role(t.id) in ('merchant', 'driver')
                           then public.grant_of(t.id, public.legacy_role(t.id)::text) = 'approved' else true end,
           suspended_at = null, suspended_reason = null, suspended_by = null
     where id = t.id;
    insert into public.admin_actions (actor_id, target_id, action, note)
    values (auth.uid(), t.id, 'profile.restore',
            left(format('คืนสิทธิ์ %s (%s)%s', t.full_name, public.legacy_role(t.id)::text,
                        case when v_reason <> '' then ' หมายเหตุ: ' || v_reason else '' end), 1000));
  end if;
end;
$function$;

-- agent_dashboard_access: approved profile -> team member; search_path was '' (body is schema-qualified).
CREATE OR REPLACE FUNCTION public.agent_dashboard_access(p_tambon_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
 select auth.uid() is not null
   and coalesce(public.can_admin_tambon(p_tambon_id),false)
   and public.team_member(auth.uid())
   and public.backoffice_session_valid() is true;
$function$;

-- customer_food_review: no tambon write (tambon is not tied to customers); shop owner needs an approved merchant grant.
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
    where mm.id=p_merchant_id and public.grant_ok(owner.id,'merchant') and owner.suspended_at is null and (mm.is_test=p.is_test or (mm.is_test and p.llp_tester));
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
  insert into public.carts(line_user_id,merchant_id,items,delivery_point,awaiting_location,customer_note)
    values(p.line_user_id,m.id,normalized,point,false,left(p_note,300))
    on conflict(line_user_id) do update set merchant_id=excluded.merchant_id,items=excluded.items,
      delivery_point=coalesce(excluded.delivery_point,carts.delivery_point),awaiting_location=false,
      checkout_quote=null,customer_note=excluded.customer_note,updated_at=now();
  r:=public.food_chat_flow('review',p.line_user_id);
  return r;
end $function$;

-- delivery_catalog: riders = anyone with a driver grant; approved = approved driver grant.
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
        'name', p.full_name, 'tambon', t.name, 'approved', public.grant_ok(p.id, 'driver'),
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
     where public.grant_of(p.id, 'driver') in ('pending','approved','suspended') and not coalesce(p.is_test, false)), '[]'::jsonb)
  );
$function$;

-- delivery_command_execute: approved profile -> team member; search_path was '' (body is schema-qualified).
CREATE OR REPLACE FUNCTION public.delivery_command_execute(p_ticket text, p_signature text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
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
  if not public.team_member(auth.uid())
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
end $function$;

-- find_agri_owner: owner needs an approved driver grant (SECURITY INVOKER as before; callers are postgres-owned definers or service_role, both may run grant_ok).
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
    and public.grant_ok(p.id, 'driver')
    and (p_vehicle_type is null or d.vehicle_type::text = p_vehicle_type)
    and (p.tambon_id is null or p_tambon_id is null or p.tambon_id = p_tambon_id)
    -- นโยบาย D28 ข้อ 4 (แทนการดูคำนำหน้า LINE) — ตัวกรองคำนำหน้าเดิมยังใช้กับออเดอร์จริง
    and p.is_test = coalesce(p_is_test, false)
    and (coalesce(p_is_test, false)
         or (p.line_user_id not like 'U_driver_sim%' and p.line_user_id not like 'TEST%'))
  order by distance_km asc nulls last
  limit 1;
$function$;

-- find_nearest_driver: only riders with an approved driver grant, test orders too (a pending test rider no longer gets test jobs); tambon filter unchanged; SECURITY INVOKER as before.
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
    -- D36: ถึงเฉพาะไรเดอร์ที่ได้รับอนุมัติ (grant driver) ทั้งออเดอร์จริงและออเดอร์ทดสอบ
    and public.grant_ok(p.id, 'driver')
  order by distance_km asc nulls last
  limit 1;
$function$;

-- food_chat_quote: shop owner needs an approved merchant grant; unused role read dropped; a customer without a tambon uses the cart shop's tambon (customer_food_review no longer writes it).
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
  select id,coalesce(is_test,false) as is_test,tambon_id,llp_tester into p from public.profiles where line_user_id=p_user;
  effective_tambon := coalesce(p.tambon_id, (select mm.tambon_id from public.merchants mm where mm.id=c.merchant_id));
  if effective_tambon is null then
    select case when count(*)=1 then (array_agg(id))[1] end into effective_tambon from public.tambons where is_active;
  end if;
  if effective_tambon is null then
    return public.food_flow('tambons',p_user)||jsonb_build_object('ok',false,'error','need_tambon');
  end if;
  select mm.* into m from public.merchants mm join public.profiles owner on owner.id=mm.profile_id
    where mm.id=c.merchant_id and public.shop_open_at(mm.is_open,mm.hours_enabled,mm.opening_hours) and (mm.is_test=coalesce(p.is_test,false) or (mm.is_test and p.llp_tester)) and public.grant_ok(owner.id,'merchant');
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
end $function$;

-- line_driver_set_online: any driver grant (was role = driver).
CREATE OR REPLACE FUNCTION public.line_driver_set_online(p_line_user_id text, p_online boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_pid uuid; v_active int;
begin
  if coalesce(auth.role(), '') <> 'service_role' then raise exception 'ไม่มีสิทธิ์'; end if;
  select id into v_pid from public.profiles where line_user_id = p_line_user_id;
  if v_pid is null or coalesce(public.grant_of(v_pid, 'driver'),'') not in ('pending','approved','suspended') then return jsonb_build_object('ok', false, 'reason', 'not_driver'); end if;
  if p_online then
    return jsonb_build_object('ok', true, 'online', (select is_online and location_updated_at > now() - interval '8 hours' from public.drivers where profile_id = v_pid));
  end if;
  update public.drivers set is_online = false where profile_id = v_pid;
  select count(*) into v_active from public.orders where driver_id = v_pid and status in ('accepted', 'in_progress');
  return jsonb_build_object('ok', true, 'online', false, 'active_jobs', v_active);
end $function$;

-- line_finance_flow: payee role shown via legacy_role.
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
    select p.full_name, public.legacy_role(p.id)::text as role, sum(s.amount) as amount, count(*)::int as n into payee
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
    select p.id as payee_id, p.full_name as name, public.legacy_role(p.id)::text as role, p.promptpay_id, p.payment_bank_name as bank,
           sum(s.amount) as amount, count(*) as n, max(s.id) as upto, min(s.due_at) as due_at,
           string_agg('#' || s.order_id, ' ' order by s.order_id) as orders
      from public.settlements s join public.profiles p on p.id = s.payee_profile_id
     where s.paid_out_at is null and s.tambon_id = tb.id
     group by p.id order by min(s.due_at) limit 8) x;

  select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by t.name), '[]') into others
    from public.tambons t where t.id = any (scope) and t.id <> tb.id;

  return jsonb_build_object('ok', true, 'view', 'finance', 'title', 'การเงิน' || regexp_replace(tb.name, '^ตำบล', '') ,
    'tambon_id', tb.id, 'tambon', tb.name, 'account', tb.settlement_promptpay_id, 'others', others, 'slips', slips, 'payees', payees);
end $function$;

-- line_link_profile: a LINE is freed only from accounts with no staff/owner grant (not rejected) and, unless a test partner, no merchant/driver grant; role/approved shown from grants.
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
      if coalesce(public.grant_of(o.id, 'staff'),'') not in ('pending','approved','suspended') and coalesce(public.grant_of(o.id, 'owner'),'') not in ('pending','approved','suspended')
         and (v_test_partner
              or (coalesce(public.grant_of(o.id, 'merchant'),'') not in ('pending','approved','suspended') and coalesce(public.grant_of(o.id, 'driver'),'') not in ('pending','approved','suspended')
                  and not exists (select 1 from public.orders where customer_id = o.id)
                  and not exists (select 1 from public.merchants where profile_id = o.id)
                  and not exists (select 1 from public.drivers where profile_id = o.id))) then
        update public.profiles set line_user_id = null where id = o.id;
      else
        insert into public.profile_link_attempts (line_user_id, ok) values (p_line_user_id, false);
        return jsonb_build_object('ok', false, 'reason', 'line_in_use', 'other_name', o.full_name, 'other_role', public.legacy_role(o.id)::text);
      end if;
    end if;
    update public.profiles set line_user_id = p_line_user_id where id = t.id;
  end if;

  update public.profile_link_codes set used_at = now(), used_by_line_user_id = p_line_user_id where code = c.code;
  insert into public.profile_link_attempts (line_user_id, ok) values (p_line_user_id, true);
  insert into public.admin_actions (actor_id, target_id, action, note)
  values (t.id, t.id, 'profile.line_linked',
          left(format('ผูก LINE กับ %s (%s) ด้วยรหัส %s%s', t.full_name, public.legacy_role(t.id)::text, c.code,
                      case when o.id is not null then ' · ปลด LINE จากบัญชีเดิม (ทดสอบ/ลูกค้าอัตโนมัติ) ' || o.full_name || ' ' || o.id else '' end), 1000));

  select name into v_tambon from public.tambons where id = t.tambon_id;
  select string_agg(name, ', ' order by name) into v_shops from public.merchants where profile_id = t.id;
  return jsonb_build_object('ok', true, 'role', public.legacy_role(t.id)::text, 'full_name', t.full_name, 'tambon', v_tambon,
                            'shops', v_shops, 'approved', case when public.legacy_role(t.id) in ('merchant', 'driver')
                              then public.grant_ok(t.id, public.legacy_role(t.id)::text) else true end);
end $function$;

-- line_menu_context: counts use approved merchant/driver grants; search_path was '' (body is schema-qualified).
CREATE OR REPLACE FUNCTION public.line_menu_context(p_line_user_id text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select jsonb_build_object(
    'memory', coalesce((select m.notes from public.customer_memory m where m.line_user_id = p_line_user_id), ''),
    'status', jsonb_build_object(
      'open_tambons', (select coalesce(jsonb_agg(t.name order by t.name), '[]'::jsonb) from public.tambons t where t.is_active),
      'not_open_tambons', (select coalesce(jsonb_agg(t.name order by t.name), '[]'::jsonb) from public.tambons t where not t.is_active),
      'approved_merchants', (select count(*) from public.merchants m join public.profiles p on p.id = m.profile_id
        where not coalesce(m.is_test, false) and not coalesce(p.is_test, false) and public.grant_ok(p.id, 'merchant')),
      'open_merchants', (select count(*) from public.merchants m join public.profiles p on p.id = m.profile_id
        where not coalesce(m.is_test, false) and not coalesce(p.is_test, false) and public.grant_ok(p.id, 'merchant') and m.is_open),
      'menu_items', (select count(*) from public.menu_items mi join public.merchants m on m.id = mi.merchant_id
        where not coalesce(m.is_test, false) and coalesce(mi.is_available, true) and not coalesce(mi.is_hidden, false)),
      'approved_vehicles', (select coalesce(jsonb_object_agg(x.vt, x.n), '{}'::jsonb) from (
        select d.vehicle_type::text vt, count(*) n from public.drivers d join public.profiles p on p.id = d.profile_id
         where not coalesce(p.is_test, false) and public.grant_ok(p.id, 'driver') group by 1) x),
      'drivers_online', (select count(*) from public.drivers d join public.profiles p on p.id = d.profile_id
         where d.is_online and not coalesce(p.is_test, false) and public.grant_ok(p.id, 'driver')),
      'job_seekers', (select count(*) from public.job_seekers),
      'job_posts', (select count(*) from public.tambon_board_posts),
      'places', (select count(*) from public.places),
      'places_verified', (select count(*) from public.places where verified)
    ));
$function$;

-- line_my_status: shop and rider sections from grants (a person with both sees both); own orders for everyone; returned role/approved are the legacy mirror (legacy_role, approved grant of that role); rider pending-job count by reach (rider_reaches, the same rule as claiming) instead of tambon.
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
  n int; rs record; sl_n int; sl_total numeric; py_n int; py_total numeric; ptest boolean;
  orders jsonb := '[]'::jsonb;
  st text;
  pay text;
begin
  select id, public.legacy_role(id)::text as role, full_name,
         case when public.legacy_role(id) in ('merchant', 'driver')
              then public.grant_ok(id, public.legacy_role(id)::text) else true end as approved, suspended_at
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

  if public.grant_of(p.id, 'driver') in ('pending','approved','suspended') then
    select is_online, today_jobs, today_earn, location_updated_at into d
      from public.drivers where profile_id = p.id;
    if d is not null then
      lines := lines || format('สถานะรับงาน: %s · วันนี้ %s งาน รายได้ %s บาท',
        case when d.is_online then 'เปิดรับงาน' else 'ปิดรับงาน' end,
        coalesce(d.today_jobs, 0), coalesce(d.today_earn, 0)::numeric(12,0));
    end if;
  end if;
  if public.grant_of(p.id, 'merchant') in ('pending','approved','suspended') then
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
     where o2.customer_id = p.id
        or (public.grant_of(p.id, 'driver') in ('pending','approved','suspended') and o2.driver_id = p.id and o2.status in ('accepted', 'in_progress'))
        or (public.grant_of(p.id, 'merchant') in ('pending','approved','suspended') and o2.status in ('pending', 'accepted', 'in_progress')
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
    select pr.is_test into ptest from public.profiles pr where pr.id = p.id;
    if public.grant_ok(p.id, 'merchant') then
      select count(*) into n from public.orders ord
       where ord.merchant_id in (select mer.id from public.merchants mer where mer.profile_id = p.id)
         and ord.status in ('pending', 'accepted', 'in_progress');
      lines := lines || format('งานค้างของร้านตอนนี้ %s รายการ', n);
    end if;
    if public.grant_ok(p.id, 'driver') and coalesce((select dr.is_online from public.drivers dr where dr.profile_id = p.id), false) then
      select count(*) into n from public.orders ord left join public.merchants mer on mer.id = ord.merchant_id
       where public.rider_reaches(p.id, coalesce(ord.pickup_lat, mer.lat), coalesce(ord.pickup_lng, mer.lng), ord.tambon_id)
         and ord.is_test = ptest and ord.status = 'pending' and ord.driver_id is null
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
$function$;

-- line_partner_flow: shop/rider actions and home views need the approved grant; staff view for people without a merchant/driver grant (tambon admin_scopes rows no longer count); links on www.borvornthai.com (/liff -> /delivery, /liff/register -> /onboarding); rider job list: pending jobs by reach (rider_reaches, the same rule as claiming) instead of tambon, held jobs always listed.
CREATE OR REPLACE FUNCTION public.line_partner_flow(p_line_user_id text, p_arg text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare p public.profiles%rowtype; a jsonb; result jsonb; jobs jsonb; shop public.merchants%rowtype; payouts jsonb; hours jsonb;
  base constant text:='https://www.borvornthai.com'; target bigint;
  txtout text; ctx jsonb; staff_lvl text; scope_ids uuid[]; n_total int; n_open int;
begin
  if coalesce(auth.role(),'')<>'service_role' then raise exception 'ไม่มีสิทธิ์' using errcode='42501'; end if;
  begin a:=coalesce(p_arg::jsonb,'{}'); exception when others then return jsonb_build_object('ok',false,'error','bad_action'); end;
  if a->>'action' in ('shop_query','shop_list','staff_shop','staff_rider') then return public.line_partner_ext(p_line_user_id,a); end if;
  select * into p from public.profiles where line_user_id=p_line_user_id;
  if a->>'action'='register' or p.id is null then
    return jsonb_build_object('ok',true,'view','partner','title','สมัครลูกค้าใหม่','text','สมัครครั้งเดียว เลือกตำบล ชื่อ และเบอร์ติดต่อจัดส่ง','links',jsonb_build_object('สมัครลูกค้า',base||'/onboarding'));
  end if;
  if p.suspended_at is not null then return jsonb_build_object('ok',false,'error','account_suspended'); end if;
  if a->>'action' in ('finance','payout_prompt','payout_sent') then
    return public.line_finance_flow(p_line_user_id,a);
  elsif a->>'action'='reject_shop_prompt' then
    if not public.grant_ok(p.id,'merchant') then return jsonb_build_object('ok',false,'error','not_approved'); end if;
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
    if not public.grant_ok(p.id,'merchant') then return jsonb_build_object('ok',false,'error','not_approved'); end if;
    update public.merchants set is_open=(a->>'action'='open_shop') where profile_id=p.id;
    return jsonb_build_object('ok',found,'view','partner_result','text',case when a->>'action'='open_shop' then 'เปิดรับออเดอร์แล้ว (ตามเวลาร้านที่ตั้งไว้)' else 'พักรับออเดอร์ใหม่แล้ว งานเดิมยังทำต่อได้' end);
  elsif a->>'action'='set_hours' then
    if not public.grant_ok(p.id,'merchant') then return jsonb_build_object('ok',false,'error','not_approved'); end if;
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
    if not public.grant_ok(p.id,'merchant') then return jsonb_build_object('ok',false,'error','not_approved'); end if;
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
    if not public.grant_ok(p.id,'driver') then return jsonb_build_object('ok',false,'error','not_approved'); end if;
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
  if coalesce((ctx->>'is_staff')::boolean,false) and coalesce(public.grant_of(p.id,'merchant'),'') not in ('pending','approved','suspended') and coalesce(public.grant_of(p.id,'driver'),'') not in ('pending','approved','suspended') and coalesce(a->>'action','home') in ('home','shop_status') then
    staff_lvl:=ctx->>'level';
    if staff_lvl not in ('superadmin','admin') then
      select array_agg(distinct x) into scope_ids from (select p.tambon_id as x where public.team_member(p.id) and p.tambon_id is not null) q;
    end if;
    select count(*), count(*) filter (where public.shop_open_at(mm.is_open,mm.hours_enabled,mm.opening_hours)) into n_total, n_open
      from public.merchants mm where not mm.is_test and (staff_lvl in ('superadmin','admin') or mm.tambon_id=any(coalesce(scope_ids,'{}')));
    return jsonb_build_object('ok',true,'view','partner','role',coalesce(staff_lvl,public.legacy_role(p.id)::text),'title','เช็กร้าน',
      'text','ร้านเปิดรับตอนนี้ '||n_open||' จาก '||n_total||' ร้าน'||E'\n'||'ถามได้เลย เช่น "ร้านแอน เปิดไหม"');
  end if;
  if public.grant_ok(p.id,'merchant') then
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
  elsif public.grant_ok(p.id,'driver') then
    select coalesce(jsonb_agg(j),'[]') into jobs from (
      select o.id,o.status,o.driver_id,o.pickup,o.dropoff,o.delivery_fee,o.customer_paid_at from public.orders o left join public.merchants m on m.id=o.merchant_id
      where o.is_test=p.is_test and (
        (o.driver_id=p.id and o.status in ('accepted','in_progress')) or
        (o.status='pending' and o.driver_id is null and (o.type<>'food' or o.customer_paid_at is not null)
         and public.rider_reaches(p.id,coalesce(o.pickup_lat,m.lat),coalesce(o.pickup_lng,m.lng),o.tambon_id) and exists(select 1 from public.drivers dr where dr.profile_id=p.id and dr.is_online and (o.required_vehicle_type is null or dr.vehicle_type=o.required_vehicle_type))))
      order by (o.driver_id=p.id) desc nulls last,o.created_at limit 10
    ) j;
    select coalesce(jsonb_agg(j),'[]') into payouts from (select id,amount from public.settlements where payee_profile_id=p.id and paid_out_at is not null and confirmed_at is null order by paid_out_at limit 10) j;
    return jsonb_build_object('ok',true,'view','partner','role','driver','online',(select d.is_online from public.drivers d where d.profile_id=p.id),'title','งานไรเดอร์ในตำบลของคุณ','jobs',jobs,'payouts',payouts,
      'links',jsonb_build_object('ออนไลน์ / ตำแหน่ง / เสียง',base||'/driver','QR รับเงิน',base||'/account'));
  elsif coalesce((ctx->>'is_staff')::boolean,false) then
    return public.line_finance_flow(p_line_user_id,a);
  else
    return jsonb_build_object('ok',true,'view','partner','title','บัญชีลูกค้า','links',jsonb_build_object('เลือกอาหาร',base||'/delivery','บัญชีของฉัน',base||'/account'));
  end if;
end $function$;

-- line_slip_target: profile_role from legacy_role (display only).
CREATE OR REPLACE FUNCTION public.line_slip_target(p_line_user_id text)
 RETURNS TABLE(profile_role text, order_id bigint, tambon_id uuid, tambon_slug text, total numeric, slip_state text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  with p as (
    select id, public.legacy_role(id)::text as role from public.profiles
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
$function$;

-- line_staff_resolve: riders = approved driver grant.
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
    where public.grant_ok(p.id,'driver') and not p.is_test
      and ((sc->>'global')::boolean or p.tambon_id in (select (jsonb_array_elements_text(sc->'scope'))::uuid))
      and (select bool_and(p.full_name ilike '%'||t||'%') from unnest(toks) t)
    order by p.full_name limit 6) x;
  return jsonb_build_object('ok',true,'q',q,'matches',res);
end $function$;

-- line_staff_rider_action: target needs a driver grant; going online needs it approved.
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
  begin select * into p from public.profiles where id=(a->>'driver_profile_id')::uuid and public.grant_of(profiles.id,'driver') in ('pending','approved','suspended');
  exception when others then return jsonb_build_object('ok',false,'error','bad_action'); end;
  if p.id is null then return jsonb_build_object('ok',true,'view','partner_result','text','ไม่พบไรเดอร์นี้แล้ว'); end if;
  if not ((sc->>'global')::boolean or p.tambon_id in (select (jsonb_array_elements_text(sc->'scope'))::uuid)) then
    return jsonb_build_object('ok',true,'view','partner_result','text','ทำไม่ได้: ไรเดอร์นี้ไม่อยู่ในพื้นที่ที่คุณดูแล');
  end if;
  on_:=op='rider_online';
  if on_ and (p.suspended_at is not null or not public.grant_ok(p.id,'driver')) then
    return jsonb_build_object('ok',true,'view','partner_result','text','ทำไม่ได้: ไรเดอร์ '||p.full_name||' ยังไม่ได้รับอนุมัติหรือถูกระงับ');
  end if;
  update public.drivers set is_online=on_, updated_at=now() where profile_id=p.id;
  insert into public.admin_actions(actor_id,target_id,action,note)
  values ((sc->>'profile_id')::uuid, p.id, case when on_ then 'driver.online' else 'driver.offline' end,
          'LINE: '||case when on_ then 'ตั้งออนไลน์' else 'ตั้งออฟไลน์' end||' · ไรเดอร์ '||p.full_name);
  return jsonb_build_object('ok',true,'view','partner_result','text','ไรเดอร์ '||p.full_name||': '||case when on_ then 'ออนไลน์แล้ว รับงานใหม่ได้' else 'ออฟไลน์แล้ว ไม่รับงานใหม่ งานเดิมยังทำต่อได้' end);
end $function$;

-- line_targets_for_new_order: riders need an approved driver grant; tambon filter unchanged.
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
    and public.grant_ok(p.id, 'driver')
    and p.line_user_id is not null
    -- ไม่ส่งหาคนสั่งเอง เผื่อลูกค้าเป็นไรเดอร์ด้วย
    and p.id <> o.customer_id
    -- นโยบาย D28 ข้อ 4: ออเดอร์ทดสอบถึงไรเดอร์ทดสอบเท่านั้น ออเดอร์จริงไม่ถึงไรเดอร์ทดสอบ
    and p.is_test = o.is_test;
$function$;

-- line_targets_for_tambon_admin: every team member (the team covers all tambons; tambon admin_scopes rows no longer count).
CREATE OR REPLACE FUNCTION public.line_targets_for_tambon_admin(p_tambon_id uuid)
 RETURNS TABLE(line_user_id text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select distinct p.line_user_id
  from public.profiles p
  where p.line_user_id is not null
    and public.team_member(p.id);
$function$;

-- line_whoami: merchant/driver flags from approved grants (both can be true); returned role/approved are the legacy mirror.
CREATE OR REPLACE FUNCTION public.line_whoami(p_line_user_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare p record; ctx jsonb;
begin
  select id, public.legacy_role(id)::text as role,
         case when public.legacy_role(id) in ('merchant','driver')
              then public.grant_ok(id, public.legacy_role(id)::text) else true end as approved,
         suspended_at is not null as suspended into p
    from public.profiles where line_user_id=p_line_user_id limit 1;
  ctx:=public.line_staff_context(p_line_user_id);
  return jsonb_build_object(
    'registered', p.role is not null,
    'role', coalesce(p.role,'none'),
    'approved', coalesce(p.approved,false),
    'suspended', coalesce(p.suspended,false),
    'merchant', public.grant_ok(p.id,'merchant'),
    'driver', public.grant_ok(p.id,'driver'),
    'staff', coalesce((ctx->>'is_staff')::boolean,false),
    'staff_level', ctx->>'level');
end $function$;

-- partner_order_action_core: shop actions need an approved merchant grant, rider actions an approved driver grant (else not_approved); claiming a job needs the rider in reach (rider_reaches) instead of the same tambon; held jobs (pickup/deliver) are not location-checked so a delivery far from the shop can still be closed; max-3, online, paid and is_test checks unchanged.
CREATE OR REPLACE FUNCTION public.partner_order_action_core(p_actor uuid, p_order_id bigint, p_action text, p_action_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare p public.profiles%rowtype; o public.orders%rowtype; m public.merchants%rowtype;
begin
  select * into p from public.profiles where id=p_actor;
  if p.id is null or p.suspended_at is not null then return jsonb_build_object('ok',false,'error','not_approved'); end if;
  select * into o from public.orders where id=p_order_id for update;
  if not found then return jsonb_build_object('ok',false,'error','not_found'); end if;
  select * into m from public.merchants where id=o.merchant_id;
  if p_action in ('accept_shop','ready','reject_shop') then
    if not public.grant_ok(p.id,'merchant') then return jsonb_build_object('ok',false,'error','not_approved'); end if;
    if m.profile_id is distinct from p.id then return jsonb_build_object('ok',false,'error','not_your_shop'); end if;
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
    if not public.grant_ok(p.id,'driver') then return jsonb_build_object('ok',false,'error','not_approved'); end if;
    if (p_action='accept_driver' and not public.rider_reaches(p.id, coalesce(o.pickup_lat, m.lat), coalesce(o.pickup_lng, m.lng), o.tambon_id))
      or p.is_test is distinct from o.is_test then return jsonb_build_object('ok',false,'error','not_driver'); end if;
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
end $function$;

-- push_broadcast_targets: same audience as before: profiles.approved translated from grants (customer/superadmin, or the approved grant of the legacy role), not suspended (same filter as admin_send_sound_test).
CREATE OR REPLACE FUNCTION public.push_broadcast_targets()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth, 'kind', s.kind)), '[]'::jsonb)
    from public.push_subscriptions s join public.profiles p on p.id = s.profile_id
   where p.suspended_at is null and (public.legacy_role(p.id) in ('customer','superadmin') or public.grant_ok(p.id, public.legacy_role(p.id)::text))
$function$;

-- push_targets: shop device needs the approved merchant grant, rider device the approved driver grant, agent device = any team member (all tambons).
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
       where p.suspended_at is null
         and p.id <> o.customer_id
         and (o.is_drill or p.is_test = o.is_test)
         and (s.endpoint not like 'fcm:%' or o.is_drill or o.is_test)
         and (
              (s.kind = 'merchant' and p.id = v_merchant_profile and public.grant_ok(p.id, 'merchant') and (p_event = 'new' or o.type = 'food'))
           or (s.kind = 'agent' and p_event = 'new' and public.team_member(p.id))
           or (s.kind = 'driver' and public.grant_ok(p.id, 'driver') and p.tambon_id = o.tambon_id
               and ((p_event = 'new' and (o.type <> 'food' or o.customer_paid_at is not null)) or (p_event = 'paid' and o.type = 'food'))
               and exists (select 1 from public.drivers d where d.profile_id = p.id and d.is_online))
         )), '[]'::jsonb));
end $function$;

-- shop_is_open: owner needs an approved merchant grant.
CREATE OR REPLACE FUNCTION public.shop_is_open(p_merchant_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select coalesce((select public.shop_open_at(m.is_open,m.hours_enabled,m.opening_hours)
    from public.merchants m join public.profiles p on p.id=m.profile_id
    where m.id=p_merchant_id and public.grant_ok(p.id,'merchant') and p.suspended_at is null
      and (not m.is_test or m.profile_id=auth.uid() or public.can_admin_tambon(m.tambon_id)
        or exists(select 1 from public.profiles me where me.id=auth.uid() and (me.is_test or me.llp_tester) and me.tambon_id=m.tambon_id)
        or coalesce(auth.role(),'')='service_role')),false);
$function$;

-- vehicle_availability: riders = driver grant; counts = approved driver grant.
CREATE OR REPLACE FUNCTION public.vehicle_availability()
 RETURNS TABLE(vehicle_type vehicle_type, ready integer, offline integer, total integer)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select
    d.vehicle_type,
    count(*) filter (where public.grant_ok(p.id, 'driver') and d.is_online)::int,
    count(*) filter (where public.grant_ok(p.id, 'driver') and not d.is_online)::int,
    count(*) filter (where public.grant_ok(p.id, 'driver'))::int
  from public.drivers d
  join public.profiles p on p.id = d.profile_id
  where public.grant_of(p.id, 'driver') in ('pending','approved','suspended')
    and p.tambon_id is not null
    and p.tambon_id = public.my_tambon_id()
  group by d.vehicle_type;
$function$;
