-- The 11 permission helpers now read role_grants, so every RLS policy that calls them follows the grants.
-- Rider pending jobs: by distance (<= 15 km, fresh location, job has a pickup) else by tambon.
-- Signatures, language, volatility, SECURITY DEFINER-ness and grants are unchanged (create or replace).

set local lock_timeout = '5s'; -- drop/create of the orders policies takes strong locks: fail fast (retry on timeout)

create or replace function public.has_national_scope() returns boolean
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select public.team_member(auth.uid());
$$;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select public.team_member(auth.uid());
$$;

create or replace function public.can_admin_tambon(t uuid) returns boolean
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select public.team_member(auth.uid());
$$;

create or replace function public.is_tambon_admin(t uuid) returns boolean
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select public.team_member(auth.uid());
$$;

create or replace function public.is_superadmin() returns boolean
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select public.grant_ok(auth.uid(), 'owner');
$$;

create or replace function public.ai_is_admin_profile(p_profile uuid) returns boolean
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select public.team_member(p_profile);
$$;

create or replace function public.is_approved_driver_in(t uuid) returns boolean
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select t is not null and public.grant_ok(auth.uid(), 'driver') and exists (
    select 1 from public.profiles p where p.id = auth.uid() and p.tambon_id = t);
$$;

-- staff_line_accounts first (until stage 3); then owner -> superadmin; team -> admin; no tambon_agent any more
create or replace function public.line_staff_level(p_line_user_id text) returns jsonb
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select jsonb_build_object('level', coalesce(
    (select level from public.staff_line_accounts where line_user_id = p_line_user_id),
    (select case
       when public.grant_of(p.id, 'owner') = 'approved' then 'superadmin'
       when public.team_member(p.id) then 'admin'
     end
     from public.profiles p where p.line_user_id = p_line_user_id limit 1)
  ));
$$;

create or replace function public.line_central_staff_ids() returns text[]
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select coalesce(array(
    select distinct x from (
      select s.line_user_id as x from public.staff_line_accounts s
       where s.level in ('superadmin', 'admin') and s.line_user_id is not null
      union
      select p.line_user_id from public.profiles p
       where p.suspended_at is null and p.line_user_id is not null and public.team_member(p.id)
      union
      select unnest(public.central_admin_line_ids())
    ) u where x is not null
  ), '{}'::text[]);
$$;

-- not SECURITY DEFINER (as before): has_grant is the helper authenticated may call
create or replace function public.cashbook_can_access(p_scope text, p_owner uuid) returns boolean
language sql stable set search_path to 'public','pg_temp' as $$
 select exists(select 1 from public.profiles where id=auth.uid() and suspended_at is null
 and ((p_scope='personal' and p_owner=auth.uid()) or (p_scope='delivery' and public.has_grant('owner') and public.backoffice_session_valid())));
$$;

create or replace function public.orders_guard_delete() returns trigger
language plpgsql security definer set search_path to 'public','pg_temp' as $$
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
  if v_actor is null or not public.grant_ok(v_actor, 'owner') then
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
$$;

-- rider jobs by distance
create function public.rider_reaches(p_driver uuid, p_lat float8, p_lng float8, p_tambon uuid) returns boolean
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select case
    when p_lat is not null and p_lng is not null and d.lat is not null and d.lng is not null
         and d.location_updated_at > now() - interval '8 hours'
      then public.haversine_km(d.lat, d.lng, p_lat, p_lng) <= 15
    else exists (select 1 from public.profiles p where p.id = p_driver and p.tambon_id = p_tambon)
  end
  from (select 1) x left join public.drivers d on d.profile_id = p_driver;
$$;
revoke execute on function public.rider_reaches(uuid,float8,float8,uuid) from public, anon, authenticated;

create function public.rider_sees_job(p_merchant uuid, p_tambon uuid, p_lat float8, p_lng float8) returns boolean
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select public.has_grant('driver')
     and public.rider_reaches(auth.uid(), coalesce(p_lat, m.lat), coalesce(p_lng, m.lng), p_tambon)
  from (select 1) x left join public.merchants m on m.id = p_merchant;
$$;
revoke execute on function public.rider_sees_job(uuid,uuid,float8,float8) from public, anon;
grant execute on function public.rider_sees_job(uuid,uuid,float8,float8) to authenticated;

-- policies: same text as live, only is_approved_driver_in(tambon_id) -> rider_sees_job(...)
drop policy orders_select_scoped on public.orders;
create policy orders_select_scoped on public.orders for select to authenticated
using (((customer_id = auth.uid()) OR (driver_id = auth.uid()) OR (EXISTS ( SELECT 1
   FROM merchants m
  WHERE ((m.id = orders.merchant_id) AND (m.profile_id = auth.uid())))) OR ((status = 'pending'::order_status) AND rider_sees_job(merchant_id, tambon_id, pickup_lat, pickup_lng)) OR can_admin_tambon(tambon_id)));

drop policy orders_update_scoped on public.orders;
create policy orders_update_scoped on public.orders for update to authenticated
using (((customer_id = auth.uid()) OR (driver_id = auth.uid()) OR ((driver_id IS NULL) AND (status = 'pending'::order_status) AND rider_sees_job(merchant_id, tambon_id, pickup_lat, pickup_lng)) OR (EXISTS ( SELECT 1
   FROM merchants m
  WHERE ((m.id = orders.merchant_id) AND (m.profile_id = auth.uid())))) OR can_admin_tambon(tambon_id)));
