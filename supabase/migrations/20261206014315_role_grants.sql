-- One account, many roles: role_grants is the source of truth for merchant/driver/staff/owner.
-- profiles.role/approved stay as a legacy mirror (two-way sync) until the LINE bot moves in stage 3.

set local lock_timeout = '5s'; -- FK and triggers on profiles take strong locks: fail fast instead of queueing behind app traffic (retry on timeout)

create table public.role_grants (
  id uuid primary key default gen_random_uuid(),
  profile_id uuid not null references public.profiles(id) on delete cascade,
  kind text not null check (kind in ('merchant','driver','staff','owner')),
  status text not null default 'pending' check (status in ('pending','approved','rejected','suspended')),
  approved_by uuid references public.profiles(id) on delete set null,
  approved_at timestamptz,
  reason text check (char_length(reason) <= 500),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (profile_id, kind)
);

alter table public.role_grants enable row level security;
-- no insert/update/delete policy: writes go through RPCs only
create policy role_grants_select on public.role_grants for select to authenticated
  using (profile_id = auth.uid() or public.is_admin());
revoke all on public.role_grants from anon, authenticated;
grant select on public.role_grants to authenticated;

create trigger trg_role_grants_updated before update on public.role_grants
  for each row execute function public.set_updated_at();

-- helpers (internal)
create function public.grant_of(p_profile uuid, p_kind text) returns text
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select status from public.role_grants where profile_id = p_profile and kind = p_kind;
$$;

create function public.grant_ok(p_profile uuid, p_kind text) returns boolean
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select exists (
    select 1 from public.role_grants g join public.profiles p on p.id = g.profile_id
     where g.profile_id = p_profile and g.kind = p_kind and g.status = 'approved' and p.suspended_at is null);
$$;

create function public.team_member(p_profile uuid) returns boolean
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select public.grant_ok(p_profile,'staff') or public.grant_ok(p_profile,'owner');
$$;

create function public.legacy_role(p_profile uuid) returns public.user_role
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select case
    when public.grant_of(p_profile,'owner') = 'approved' then 'superadmin'
    when public.grant_of(p_profile,'merchant') = 'approved' then 'merchant'
    when public.grant_of(p_profile,'driver') = 'approved' then 'driver'
    when public.grant_of(p_profile,'merchant') in ('pending','suspended') then 'merchant'
    when public.grant_of(p_profile,'driver') in ('pending','suspended') then 'driver'
    else 'customer' end::public.user_role;
$$;

revoke execute on function public.grant_of(uuid,text), public.grant_ok(uuid,text),
  public.team_member(uuid), public.legacy_role(uuid) from public, anon, authenticated;

create function public.has_grant(p_kind text) returns boolean
language sql stable security definer set search_path to 'public','pg_temp' as $$
  select public.grant_ok(auth.uid(), p_kind);
$$;
revoke execute on function public.has_grant(text) from public;
grant execute on function public.has_grant(text) to anon, authenticated;

-- grant -> profiles (legacy mirror). app.grant_sync = 'on' stops the two triggers calling each other.
create function public.role_grants_sync_profile() returns trigger
language plpgsql security definer set search_path to 'public','pg_temp' as $$
declare v_id uuid := coalesce(new.profile_id, old.profile_id); v_role public.user_role;
begin
  if current_setting('app.grant_sync', true) = 'on' then return null; end if;
  perform set_config('app.grant_sync','on',true);
  v_role := public.legacy_role(v_id);
  update public.profiles
     set role = v_role,
         approved = case when v_role in ('customer','superadmin') then true
                         else public.grant_of(v_id, v_role::text) = 'approved' end
   where id = v_id
     and (role, approved) is distinct from
         (v_role, case when v_role in ('customer','superadmin') then true
                       else public.grant_of(v_id, v_role::text) = 'approved' end);
  perform set_config('app.grant_sync','off',true);
  return null;
end;
$$;
create trigger trg_role_grants_sync_profile after insert or update or delete on public.role_grants
  for each row execute function public.role_grants_sync_profile();

-- profiles (bot writes) -> grant, upward only: adds requests and approvals, never demotes.
-- ponytail: remove when stage 3 moves the LINE bot onto the grant RPCs.
create function public.profiles_sync_grants() returns trigger
language plpgsql security definer set search_path to 'public','pg_temp' as $$
begin
  if current_setting('app.grant_sync', true) = 'on' then return null; end if;
  if new.role in ('merchant','driver') then
    perform set_config('app.grant_sync','on',true);
    insert into public.role_grants(profile_id, kind, status, reason, approved_by, approved_at)
    values (new.id, new.role::text, case when new.approved then 'approved' else 'pending' end,
            'จากบอท LINE หรือหน้าเว็บเดิม',
            case when new.approved then auth.uid() end, case when new.approved then now() end)
    on conflict (profile_id, kind) do update
      set status = excluded.status,
          reason = case when excluded.status = 'pending' then null else role_grants.reason end,
          approved_by = case when excluded.status = 'approved' then auth.uid() end,
          approved_at = case when excluded.status = 'approved' then now() end
      where (excluded.status = 'approved' and role_grants.status in ('pending','rejected'))
         or (excluded.status = 'pending' and role_grants.status = 'rejected');
    perform set_config('app.grant_sync','off',true);
  end if;
  return null;
end;
$$;
create trigger trg_profiles_sync_grants after insert or update of role, approved on public.profiles
  for each row execute function public.profiles_sync_grants();

revoke execute on function public.role_grants_sync_profile(), public.profiles_sync_grants()
  from public, anon, authenticated;

-- data move. A suspended partner (live suspend set approved=false) moves as approved: grant_ok still blocks
-- them while suspended_at is set, and restoring them (admin_set_suspended) gives back an approved partner.
select set_config('app.grant_sync','on',true);
insert into public.role_grants(profile_id, kind, status, reason, approved_at)
select id, role::text, case when approved or suspended_at is not null then 'approved' else 'pending' end,
       'ย้ายจาก profiles.role', case when approved or suspended_at is not null then now() end
  from public.profiles where role in ('merchant','driver');
insert into public.role_grants(profile_id, kind, status, reason, approved_at)
select distinct profile_id, 'staff', 'approved', 'ย้ายจาก admin_scopes ส่วนกลาง', now()
  from public.admin_scopes where tambon_id is null;
select set_config('app.grant_sync','off',true);

do $$
declare want integer; got integer;
begin
  select (select count(*) from public.profiles where role in ('merchant','driver'))
       + (select count(distinct profile_id) from public.admin_scopes where tambon_id is null) into want;
  select count(*) into got from public.role_grants;
  if got <> want then raise exception 'role_grants backfill: % grants, expected %', got, want; end if;
  if exists (select 1 from public.profiles where public.legacy_role(id) <> role) then
    raise exception 'role_grants backfill: legacy_role differs from profiles.role';
  end if;
end;
$$;
