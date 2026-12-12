-- Hanoura Kitchen Pro - Food Cost V3 - patch-02 (RECREATED)
-- Membership hardening + stock_levels checks
-- REVIEW ONLY - DO NOT execute on production or existing Supabase project.
-- Apply order (throw-away DB only):
--   00_stubs.sql -> fc-schema-v3-final.sql -> patch-01 -> patch-02 -> patch-03 -> 05_fixtures.sql -> tests
-- NOTE: This file was recreated from the Phase 1 audit notes because no
-- original patch-02.sql file exists in the repo. Review carefully before staging.
-- Idempotent: safe to run twice.
-- Design: this patch does NOT drop/recreate fc3_stock_levels with a guessed
-- signature. It hardens grants + RLS on membership tables and FAILS LOUDLY
-- if fc3_stock_levels lacks a membership check, instead of silently assuming it.

\set ON_ERROR_STOP on

-- 1) fc3_kitchens: member-only read.
-- A user must only see kitchens they belong to.
do $$
begin
  if exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
             where n.nspname = 'public' and c.relname = 'fc3_kitchens' and c.relkind = 'r') then
    execute 'drop policy if exists fc3_kitchens_tenant_read on public.fc3_kitchens';
    execute 'drop policy if exists fc3_kitchens_read on public.fc3_kitchens';
    execute 'drop policy if exists fc3_kitchens_member_read on public.fc3_kitchens';
    execute 'alter table public.fc3_kitchens enable row level security';
    execute $q$
      create policy fc3_kitchens_member_read on public.fc3_kitchens
      for select to authenticated using (
        exists (select 1 from public.fc3_kitchen_members m
                where m.kitchen_id = id and m.user_id = auth.uid())
      )
    $q$;
  end if;
end $$;

-- 2) fc3_kitchen_members: own row + chef sees own kitchen members.
-- Cook: sees only own membership row.
-- Chef: sees members of kitchens where they are chef.
-- Outsider: sees nothing.
do $$
begin
  if exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
             where n.nspname = 'public' and c.relname = 'fc3_kitchen_members' and c.relkind = 'r') then
    execute 'drop policy if exists fc3_kitchen_members_tenant_read on public.fc3_kitchen_members';
    execute 'drop policy if exists fc3_kitchen_members_read on public.fc3_kitchen_members';
    execute 'drop policy if exists fc3_kitchen_members_member_read on public.fc3_kitchen_members';
    execute 'alter table public.fc3_kitchen_members enable row level security';
    execute $q$
      create policy fc3_kitchen_members_member_read on public.fc3_kitchen_members
      for select to authenticated using (
        user_id = auth.uid()
        or public.fc3_role(kitchen_id) = 'chef'
      )
    $q$;
  end if;
end $$;

-- 3) Grants hardening: anon must never execute any fc3 function.
do $$
begin
  -- Revoke is idempotent. If a function does not exist, this block still succeeds
  -- because we revoke on the schema level pattern via DO loop over pg_proc.
  for r in select n.nspname as nsp, p.proname as proname, pg_get_function_identity_arguments(p.oid) as args
           from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'fc3\_%' loop
    execute format('revoke all on function public.%I(%s) from anon', r.proname, r.args);
    execute format('revoke all on function public.%I(%s) from public', r.proname, r.args);
  end loop;
end $$;

-- 4) Post-checks: fail loudly if membership hardening is missing.
do $$
declare
  bad int;
  src text;
begin
  -- 4a) fc3_kitchens must have member-only policy, no tenant_read.
  select count(*) into bad from pg_policies
  where schemaname = 'public' and tablename = 'fc3_kitchens' and policyname like '%tenant_read%';
  if bad > 0 then
    raise exception 'patch-02 post-check failed: fc3_kitchens still has tenant_read policy';
  end if;

  -- 4b) fc3_stock_levels must exist and must check membership.
  -- It must contain a reference to fc3_role or an explicit membership assert
  -- in its body. If it does not, we refuse to proceed silently.
  select pg_get_functiondef(oid) into src from pg_proc
  where pronamespace = 'public'::regnamespace and proname = 'fc3_stock_levels' limit 1;
  if src is null then
    raise exception 'patch-02 post-check failed: fc3_stock_levels function not found - check schema';
  end if;
  if src not ilike '%fc3_role%' and src not ilike '%assert%' and src not ilike '%kitchen_members%' then
    raise exception 'patch-02 post-check failed: fc3_stock_levels has no membership check in its body - fix it in fc-schema-v3-final.sql before staging';
  end if;

  -- 4c) Every SECURITY DEFINER fc3 function must pin search_path.
  select count(*) into bad from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname like 'fc3\_%' and p.prosecdef
    and coalesce(array_to_string(p.proconfig, ','), '') not like '%search_path=%';
  if bad > 0 then
    raise exception 'patch-02 post-check failed: % SECURITY DEFINER fc3 functions without pinned search_path', bad;
  end if;
end $$;
