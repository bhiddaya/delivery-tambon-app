-- Staff, messaging, stats and link functions read role_grants instead of profiles.role/approved/admin_scopes.
-- Each body is the live definition (pg_get_functiondef, 5 Dec 2026) with only the role/approved/scope logic changed
-- (plus the link host and the per-function notes of the plan). Signatures, volatility, SECURITY DEFINER-ness
-- and grants are unchanged (create or replace keeps ACLs).
-- Tambon-agent rows (admin_scopes with a tambon_id) give no staff level or scope any more: the central team covers every tambon.
-- staff_line_accounts is still read first wherever it is read today (until stage 3).

-- admin_send_drill_order: test customer is any test profile (every account is a customer; no role/approved gate); search_path was '' (body is fully schema-qualified), now public, pg_temp.
CREATE OR REPLACE FUNCTION public.admin_send_drill_order(p_kind text DEFAULT 'food'::text, p_merchant_id uuid DEFAULT NULL::uuid, p_tambon_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_customer uuid; v_tambon uuid; v_merchant uuid; v_id bigint;
begin
  if not public.is_superadmin() then raise exception 'เฉพาะส่วนกลางเท่านั้น' using errcode = '42501'; end if;
  if p_kind is null or p_kind not in ('food', 'ride') then raise exception 'ชนิดออเดอร์ซ้อมไม่ถูกต้อง' using errcode = '22023'; end if;
  select id into v_customer from public.profiles
   where is_test and suspended_at is null order by created_at limit 1;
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
end $function$;

-- admin_stats_snapshot: shop/rider counts come from role_grants (pending = grant pending; profiles_by_role counts approved grants, keys customer/merchant/driver/admin(staff)/superadmin(owner); customer = every profile).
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
    'merchants_pending_approval', (select count(*) from public.role_grants g join public.profiles p on p.id = g.profile_id where g.kind = 'merchant' and g.status = 'pending' and not p.is_test),
    'drivers_total', (select count(*) from public.drivers d where not exists (select 1 from public.profiles p where p.id = d.profile_id and p.is_test)),
    'drivers_pending_approval', (select count(*) from public.role_grants g join public.profiles p on p.id = g.profile_id where g.kind = 'driver' and g.status = 'pending' and not p.is_test),
    'drivers_online_now', (select count(*) from public.drivers d where d.is_online = true and not exists (select 1 from public.profiles p where p.id = d.profile_id and p.is_test)),
    'job_seekers_total', (select count(*) from public.job_seekers),
    'profiles_by_role', (select coalesce(jsonb_object_agg(role, cnt), '{}'::jsonb) from (
        select 'customer' as role, count(*) cnt from public.profiles where not is_test
        union all
        select case g.kind when 'staff' then 'admin' when 'owner' then 'superadmin' else g.kind end, count(*)
          from public.role_grants g join public.profiles p on p.id = g.profile_id
         where g.status = 'approved' and not p.is_test
         group by 1) p),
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
$function$;

-- agent_dashboard: online riders = approved driver grant; pending members = pending merchant/driver grants; search_path was '' (body is fully schema-qualified), now public, pg_temp.
CREATE OR REPLACE FUNCTION public.agent_dashboard(p_tambon_id uuid, p_status text DEFAULT 'open'::text, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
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
     'online_drivers',(select count(*) from public.profiles p join public.drivers d on d.profile_id=p.id where p.tambon_id=t.id and not p.is_test and public.grant_ok(p.id,'driver') and p.suspended_at is null and d.is_online),
     'pending_members',(select count(*) from public.profiles p where p.tambon_id=t.id and not p.is_test and (public.grant_of(p.id,'driver')='pending' or public.grant_of(p.id,'merchant')='pending')),
     'open_messages',(select count(*) from public.messages m where not m.is_test and (m.to_tambon_id=t.id or m.from_tambon_id=t.id) and m.status not in ('closed','resolved'))),
   'tasks',coalesce((select jsonb_agg(to_jsonb(w) order by w.updated_at desc) from (select * from public.agent_work_items where tambon_id=t.id and (case when p_status='open' then status<>'done' else status=p_status end) order by updated_at desc,id limit 100 offset p_offset) w),'[]'::jsonb),
   'task_counts',(select jsonb_build_object('todo',count(*) filter(where status='todo'),'doing',count(*) filter(where status='doing'),'waiting',count(*) filter(where status='waiting'),'done',count(*) filter(where status='done')) from public.agent_work_items where tambon_id=t.id),
   'events',coalesce((select jsonb_agg(to_jsonb(e) order by e.created_at desc) from (select id,task_id,action,status,note,created_at from public.agent_work_events where tambon_id=t.id order by created_at desc limit 50) e),'[]'::jsonb),
   'orders',coalesce((select jsonb_agg(to_jsonb(o) order by o.created_at) from (select id,type,status,customer_paid_at is not null as paid,payment_method<>'เงินสดปลายทาง' as needs_payment,merchant_accepted_at is not null as shop_accepted,food_ready_at is not null as food_ready,driver_id is not null as driver_assigned,is_drill,created_at from public.orders where tambon_id=t.id and (not is_test or is_drill) and status in ('pending','accepted','in_progress') order by created_at limit 20) o),'[]'::jsonb)
 ) into result from public.tambons t where t.id=p_tambon_id;
 return result;
