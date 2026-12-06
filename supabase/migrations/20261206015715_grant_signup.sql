-- One signup path (everyone starts as a customer), grant requests and decisions, nearby shops for everyone.
-- The 5 existing signup/order functions are the live definitions (pg_get_functiondef, 5 Dec 2026) with only
-- the role gates removed; signatures, volatility, SECURITY DEFINER-ness and grants are unchanged (create or replace
-- keeps ACLs). The 4 legacy profile triggers are unchanged on purpose (the LINE bot still writes those columns).

-- food_flow: the tambon choice is saved only for a plain customer (no merchant/driver/owner grant, same as the old role gate); anyone else gets role_fixed_tambon unless it is already their tambon; profile inserts use the column default; shop owner needs an approved merchant grant.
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
  v_tambon uuid; v_tambon_ok boolean; v_new record; v_active jsonb;
begin
  if p_user is null or p_user = '' then return jsonb_build_object('ok', false, 'error', 'no_user'); end if;

  -- นโยบาย D28 ข้อ 3–4: บัญชีทดสอบเห็นเฉพาะร้านทดสอบ ลูกค้าจริงเห็นเฉพาะร้านจริง
  select p.id, coalesce(p.is_test, false), p.tambon_id
    into v_profile, v_is_test, v_tambon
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
      insert into public.profiles(full_name, line_user_id, tambon_id)
      values ('ลูกค้า LINE', p_user, v_new.id) returning id into v_profile;
    elsif public.legacy_role(v_profile) = 'customer' then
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
        join public.menu_items mi on mi.merchant_id = m.id and mi.is_available and not coalesce(mi.is_hidden,false)
        where public.grant_ok(m.profile_id, 'merchant')
          and public.shop_open_at(m.is_open,m.hours_enabled,m.opening_hours) and m.is_test = v_is_test and m.tambon_id = v_tambon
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
      insert into public.profiles(full_name, line_user_id, tambon_id) values ('ลูกค้า LINE', p_user, v_shop.tambon_id) returning id into v_profile;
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
end $function$;

-- liff_order: every account may order (no can_order_as_customer or role gate), but the profile tambon moves only for a plain customer; the shop owner needs an approved merchant grant; profile insert uses the column default.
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
  select p.id, coalesce(p.is_test, false), p.tambon_id
    into v_profile, v_is_test, v_ptambon
    from public.profiles p where p.line_user_id = p_user limit 1;
  v_is_test := coalesce(v_is_test, false);

  -- 3) ร้านและตำบล
  select m.id, m.name, m.tambon_id, m.lat, m.lng, pr.line_user_id as line_user_id
    into v_shop
    from public.merchants m
    join public.profiles pr on pr.id = m.profile_id
   where m.id = v_shop_id and m.is_open and m.is_test = v_is_test and public.grant_ok(m.profile_id, 'merchant');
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
    insert into public.profiles(full_name, line_user_id, tambon_id)
    values ('ลูกค้า LINE', p_user, v_shop.tambon_id) returning id into v_profile;
  elsif v_ptambon is distinct from v_shop.tambon_id and public.legacy_role(v_profile) = 'customer' then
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
$function$;

-- food_chat_flow: new LINE customers are inserted without the role column (default customer).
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
      insert into public.profiles(full_name,line_user_id,tambon_id)
      values('ลูกค้า LINE',p_user,m.tambon_id) returning id into profile_id;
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
end $function$;

