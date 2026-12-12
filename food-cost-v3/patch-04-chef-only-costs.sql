-- Hanoura Kitchen Pro - Food Cost V3 - patch-04 (FULL FILE)
-- Chef-only cost tables + view
-- REVIEW ONLY - throw-away DB only
-- Apply order: 00_stubs -> schema -> patch-01 -> patch-02 -> patch-03 -> patch-04 -> 05_fixtures -> tests
-- Idempotent: safe to run twice.

\set ON_ERROR_STOP on

-- 1) Cost tables: drop EVERY policy, keep only chef_read.
-- Tables: fc3_recipe_prices, fc3_recipe_cost_snapshots
-- Some have kitchen_id, some have recipe_id -> join to fc3_recipes to get kitchen_id.
do $do$
declare
  t text;
  has_kitchen boolean;
  has_recipe boolean;
  r record;
begin
  foreach t in array array['fc3_recipe_prices','fc3_recipe_cost_snapshots'] loop
    if exists (select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relname=t and c.relkind='r') then
      -- drop all existing policies on this table
      for r in select policyname from pg_policies where schemaname='public' and tablename=t loop
        execute format('drop policy if exists %I on public.%I', r.policyname, t);
      end loop;
      execute format('alter table public.%I enable row level security', t);

      select exists (select 1 from information_schema.columns where table_schema='public' and table_name=t and column_name='kitchen_id') into has_kitchen;
      select exists (select 1 from information_schema.columns where table_schema='public' and table_name=t and column_name='recipe_id') into has_recipe;

      if has_kitchen then
        execute format('create policy %I on public.%I for select to authenticated using (public.fc3_role(kitchen_id) = %L)', t || '_chef_read', t, 'chef');
        raise notice 'patch-04: chef_read on % via kitchen_id', t;
      elsif has_recipe then
        execute format('create policy %I on public.%I for select to authenticated using (exists (select 1 from public.fc3_recipes r where r.id = %I.recipe_id and public.fc3_role(r.kitchen_id) = %L))', t || '_chef_read', t, t, 'chef');
        raise notice 'patch-04: chef_read on % via recipe_id join', t;
      else
        raise notice 'patch-04: skipping % - no kitchen_id nor recipe_id', t;
      end if;
    else
      raise notice 'patch-04: table % not found, skipping', t;
    end if;
  end loop;
end $do$;

-- 2) View fc3_recipe_current_cost must respect RLS (security_invoker=true)
-- If it is a view, set security_invoker. If it is a table, it is already handled by RLS above.
do $do$
begin
  if exists (select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relname='fc3_recipe_current_cost' and c.relkind='v') then
    execute 'alter view public.fc3_recipe_current_cost set (security_invoker = true)';
    raise notice 'patch-04: security_invoker=true on fc3_recipe_current_cost';
  end if;
end $do$;

-- 3) Post-check: cost tables must have ONLY chef_read, no member/tenant policies left.
do $do$
declare
  v_remaining text;
begin
  select string_agg(tablename || '.' || policyname, ', ') into v_remaining
  from pg_policies
  where schemaname='public' and tablename in ('fc3_recipe_prices','fc3_recipe_cost_snapshots')
    and policyname <> tablename || '_chef_read';
  if v_remaining is not null then
    raise exception 'patch-04 post-check failed: non-chef policies remain: %', v_remaining;
  end if;
end $do$;