end;
$function$;

-- delivery_overview_core: riders = merchant/rider grants (any status except rejected) with approved = approved grant; superadmins = approved owner grants; tambon admins = the central team in every tambon; customers = every profile of the tambon.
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
    select p.id, p.tambon_id, p.full_name, public.grant_ok(p.id, 'driver') as approved,
           p.line_user_id is not null as has_line,
           coalesce(d.is_online, false) as is_online, d.vehicle_type, (nullif(btrim(coalesce(p.promptpay_id, '')), '') is not null or p.payment_qr_path is not null) as has_payout
      from real_profiles p
      left join public.drivers d on d.profile_id = p.id
     where coalesce(public.grant_of(p.id, 'driver'), '') in ('pending', 'approved', 'suspended')
  ),
  -- "วันนี้" ตามเวลาไทย เหมือน tambon_daily_stats
  bkk_day as (
    select (date_trunc('day', (now() at time zone 'Asia/Bangkok')) at time zone 'Asia/Bangkok') as ts
  ),
  tambon_admins as (
    select t.id as tambon_id, p.id, p.full_name from public.tambons t
      cross join real_profiles p
     where public.team_member(p.id)
  )
  select jsonb_build_object(
    'generated_at', now(),
    'db_size_bytes', pg_catalog.pg_database_size(pg_catalog.current_database()),
    'superadmins', (select count(*) from real_profiles where public.grant_ok(id, 'owner')),
    'tambons', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', t.id, 'name', t.name, 'district', t.district, 'province', t.province,
        'slug', t.slug, 'is_active', t.is_active,
        'customers', (select jsonb_build_object(
            'total', count(*), 'with_line', count(*) filter (where line_user_id is not null))
          from real_profiles where tambon_id = t.id),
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
$function$;

-- dhamma_begin: allowed for team members (was admin role or any admin_scopes row); search_path was public, dhamma (every dhamma object is schema-qualified), now public, pg_temp.
CREATE OR REPLACE FUNCTION public.dhamma_begin(p_user text, p_cmd text, p_text text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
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
                       and public.team_member(p.id))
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
end $function$;

-- directive_flow: a team member may answer for any tambon (was: admin role of that tambon or an admin_scopes row); the "who is it" row no longer reads role/approved.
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

  select p.id, p.full_name, p.tambon_id into v_prof from public.profiles p where p.line_user_id = p_user limit 1;
  v_scope := case when v_prof.id is not null and public.team_member(v_prof.id)
                  then array(select t.id from public.tambons t) else '{}'::uuid[] end;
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
end $function$;

-- line_answer_context: stays SECURITY INVOKER with the same ACL (postgres, service_role); service_role keeps EXECUTE on the internal helpers, so it calls them directly. Level via line_staff_level; people/areas: team members cover every tambon (tambon admin_scopes rows no longer count); role shown via legacy_role, approved = approved grant of that role (customer/owner true); riders = driver grant; no customer-role gate; staff_list from staff_line_accounts first, then owner -> superadmin, team -> admin (no tambon_agent); shops need an approved merchant grant.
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
        'id',p.id,'name',p.full_name,'role',public.legacy_role(p.id)::text,
        'approved',case when public.legacy_role(p.id) in ('merchant','driver') then public.grant_ok(p.id,public.legacy_role(p.id)::text) else true end,
        'is_agent',public.team_member(p.id),
        'with_line',p.line_user_id is not null,'online',coalesce(d.is_online,false),
        'areas',case when public.team_member(p.id)
          then (select coalesce(jsonb_agg(t.slug),'[]'::jsonb) from public.tambons t where t.id=any(towns))
          else (select coalesce(jsonb_agg(t.slug),'[]'::jsonb) from public.tambons t where t.id=p.tambon_id and t.id=any(towns)) end
      ) order by p.id),'[]'::jsonb)
      from public.profiles p left join public.drivers d on d.profile_id=p.id
       where not coalesce(p.is_test,false) and p.suspended_at is null
         and (public.team_member(p.id) or coalesce(public.grant_of(p.id,'driver'),'') in ('pending','approved','suspended'))
        and (p.tambon_id=any(towns) or public.team_member(p.id))),
      'settings',(select coalesce(jsonb_agg(jsonb_build_object('slug',t.slug,'name',t.name,
        'payout_cutoff',to_char(t.payout_cutoff_time,'HH24:MI'),'deposit_recorded',t.deposit_amount,
        'customers_total',(select count(*) from public.profiles cp where cp.tambon_id=t.id and not coalesce(cp.is_test,false)),
        'merchants_total',(select count(*) from public.merchants mp where mp.tambon_id=t.id and not coalesce(mp.is_test,false))) order by t.slug),'[]'::jsonb)
        from public.tambons t where t.id=any(towns)));
    if level_data->>'level' in ('superadmin','admin') then
      staff_data := staff_data || jsonb_build_object('staff_list', (
        select coalesce(jsonb_agg(jsonb_build_object('name',x.name,'level',x.lvl) order by x.lvl,x.name),'[]'::jsonb) from (
          select coalesce(nullif(btrim(p.full_name),''),'(ไม่มีชื่อ)') as name,
            coalesce(sla.level, case
              when public.grant_of(p.id,'owner')='approved' then 'superadmin'
              when public.team_member(p.id) then 'admin' end) as lvl
          from public.profiles p left join public.staff_line_accounts sla on sla.line_user_id=p.line_user_id
          where not coalesce(p.is_test,false) and p.suspended_at is null) x
        where x.lvl is not null));
    end if;
  end if;
  with shops as (
    select m.id,m.name,m.category,m.is_open,m.tambon_id,t.slug,t.is_active
      from public.merchants m join public.profiles p on p.id=m.profile_id join public.tambons t on t.id=m.tambon_id
     where not coalesce(m.is_test,false) and not coalesce(p.is_test,false)
       and public.grant_ok(p.id,'merchant') and p.suspended_at is null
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
$function$;

-- line_job_apply: applications notify every team member with a LINE account (was: agents of the post's tambon).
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
     and public.team_member(pr.id);

  return jsonb_build_object('ok', true, 'application_id', v_app, 'post_id', p.id, 'title', p.title,
                            'org_name', p.org_name, 'employer_line_user_id', v_employer, 'agent_line_user_ids', to_jsonb(v_agents));
end;
$function$;

-- line_pwa_links: link host is https://www.borvornthai.com (home /delivery and /t/<slug> unchanged).
CREATE OR REPLACE FUNCTION public.line_pwa_links(p_line_user_id text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  with base as (select 'https://www.borvornthai.com' as url),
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
$function$;

-- line_shop_query: no tambon-agent scope any more (staff are the team: all shops; anyone else sees active tambons only).
CREATE OR REPLACE FUNCTION public.line_shop_query(p_line_user_id text, p_name text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare ctx jsonb; lvl text; staff boolean; scope uuid[]; qname text; lines text[]:='{}'; m record; i int;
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
end $function$;

-- line_staff_context: level from staff_line_accounts first, then line_staff_level (owner -> superadmin, team -> admin; no tambon_agent); non-global scope is empty; pending approvals from pending merchant/driver grants; agent_names = the team in every tambon; links on https://www.borvornthai.com with /signup -> /login and /apply-tambon -> /apply.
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
  select id, full_name, tambon_id into p
    from public.profiles where line_user_id = p_line_user_id limit 1;

  if lvl is null and p.id is not null then
    lvl := public.line_staff_level(p_line_user_id) ->> 'level';
  end if;

  if lvl is null then
    return jsonb_build_object('is_staff', false);
  end if;

  global := lvl in ('superadmin', 'admin');
  if global then
    select array_agg(id) into scope from public.tambons;
  else
    scope := '{}'::uuid[];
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
                         select g.kind as role, count(*) c from public.role_grants g join public.profiles pp on pp.id = g.profile_id
                          where pp.tambon_id = t.id and not pp.is_test and g.status = 'pending' and g.kind in ('merchant', 'driver') group by g.kind) a),
      'complaints_open', (select count(*) from public.complaints c where c.tambon_id = t.id and not c.is_test
                         and c.status not in ('closed', 'resolved', 'rejected'))
    ) || public.staff_tambon_detail(t.id) || jsonb_build_object('agent_names', (
        select coalesce(jsonb_agg(ap.full_name order by ap.full_name,ap.id), '[]'::jsonb)
        from public.profiles ap
        where public.team_member(ap.id)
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
      'หน้าแอดมิน', 'https://www.borvornthai.com/admin',
      'ออเดอร์ (แอดมิน)', 'https://www.borvornthai.com/admin/orders',
      'อนุมัติร้าน/ไรเดอร์', 'https://www.borvornthai.com/admin/approvals',
      'ตั้งค่าตำบล', 'https://www.borvornthai.com/admin/settings',
      'ประกาศ/บอร์ดตำบล', 'https://www.borvornthai.com/admin/board',
      'ขอเปิดตำบลใหม่', 'https://www.borvornthai.com/apply',
      'สมัครร้านค้า/ไรเดอร์', 'https://www.borvornthai.com/login',
      'หน้าแรกบริการ', 'https://www.borvornthai.com/delivery')
  );
end;
$function$;

-- line_staff_headcount: tiers from owner grant (superadmin) and team grants (admin); no tambon_agent tier (the key stays, always 0).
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
    select p.id::text as key, public.grant_ok(p.id, 'owner') as is_owner, public.team_member(p.id) as is_team, sl.level as staff_level
    from public.profiles p
    left join public.staff_line_accounts sl on sl.line_user_id = p.line_user_id
    where p.suspended_at is null
      and not coalesce(p.is_test, false)
  ), unmatched as (
    select sl.line_user_id as key, false as is_owner, false as is_team, sl.level as staff_level
    from public.staff_line_accounts sl
    where not exists (select 1 from public.profiles p where p.line_user_id = sl.line_user_id)
  ), tiers as (
    select case
      when is_owner or staff_level = 'superadmin' then 'superadmin'
      when is_team or staff_level = 'admin' then 'admin'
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
$function$;

-- line_staff_scope: no tambon-agent scope any more (global staff only; scope is empty otherwise).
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
  select id,tambon_id into pr from public.profiles where line_user_id=p_line_user_id limit 1;
  return jsonb_build_object('staff',true,'level',lvl,'global',lvl in ('superadmin','admin'),'profile_id',pr.id,'scope',to_jsonb(coalesce(scope,'{}')));
end $function$;

-- line_tambon_open_items: shops/riders by approved grants; "agents" = team members with a LINE account (they cover every tambon).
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
       and public.grant_ok(p.id, 'merchant') and p.suspended_at is null and p.line_user_id is not null
  ),
  agents as (
    select p.id from public.profiles p
     where p.suspended_at is null and p.line_user_id is not null
       and public.team_member(p.id)
  ),
  drivers as (
    select p.id from public.profiles p
     where p.tambon_id = p_tambon and public.grant_ok(p.id, 'driver') and not coalesce(p.is_test, false)
       and p.suspended_at is null and p.line_user_id is not null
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
$function$;

-- message_flow: internal role hq = team member (or staff_line_accounts superadmin/admin, still read until stage 3); no agent level from tambon rows (v_scope is empty, v_agent false); role text for customer/merchant/driver via legacy_role; announce audience agent = team members; the "teach" shortcut needs an owner grant.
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
    or exists (select 1 from public.profiles p where p.line_user_id = p_user and public.grant_ok(p.id, 'owner'))) then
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
  select p.id, public.legacy_role(p.id)::text as role, public.team_member(p.id) as is_team, p.full_name, p.tambon_id, coalesce(p.is_test, false) as is_test
    into v_prof from public.profiles p where p.line_user_id = p_user limit 1;
  if v_prof.id is null then
    return jsonb_build_object('ok', true, 'handled', true,
      'reply', jsonb_build_object('text', 'ยังไม่พบบัญชีของคุณ กรุณาผูกบัญชี LINE กับร้าน/ไรเดอร์ หรือเลือกตำบลก่อนใช้ส่งข้อความ ค่ะ'));
  end if;

  v_hq := v_prof.is_team
       or exists (select 1 from public.staff_line_accounts s where s.line_user_id = p_user and s.level in ('superadmin','admin'));
  v_scope := '{}'::uuid[];
  v_agent := false;
  v_role := case when v_hq then 'hq'
                 when v_prof.role in ('customer','merchant','driver') then v_prof.role else 'customer' end;
  v_tambon := v_prof.tambon_id;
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
                 or (public.legacy_role(p.id)::text = any (v_aud) and public.legacy_role(p.id) in ('customer','merchant','driver'))
                 or ('agent' = any (v_aud) and public.team_member(p.id))));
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
$function$;