-- register_line_customer: any account may set name and phone, the tambon is saved only for a plain customer; new profiles use the column default.
CREATE OR REPLACE FUNCTION public.register_line_customer(p_name text, p_phone text, p_tambon_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare u uuid:=auth.uid(); line_id text; p public.profiles%rowtype; phone_no text; saved uuid;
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
      tambon_id=case when public.legacy_role(u)='customer' then p_tambon_id else p.tambon_id end
      where id=u returning tambon_id into saved;
    return jsonb_build_object('ok',true,'tambon_id',saved);
  end if;
  insert into public.profiles(id,full_name,phone,tambon_id,line_user_id)
    values(u,btrim(p_name),phone_no,p_tambon_id,line_id);
  return jsonb_build_object('ok',true,'tambon_id',p_tambon_id);
end $function$;

-- line_signup_customer: no use_existing_account gate (any account may update name and phone), the tambon is saved only for a plain customer; new profiles use the column default.
CREATE OR REPLACE FUNCTION public.line_signup_customer(p_line_user_id text, p_name text, p_phone text, p_tambon_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare p public.profiles%rowtype; phone_no text; saved uuid;
begin
  if coalesce(p_line_user_id,'') !~ '^U[0-9a-f]{32}$' then return jsonb_build_object('ok',false,'error','line_login_required'); end if;
  if length(btrim(coalesce(p_name,''))) not between 2 and 100 then return jsonb_build_object('ok',false,'error','bad_name'); end if;
  phone_no:=regexp_replace(coalesce(p_phone,''),'[^0-9]','','g');
  if phone_no ~ '^0[0-9]{9}$' then phone_no:='66'||substr(phone_no,2); end if;
  if phone_no !~ '^66[0-9]{9}$' then return jsonb_build_object('ok',false,'error','bad_phone'); end if;
  if not exists(select 1 from public.tambons where id=p_tambon_id and is_active) then return jsonb_build_object('ok',false,'error','area_unavailable'); end if;
  perform pg_advisory_xact_lock(hashtextextended('line-signup-customer:'||p_line_user_id,0));
  select * into p from public.profiles where line_user_id=p_line_user_id for update;
  if p.id is not null and p.suspended_at is not null then return jsonb_build_object('ok',false,'error','account_suspended'); end if;
  if p.id is not null then
    update public.profiles set full_name=btrim(p_name), phone=phone_no,
      tambon_id=case when public.legacy_role(p.id)='customer' then p_tambon_id else p.tambon_id end where id=p.id returning tambon_id into saved;
    return jsonb_build_object('ok',true,'updated',true,'tambon_id',saved);
  end if;
  insert into public.profiles(id,full_name,phone,tambon_id,line_user_id)
    values(gen_random_uuid(),btrim(p_name),phone_no,p_tambon_id,p_line_user_id);
  return jsonb_build_object('ok',true,'updated',false,'tambon_id',p_tambon_id);
end $function$;

-- start_customer_profile: the one signup path. Any signed-in account without a profile gets a customer profile (no tambon, no grant).
-- line_user_id comes only from app_metadata (server-set); user_metadata is user-editable, so it only supplies the default display name.
create or replace function public.start_customer_profile(p_full_name text default null, p_phone text default null)
returns jsonb
language plpgsql security definer set search_path to 'public','pg_temp' as $$
declare
  u uuid := auth.uid(); v_name text; v_phone text; v_line text;
begin
  if u is null then return jsonb_build_object('ok', false, 'error', 'login_required'); end if;
  perform pg_advisory_xact_lock(hashtextextended('start-profile:' || u::text, 0));
  if exists (select 1 from public.profiles where id = u) then
    return jsonb_build_object('ok', true, 'existed', true);
  end if;
  v_name := btrim(coalesce(nullif(btrim(p_full_name), ''), auth.jwt() -> 'user_metadata' ->> 'line_display_name', ''));
  if char_length(v_name) not between 2 and 100 then return jsonb_build_object('ok', false, 'error', 'name_required'); end if;
  if nullif(btrim(p_phone), '') is not null then
    v_phone := regexp_replace(p_phone, '[\s-]', '', 'g');
    if v_phone !~ '^0[0-9]{8,9}$' then return jsonb_build_object('ok', false, 'error', 'bad_phone'); end if;
  end if;
  v_line := nullif(btrim(auth.jwt() -> 'app_metadata' ->> 'line_user_id'), '');
  if v_line is not null and exists (select 1 from public.profiles where line_user_id = v_line) then
    return jsonb_build_object('ok', false, 'error', 'line_taken');
  end if;
  begin
    insert into public.profiles(id, full_name, phone, line_user_id) values (u, v_name, '66' || substr(v_phone, 2), v_line);
  exception when unique_violation then
    return jsonb_build_object('ok', false, 'error', 'line_taken');
  end;
  return jsonb_build_object('ok', true, 'existed', false);
end;
$$;

-- apply_for_grant: a signed-in customer asks to run a shop or ride; everything is validated first, then the shop/rider row and a pending grant are written.
-- Re-sending edits the details; a rejected request goes back to pending with the reason cleared.
-- The shop is written closed (is_open = false) on insert and on re-send: public pages list every open shop, so an unvetted one
-- must not show; approval (decide_grant) does not open it, the owner opens it with the usual open/close control.
create or replace function public.apply_for_grant(p_kind text, p_details jsonb)
returns jsonb
language plpgsql security definer set search_path to 'public','pg_temp' as $$
declare
  u uuid := auth.uid(); d jsonb := coalesce(p_details, '{}'::jsonb); p public.profiles%rowtype;
  v_status text; v_name text; v_cat text; v_addr text; v_plate text; v_vehicle text; v_phone text;
  v_tambon uuid; v_lat float8; v_lng float8; v_mid uuid; v_grant uuid;
  c_uuid constant text := '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$';
begin
  if u is null then return jsonb_build_object('ok', false, 'error', 'login_required'); end if;
  if p_kind is null or p_kind not in ('merchant', 'driver') then return jsonb_build_object('ok', false, 'error', 'bad_kind'); end if;
  if jsonb_typeof(d) <> 'object' then return jsonb_build_object('ok', false, 'error', 'bad_details'); end if;
  select * into p from public.profiles where id = u for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'no_profile'); end if;
  if p.suspended_at is not null then return jsonb_build_object('ok', false, 'error', 'account_suspended'); end if;
  select status into v_status from public.role_grants where profile_id = u and kind = p_kind for update;
  if v_status in ('approved', 'suspended') then return jsonb_build_object('ok', false, 'error', 'already_has'); end if;

  if coalesce(p.phone, '') = '' and nullif(btrim(d ->> 'phone'), '') is not null then
    v_phone := regexp_replace(d ->> 'phone', '[\s-]', '', 'g');
    if v_phone !~ '^0[0-9]{8,9}$' then return jsonb_build_object('ok', false, 'error', 'bad_phone'); end if;
  end if;
  v_tambon := case when d ->> 'tambon_id' ~ c_uuid then (d ->> 'tambon_id')::uuid end;
  if v_tambon is null or not exists (select 1 from public.tambons where id = v_tambon) then
    return jsonb_build_object('ok', false, 'error', 'bad_tambon');
  end if;

  if p_kind = 'merchant' then
    v_name := btrim(coalesce(d ->> 'name', ''));
    if char_length(v_name) not between 2 and 100 then return jsonb_build_object('ok', false, 'error', 'bad_name'); end if;
    v_cat := nullif(btrim(coalesce(d ->> 'category', '')), '');
    if char_length(v_cat) > 60 then return jsonb_build_object('ok', false, 'error', 'bad_category'); end if;
    v_addr := nullif(btrim(coalesce(d ->> 'address', '')), '');
    if char_length(v_addr) > 300 then return jsonb_build_object('ok', false, 'error', 'bad_address'); end if;
    v_lat := case when jsonb_typeof(d -> 'lat') = 'number' then
               case when (d -> 'lat')::numeric between -90 and 90 then (d -> 'lat')::numeric::float8 end end;
    v_lng := case when jsonb_typeof(d -> 'lng') = 'number' then
               case when (d -> 'lng')::numeric between -180 and 180 then (d -> 'lng')::numeric::float8 end end;
    if v_lat is null or v_lng is null then return jsonb_build_object('ok', false, 'error', 'no_pin'); end if;
  else
    v_vehicle := d ->> 'vehicle_type';
    if v_vehicle is null or not exists (select 1 from pg_enum where enumtypid = 'public.vehicle_type'::regtype and enumlabel = v_vehicle) then
      return jsonb_build_object('ok', false, 'error', 'bad_vehicle');
    end if;
    v_plate := nullif(btrim(coalesce(d ->> 'plate_number', '')), '');
    if char_length(v_plate) > 20 then return jsonb_build_object('ok', false, 'error', 'bad_plate'); end if;
  end if;

  -- all checks passed: write
  if v_phone is not null then update public.profiles set phone = '66' || substr(v_phone, 2) where id = u; end if;
  if p_kind = 'merchant' then
    select id into v_mid from public.merchants where profile_id = u order by created_at, id limit 1 for update;
    if v_mid is null then
      insert into public.merchants(profile_id, tambon_id, name, category, address, lat, lng, is_test, is_open)
      values (u, v_tambon, v_name, v_cat, v_addr, v_lat, v_lng, p.is_test, false);
    else
      update public.merchants set tambon_id = v_tambon, name = v_name, category = v_cat, address = v_addr, lat = v_lat, lng = v_lng, is_open = false
       where id = v_mid;
    end if;
  else
    insert into public.drivers(profile_id, vehicle_type, plate_number)
    values (u, v_vehicle::public.vehicle_type, v_plate)
    on conflict (profile_id) do update set vehicle_type = excluded.vehicle_type, plate_number = excluded.plate_number;
    update public.profiles set tambon_id = v_tambon where id = u; -- reserve tambon for pending jobs
  end if;
  insert into public.role_grants(profile_id, kind, status) values (u, p_kind, 'pending')
  on conflict (profile_id, kind) do update
    set status = 'pending', reason = null, approved_by = null, approved_at = null
  returning id into v_grant;
  return jsonb_build_object('ok', true, 'grant_id', v_grant);
end;
$$;

-- decide_grant: the team approves, rejects or suspends a request; only the owner touches staff grants; nobody decides their own or an owner grant.
create or replace function public.decide_grant(p_grant_id uuid, p_status text, p_reason text default null)
returns jsonb
language plpgsql security definer set search_path to 'public','pg_temp' as $$
declare
  u uuid := auth.uid(); g public.role_grants%rowtype; v_reason text := btrim(p_reason);
begin
  if u is null or not public.team_member(u) then return jsonb_build_object('ok', false, 'error', 'not_allowed'); end if;
  select * into g from public.role_grants where id = p_grant_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if g.profile_id = u then return jsonb_build_object('ok', false, 'error', 'own_grant'); end if;
  if g.kind = 'owner' or (g.kind = 'staff' and not public.grant_ok(u, 'owner')) then
    return jsonb_build_object('ok', false, 'error', 'not_allowed');
  end if;
  if not ((g.status = 'pending' and p_status in ('approved', 'rejected'))
       or (g.status = 'approved' and p_status = 'suspended')
       or (g.status = 'suspended' and p_status = 'approved')) then
    return jsonb_build_object('ok', false, 'error', 'bad_transition');
  end if;
  if p_status in ('rejected', 'suspended') and char_length(coalesce(v_reason, '')) < 3 then
    return jsonb_build_object('ok', false, 'error', 'reason_required');
  end if;
  if p_status = 'approved' and g.kind = 'merchant'
     and not exists (select 1 from public.merchants m where m.profile_id = g.profile_id and m.lat is not null and m.lng is not null) then
    return jsonb_build_object('ok', false, 'error', 'shop_no_pin');
  end if;

  update public.role_grants
     set status = p_status,
         reason = case when p_status = 'approved' then null else left(v_reason, 500) end,
         approved_by = case when p_status = 'approved' then u else approved_by end,
         approved_at = case when p_status = 'approved' then now() else approved_at end
   where id = g.id;
  insert into public.admin_actions(actor_id, target_id, action, note)
  values (u, g.profile_id, 'grant.' || p_status, g.kind || ': ' || coalesce(left(v_reason, 500), ''));
  return jsonb_build_object('ok', true, 'status', p_status);
end;
$$;

-- customer_shops: shops near a point (open, within 15 km) or every shop of a tambon (by slug), for anyone including logged-out visitors.
-- Never returns the shop's lat/lng; distance_km is rounded to 0.1 km. Test shops only for test/tester profiles.
create or replace function public.customer_shops(p_lat float8 default null, p_lng float8 default null, p_tambon text default null)
returns jsonb
language plpgsql stable security definer set search_path to 'public','pg_temp' as $$
declare
  v_tester boolean := exists (select 1 from public.profiles me where me.id = auth.uid() and (me.is_test or me.llp_tester));
  v_slug text := nullif(btrim(p_tambon), '');
  v_shops jsonb;
begin
  if p_lat is not null or p_lng is not null then
    if p_lat is null or p_lng is null or not (p_lat between -90 and 90) or not (p_lng between -180 and 180) then
      return jsonb_build_object('ok', false, 'error', 'bad_point');
    end if;
    select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name, 'category', x.category, 'tambon_id', x.tambon_id,
             'is_open', x.is_open, 'has_pin', true, 'distance_km', x.km, 'fee', public.delivery_fee_for(x.tambon_id, x.km))
             order by x.km, x.name, x.id), '[]'::jsonb)
      into v_shops
      from (select * from (
              select m.id, m.name, m.category, m.tambon_id, public.shop_open_at(m.is_open, m.hours_enabled, m.opening_hours) as is_open,
                     round(public.haversine_km(m.lat, m.lng, p_lat, p_lng)::numeric, 1)::float8 as km,
                     public.haversine_km(m.lat, m.lng, p_lat, p_lng) as raw_km
                from public.merchants m join public.tambons t on t.id = m.tambon_id
               where m.lat is not null and m.lng is not null
                 and (not m.is_test or v_tester)
                 and t.is_active and not coalesce(t.intake_blocked, false)
                 and public.grant_ok(m.profile_id, 'merchant')) s
             where s.is_open and s.raw_km <= 15
             order by s.raw_km, s.name, s.id limit 50) x;
  elsif v_slug is not null then
    select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name, 'category', x.category, 'tambon_id', x.tambon_id,
             'is_open', x.is_open, 'has_pin', x.has_pin, 'distance_km', null, 'fee', public.delivery_fee_for(x.tambon_id, null))
             order by x.is_open desc, x.name, x.id), '[]'::jsonb)
      into v_shops
      from (select m.id, m.name, m.category, m.tambon_id, public.shop_open_at(m.is_open, m.hours_enabled, m.opening_hours) as is_open,
                   (m.lat is not null and m.lng is not null) as has_pin
              from public.merchants m join public.tambons t on t.id = m.tambon_id
             where t.slug = v_slug and t.is_active and not coalesce(t.intake_blocked, false)
               and (not m.is_test or v_tester)
               and public.grant_ok(m.profile_id, 'merchant')
             order by public.shop_open_at(m.is_open, m.hours_enabled, m.opening_hours) desc, m.name, m.id limit 50) x;
  else
    return jsonb_build_object('ok', false, 'error', 'bad_point');
  end if;
  return jsonb_build_object('ok', true, 'shops', v_shops);
end;
$$;

-- grants: the three account RPCs are for signed-in users; customer_shops is the only one logged-out visitors may call.
revoke execute on function public.start_customer_profile(text, text), public.apply_for_grant(text, jsonb),
  public.decide_grant(uuid, text, text), public.customer_shops(float8, float8, text) from public, anon;
grant execute on function public.start_customer_profile(text, text), public.apply_for_grant(text, jsonb),
  public.decide_grant(uuid, text, text) to authenticated;
grant execute on function public.customer_shops(float8, float8, text) to anon, authenticated;
