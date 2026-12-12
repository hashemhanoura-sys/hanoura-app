-- Hanoura Kitchen Pro - Food Cost V3 - patch-02 (FIXED - FULL FILE)
-- Membership hardening + stock checks on REAL objects
-- REVIEW ONLY - DO NOT execute on production or existing Supabase project.
-- Apply order (throw-away DB only):
--   00_stubs.sql -> fc-schema-v3-final.sql -> patch-01 -> patch-02 -> patch-03 -> 05_fixtures.sql -> tests
-- Idempotent: safe to run twice.
-- NOTE: Earlier version checked for fc3_stock_levels which does NOT exist.
-- Real objects in schema are fc3_post_stock_count (function) + fc3_stock_counts (table).

\set ON_ERROR_STOP on

-- 1) fc3_kitchens: member-only read.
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
declare
  r record;
begin
  for r in select n.nspname as nsp, p.proname as proname, pg_get_function_identity_arguments(p.oid) as args
           from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'fc3\_%' loop
    execute format('revoke all on function public.%I(%s) from anon', r.proname, r.args);
    execute format('revoke all on function public.%I(%s) from public', r.proname, r.args);
  end loop;
end $$;

-- 4) Post-checks: fail loudly if membership hardening is incomplete.
do $$
declare
  bad int;
  src text;
begin
  -- 4a) fc3_kitchens must not keep tenant_read
  select count(*) into bad from pg_policies
  where schemaname = 'public' and tablename = 'fc3_kitchens' and policyname like '%tenant_read%';
  if bad > 0 then
    raise exception 'patch-02 post-check failed: fc3_kitchens still has tenant_read policy';
  end if;

  -- 4b) Stock check on the REAL objects: fc3_post_stock_count + fc3_stock_counts.
  select pg_get_functiondef(oid) into src from pg_proc
  where pronamespace = 'public'::regnamespace and proname = 'fc3_post_stock_count' limit 1;
  if src is null then
    raise exception 'patch-02 post-check failed: fc3_post_stock_count function not found - check schema';
  end if;
  if src not ilike '%fc3_role%' and src not ilike '%assert%' and src not ilike '%kitchen_members%' and src not ilike '%auth.uid%' then
    raise exception 'patch-02 post-check failed: fc3_post_stock_count has no membership check in its body';
  end if;

  -- fc3_stock_counts table must exist
  if not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
                 where n.nspname = 'public' and c.relname = 'fc3_stock_counts' and c.relkind = 'r') then
    raise exception 'patch-02 post-check failed: fc3_stock_counts table not found - check schema';
  end if;

  -- 4c) Every SECURITY DEFINER fc3 function must pin search_path.
  select count(*) into bad from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname like 'fc3\_%' and p.prosecdef
    and coalesce(array_to_string(p.proconfig, ','), '') not like '%search_path=%';
    if bad > 0 then
    raise exception 'patch-02 post-check failed: SECURITY DEFINER without pinned search_path';
  end if;
end $$;
