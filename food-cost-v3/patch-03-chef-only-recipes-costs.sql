-- Hanoura Kitchen Pro - Food Cost V3 - patch-03
-- Chef-only recipes + cost views
-- REVIEW ONLY - DO NOT execute on production or existing Supabase project.
-- Apply order (throw-away DB only):
--   00_stubs.sql -> fc-schema-v3-final.sql -> patch-01 -> patch-02 -> patch-03 -> 05_fixtures.sql -> tests
-- Purpose: close the gap left by patch-01 which left fc3_recipes / fc3_recipe_lines
-- readable by cook. After this patch, ALL cost-bearing tables are chef-only,
-- and cost views respect RLS via security_invoker.
-- Idempotent: safe to run twice. Fails loudly if a tenant_read policy remains.

\set ON_ERROR_STOP on

-- 1) Chef-only tables: drop any tenant_read / generic read policy, create chef-only policy.
--    COMMON tables are deliberately NOT in this list:
--    fc3_items, fc3_item_units, fc3_waste_requests stay readable per patch-01 rules.
do $$
declare
  t text;
  chef_tables text[] := array[
    'fc3_recipes',
    'fc3_recipe_lines',
    'fc3_recipe_prices',
    'fc3_recipe_cost_snapshots',
    'fc3_item_balances',
    'fc3_movements',
    'fc3_movement_valuations',
    'fc3_cost_history',
    'fc3_valuation_history',
    'fc3_opening_balances',
    'fc3_purchases',
    'fc3_purchase_lines',
    'fc3_receipts',
    'fc3_receipt_lines',
    'fc3_production_runs',
    'fc3_operations',
    'fc3_stock_counts',
    'fc3_periods',
    'fc3_period_balances'
  ];
begin
  foreach t in array chef_tables loop
    if exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
               where n.nspname = 'public' and c.relname = t and c.relkind = 'r') then
      execute format('drop policy if exists %I on public.%I', t || '_tenant_read', t);
      execute format('drop policy if exists %I on public.%I', t || '_read', t);
      execute format('drop policy if exists %I on public.%I', t || '_chef_read', t);
      execute format('alter table public.%I enable row level security', t);
      execute format(
        'create policy %I on public.%I for select to authenticated using (public.fc3_role(kitchen_id) = %L)',
        t || '_chef_read', t, 'chef'
      );
    end if;
  end loop;
end $$;

-- 2) Cost views: make them respect RLS of underlying tables.
do $$
declare
  v text;
  cost_views text[] := array[
    'fc3_recipe_current_cost',
    'fc3_low_stock',
    'fc3_received_purchases_export',
    'fc3_purchase_line_receipts'
  ];
begin
  foreach v in array cost_views loop
    if exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
               where n.nspname = 'public' and c.relname = v and c.relkind in ('v','m')) then
      execute format('alter view public.%I set (security_invoker = true)', v);
    end if;
  end loop;
end $$;

-- 3) Post-check: fail loudly if any tenant_read policy survived on chef-only tables.
do $$
declare
  leftover int;
begin
  select count(*) into leftover
  from pg_policies
  where schemaname = 'public'
    and tablename in (
      'fc3_recipes','fc3_recipe_lines','fc3_recipe_prices','fc3_recipe_cost_snapshots',
      'fc3_item_balances','fc3_movements','fc3_movement_valuations',
      'fc3_cost_history','fc3_valuation_history','fc3_opening_balances',
      'fc3_purchases','fc3_purchase_lines','fc3_receipts','fc3_receipt_lines',
      'fc3_production_runs','fc3_operations','fc3_stock_counts',
      'fc3_periods','fc3_period_balances'
    )
    and policyname like '%tenant_read%';

  if leftover > 0 then
    raise exception 'patch-03 post-check failed: % tenant_read policies remain on chef-only tables', leftover;
  end if;

  select count(*) into leftover
  from pg_policies
  where schemaname = 'public'
    and tablename in ('fc3_recipes','fc3_recipe_lines')
    and policyname like '%chef_read%';
  if leftover <> 2 then
    raise exception 'patch-03 post-check failed: fc3_recipes / fc3_recipe_lines chef_read policies missing (found %)', leftover;
  end if;
end $$;