-- nova_boworn_summary: pending shop/rider counts come from pending grants of real profiles.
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
      select count(*) from public.role_grants g join public.profiles p on p.id = g.profile_id
       where g.kind = 'merchant' and g.status = 'pending' and not p.is_test
    ),
    'drivers_pending_approval', (
      select count(*) from public.role_grants g join public.profiles p on p.id = g.profile_id
       where g.kind = 'driver' and g.status = 'pending' and not p.is_test
    ),
    'settlements_unpaid', (
      select jsonb_build_object('count', count(*), 'amount', coalesce(sum(amount), 0))
        from public.settlements
       where paid_out_at is null
    )
  );
end;
$function$;

-- staff_tambon_detail: shop/rider approved = approved grant; agents = the team (every tambon); public page on https://www.borvornthai.com.
CREATE OR REPLACE FUNCTION public.staff_tambon_detail(p_tambon_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  with base as (select 'https://www.borvornthai.com' as url),
  t as (select * from public.tambons where id = p_tambon_id),
  m as (
    select mm.id, mm.name, mm.is_open, (mm.lat is not null and mm.lng is not null) as has_gps,
           public.grant_ok(pp.id, 'merchant') as approved, (pp.line_user_id is not null) as has_line,
           (select count(*) from public.menu_items mi where mi.merchant_id = mm.id
             and coalesce(mi.is_available, true) and not coalesce(mi.is_hidden, false)) as menu_count
      from public.merchants mm left join public.profiles pp on pp.id = mm.profile_id
     where mm.tambon_id = p_tambon_id and not mm.is_test
  ),
  d as (
    select dp.full_name, d.vehicle_type::text as vehicle, d.is_online, public.grant_ok(dp.id, 'driver') as approved,
           (dp.line_user_id is not null) as has_line, (dp.suspended_at is not null) as suspended
      from public.drivers d join public.profiles dp on dp.id = d.profile_id
     where dp.tambon_id = p_tambon_id and not dp.is_test
  ),
  a as (
    select distinct p.id, (p.line_user_id is not null) as has_line
      from public.profiles p
     where public.team_member(p.id)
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
$function$;

-- tambon_daily_stats: riders by approved driver grant; waiting approval = pending merchant/driver grants of the tambon.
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
      where dp.tambon_id = t.id and d.is_online and public.grant_ok(dp.id, 'driver') and not dp.is_test),
    (select count(*) from public.profiles dp
      where dp.tambon_id = t.id and public.grant_ok(dp.id, 'driver') and not dp.is_test),
    (select count(*) from public.merchants m
      where m.tambon_id = t.id and m.is_open and not m.is_test),
    (select count(*) from public.profiles ap
      where ap.tambon_id = t.id and not ap.is_test
        and (public.grant_of(ap.id, 'driver') = 'pending' or public.grant_of(ap.id, 'merchant') = 'pending'))
  from public.tambons t
  -- นโยบาย D28 ข้อ 4: ไม่นับออเดอร์ทดสอบ
  left join public.orders o on o.tambon_id = t.id and not o.is_test
  where t.is_active
  group by t.id, t.name
  order by t.name;
$function$;
