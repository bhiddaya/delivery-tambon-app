-- Read-only check, run after all role_grants migrations are applied. Empty result = pass.
-- Lists public functions that still mention the words role/approved (after removing auth.role() and the string literals 'role'/'approved').
-- Allow-list: each name may still mention role/approved on purpose.
select p.proname as function_still_reading_role_or_approved
  from pg_proc p
 where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
   and regexp_replace(regexp_replace(p.prosrc, 'auth\.role\(\)', '', 'gi'), '''(role|approved)''', '', 'g') ~ '\m(role|approved)\M'
   and p.proname <> all (array[
     'legacy_role',                     -- builds the legacy role value from grants (display and mirror)
     'role_grants_sync_profile',        -- grant -> profiles.role/approved mirror (stage 3 removes it)
     'profiles_sync_grants',            -- profiles (bot writes) -> grants, upward only (stage 3 removes it)
     'set_default_approval',            -- legacy profile trigger, kept while the bot still writes the columns
     'profiles_guard_self_privilege',   -- legacy profile trigger
     'profiles_partner_role_line_only', -- legacy profile trigger
     'profiles_protect_partner',        -- legacy profile trigger
     'profiles_guard_order_flag',       -- guards profiles.can_order_as_customer, which stays until stage 3
     'profiles_guard_self_insert',      -- live guard 20261205204306: blocks self-insert of staff roles, reads new.role on purpose
     'tambon_admin_grant',              -- tambon agents (kept on purpose)
     'tambon_admin_revoke',
     'customer_chat_add',               -- writes customer_chat_turns.role (who spoke), not profiles.role
     'customer_chat_context',           -- reads customer_chat_turns.role, not profiles.role
     'profiles_suspension_guard',       -- guards writes to the profiles.approved column itself (kept on purpose)
     'admin_set_suspended',             -- writes the legacy profiles.approved mirror when suspending/restoring (value comes from grants)
     'line_my_status',                  -- 'role'/'approved' are aliases of legacy_role()/grant_ok() values, not column reads
     'line_whoami',                     -- same: aliases of legacy_role()/grant_ok()
     'line_slip_target',                -- 'role' is an alias of legacy_role()
     'line_finance_flow',               -- 'role' is an alias of legacy_role()
     'message_flow',                    -- 'role' is an alias of legacy_role()
     'line_staff_context',              -- 'role' is an alias of role_grants.kind
     'admin_stats_snapshot',            -- 'role' is an alias in profiles_by_role (built from role_grants)
     'delivery_overview_core',          -- 'approved' is an alias of grant_ok(driver)
     'staff_tambon_detail'              -- 'approved' is an alias of grant_ok(merchant/driver)
   ])
 order by 1;
