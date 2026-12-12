-- Hanoura Kitchen Pro - Food Cost V3 - patch-03 (FIXED - FULL FILE)
-- Chef-only recipes + costs
-- REVIEW ONLY - DO NOT execute on production or existing Supabase project.
-- Apply order (throw-away DB only):
--   00_stubs.sql -> fc-schema-v3-final.sql -> patch-01 -> patch-02 -> patch-03 -> 05_fixtures.sql -> tests
-- Idempotent: safe to run twice.
-- Design: cook must NOT read chef-only tables (recipes costs, period balances).
-- Chef can read. Tenant_read on chef-only tables must be removed.

\set ON_ERROR_STOP on

-- 1) Drop tenant_read on all chef-only tables, if the table/policy exists.
-- Dynamic loop so a missing table does NOT fail.
do $$
declare
  r record;
begin
  for r in
    select schemaname, tablename, policyname
    from pg_policies
    where schemaname = 'public'
      and policyname = 'tenant_read'
      and tablename in (
        'fc3_recipes',
        'fc3_recipe_ingredients',
        'fc3_recipe_costs',
        'fc3_purchase_lines',
        'fc3_receipt_lines',
        'fc3_periods',
        'fc3_period_balances',
        'fc3_stock_counts',
        'fc3_waste_requests',
        'fc3_waste'
      )
  loop
    execute format('drop policy if exists %I on %I.%I', r.policyname, r.schemaname, r.tablename);
    raise notice 'dropped tenant_read on %', r.tablename;
  end loop;
end $$;

-- 2) Create chef-only read policies on tables that exist and have kitchen_id.
-- Cook gets nothing on these tables. Chef gets read via fc3_role().
do $$
declare
  t text;
begin
  foreach t in array array[
    'fc3_recipes',
    'fc3_recipe_ingredients',
    'fc3_recipe_costs',
    'fc3_periods',
    'fc3_period_balances',
    'fc3_stock_counts'
  ] loop
    if exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
               where n.nspname = 'public' and c.relname = t and c.relkind = 'r')
       and exists (select 1 from information_schema.columns
                   where table_schema = 'public' and table_name = t and column_name = 'kitchen_id') then
      execute format('drop policy if exists %I on public.%I', t || '_chef_read', t);
      execute format('drop policy if exists %I on public.%I', t || '_read', t);
      execute format('alter table public.%I enable row level security', t);
      execute format(
        'create policy %I on public.%I for select to authenticated using (public.fc3_role(kitchen_id) = %L)',
        t || '_chef_read', t, 'chef'
      );
      raise notice 'created chef_read on %', t;
    else
      raise notice 'skipping chef_read on % (table or kitchen_id missing)', t;
    end if;
  end loop;
end $$;

-- 3) Post-check with DETAIL: show exactly which tenant_read remains.
do $$
declare
  v_remaining text;
begin
  select string_agg(tablename || '.' || policyname, ', ')
    into v_remaining
  from pg_policies
  where schemaname = 'public'
    and policyname = 'tenant_read'
    and tablename in (
      'fc3_recipes',
      'fc3_recipe_ingredients',
      'fc3_recipe_costs',
      'fc3_purchase_lines',
      'fc3_receipt_lines',
      'fc3_periods',
      'fc3_period_balances',
      'fc3_stock_counts',
      'fc3_waste_requests',
      'fc3_waste'
    );

  if v_remaining is not null then
    raise exception 'patch-03 post-check failed: remaining tenant_read: %', v_remaining;
  end if;
end $$;
