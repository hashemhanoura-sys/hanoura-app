-- Hanoura Kitchen Pro - Food Cost V3 - patch-01 (RECREATED)
-- Chef-only financial tables + cook waste isolation
-- REVIEW ONLY - DO NOT execute on production or existing Supabase project.
-- Apply order (throw-away DB only):
--   00_stubs.sql -> fc-schema-v3-final.sql -> patch-01 -> patch-02 -> patch-03 -> 05_fixtures.sql -> tests
-- NOTE: This file was recreated from the Phase 1 audit notes because no
-- original patch-01.sql file exists in the repo. Review carefully before staging.
-- Idempotent: safe to run twice. patch-03 repeats the chef-only part + adds cost views.

\set ON_ERROR_STOP on

-- 1) Chef-only financial tables (same list as patch-03, idempotent).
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

-- 2) Waste requests isolation (COMMON table, but NOT fully open).
-- Chef: sees all waste in own kitchen.
-- Cook: sees ONLY own requests (requested_by = auth.uid()).
-- Outsider / non-member: sees nothing (fc3_role returns null).
-- Direct INSERT/UPDATE/DELETE stay blocked - writes go only via RPCs.
do $$
begin
  if exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
             where n.nspname = 'public' and c.relname = 'fc3_waste_requests' and c.relkind = 'r') then
    execute 'drop policy if exists fc3_waste_requests_tenant_read on public.fc3_waste_requests';
    execute 'drop policy if exists fc3_waste_requests_read on public.fc3_waste_requests';
    execute 'drop policy if exists fc3_waste_requests_chef_read on public.fc3_waste_requests';
    execute 'drop policy if exists fc3_waste_requests_cook_own on public.fc3_waste_requests';
    execute 'alter table public.fc3_waste_requests enable row level security';
    execute $q$
      create policy fc3_waste_requests_tenant_read on public.fc3_waste_requests
      for select to authenticated using (
        public.fc3_role(kitchen_id) = 'chef'
        or (public.fc3_role(kitchen_id) = 'cook' and requested_by = auth.uid())
      )
    $q$;
  end if;
end $$;

-- 3) Post-check: no tenant_read policy may remain on chef-only tables.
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
    raise exception 'patch-01 post-check failed: % tenant_read policies remain on chef-only tables', leftover;
  end if;
end $$;
