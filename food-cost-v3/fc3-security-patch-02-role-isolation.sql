-- ============================================================
-- Hanoura Kitchen Pro - Food Cost V3
-- Patch 02: isolate chef and cook data access
--
-- Apply only after the complete V3 schema, on an isolated staging DB.
-- Do not run on production or the existing V2 database.
--
-- chef: full kitchen access
-- cook: item master, units, safe stock quantities, own waste requests
-- cook: no recipe/cost/purchase/receipt/financial/period/production data
-- ============================================================

begin;

-- Remove the original tenant-wide SELECT policies.
drop policy if exists fc3_items_tenant_read on public.fc3_items;
drop policy if exists fc3_item_units_tenant_read on public.fc3_item_units;
drop policy if exists fc3_operations_tenant_read on public.fc3_operations;
drop policy if exists fc3_movements_tenant_read on public.fc3_movements;
drop policy if exists fc3_item_balances_tenant_read on public.fc3_item_balances;
drop policy if exists fc3_movement_valuations_tenant_read on public.fc3_movement_valuations;
drop policy if exists fc3_cost_history_tenant_read on public.fc3_cost_history;
drop policy if exists fc3_recipes_tenant_read on public.fc3_recipes;
drop policy if exists fc3_recipe_lines_tenant_read on public.fc3_recipe_lines;
drop policy if exists fc3_recipe_prices_tenant_read on public.fc3_recipe_prices;
drop policy if exists fc3_opening_balances_tenant_read on public.fc3_opening_balances;
drop policy if exists fc3_purchases_tenant_read on public.fc3_purchases;
drop policy if exists fc3_purchase_lines_tenant_read on public.fc3_purchase_lines;
drop policy if exists fc3_receipts_tenant_read on public.fc3_receipts;
drop policy if exists fc3_receipt_lines_tenant_read on public.fc3_receipt_lines;
drop policy if exists fc3_valuation_history_tenant_read on public.fc3_valuation_history;
drop policy if exists fc3_periods_tenant_read on public.fc3_periods;
drop policy if exists fc3_period_balances_tenant_read on public.fc3_period_balances;
drop policy if exists fc3_stock_counts_tenant_read on public.fc3_stock_counts;
drop policy if exists fc3_waste_requests_tenant_read on public.fc3_waste_requests;
drop policy if exists fc3_production_runs_tenant_read on public.fc3_production_runs;
drop policy if exists fc3_recipe_snapshots_tenant_read on public.fc3_recipe_cost_snapshots;

-- Make this patch safely re-runnable.
drop policy if exists fc3_items_role_read on public.fc3_items;
drop policy if exists fc3_item_units_role_read on public.fc3_item_units;
drop policy if exists fc3_operations_chef_read on public.fc3_operations;
drop policy if exists fc3_movements_chef_read on public.fc3_movements;
drop policy if exists fc3_item_balances_chef_read on public.fc3_item_balances;
drop policy if exists fc3_movement_valuations_chef_read on public.fc3_movement_valuations;
drop policy if exists fc3_cost_history_chef_read on public.fc3_cost_history;
drop policy if exists fc3_recipes_chef_read on public.fc3_recipes;
drop policy if exists fc3_recipe_lines_chef_read on public.fc3_recipe_lines;
drop policy if exists fc3_recipe_prices_chef_read on public.fc3_recipe_prices;
drop policy if exists fc3_opening_balances_chef_read on public.fc3_opening_balances;
drop policy if exists fc3_purchases_chef_read on public.fc3_purchases;
drop policy if exists fc3_purchase_lines_chef_read on public.fc3_purchase_lines;
drop policy if exists fc3_receipts_chef_read on public.fc3_receipts;
drop policy if exists fc3_receipt_lines_chef_read on public.fc3_receipt_lines;
drop policy if exists fc3_valuation_history_chef_read on public.fc3_valuation_history;
drop policy if exists fc3_periods_chef_read on public.fc3_periods;
drop policy if exists fc3_period_balances_chef_read on public.fc3_period_balances;
drop policy if exists fc3_stock_counts_chef_read on public.fc3_stock_counts;
drop policy if exists fc3_waste_requests_role_read on public.fc3_waste_requests;
drop policy if exists fc3_production_runs_chef_read on public.fc3_production_runs;
drop policy if exists fc3_recipe_snapshots_chef_read on public.fc3_recipe_cost_snapshots;

-- Both roles may read item master data and item-specific units.
create policy fc3_items_role_read on public.fc3_items
for select to authenticated
using (public.fc3_role(kitchen_id) in ('chef','cook'));

create policy fc3_item_units_role_read on public.fc3_item_units
for select to authenticated
using (public.fc3_role(kitchen_id) in ('chef','cook'));

-- Chef-only tables: operational ledger and all financial/costing records.
create policy fc3_operations_chef_read on public.fc3_operations
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_movements_chef_read on public.fc3_movements
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_item_balances_chef_read on public.fc3_item_balances
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_movement_valuations_chef_read on public.fc3_movement_valuations
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_cost_history_chef_read on public.fc3_cost_history
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_recipes_chef_read on public.fc3_recipes
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_recipe_lines_chef_read on public.fc3_recipe_lines
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_recipe_prices_chef_read on public.fc3_recipe_prices
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_opening_balances_chef_read on public.fc3_opening_balances
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_purchases_chef_read on public.fc3_purchases
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_purchase_lines_chef_read on public.fc3_purchase_lines
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_receipts_chef_read on public.fc3_receipts
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_receipt_lines_chef_read on public.fc3_receipt_lines
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_valuation_history_chef_read on public.fc3_valuation_history
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_periods_chef_read on public.fc3_periods
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_period_balances_chef_read on public.fc3_period_balances
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_stock_counts_chef_read on public.fc3_stock_counts
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

-- Chef sees all waste requests; cook sees only requests they created.
create policy fc3_waste_requests_role_read on public.fc3_waste_requests
for select to authenticated
using (
  public.fc3_role(kitchen_id) = 'chef'
  or (
    public.fc3_role(kitchen_id) = 'cook'
    and requested_by = (select auth.uid())
  )
);

create policy fc3_production_runs_chef_read on public.fc3_production_runs
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

create policy fc3_recipe_snapshots_chef_read on public.fc3_recipe_cost_snapshots
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

-- Safe stock RPC. Unlike fc3_item_balances, this returns no cost/value fields.
create or replace function public.fc3_stock_levels(p_kitchen_id uuid)
returns table (
  kitchen_id uuid,
  item_id uuid,
  item_code text,
  item_name text,
  base_unit text,
  on_hand numeric,
  minimum_stock numeric,
  is_low boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform public.fc3_assert_role(
    p_kitchen_id,
    array['chef','cook']::text[]
  );

  return query
  select
    i.kitchen_id,
    i.id,
    i.item_code,
    i.name,
    i.base_unit,
    coalesce(b.on_hand, 0::numeric),
    i.minimum_stock,
    (coalesce(b.on_hand, 0::numeric) < i.minimum_stock)
  from public.fc3_items i
  left join public.fc3_item_balances b
    on b.kitchen_id = i.kitchen_id
   and b.item_id = i.id
  where i.kitchen_id = p_kitchen_id
    and i.is_active
  order by i.name;
end;
$$;

revoke all on function public.fc3_stock_levels(uuid)
from public, anon, authenticated;
grant execute on function public.fc3_stock_levels(uuid)
to authenticated;

commit;

-- ============================================================
-- END PATCH 02
-- This patch has NOT been executed against PostgreSQL/Supabase.
-- Before use, verify the frontend uses fc3_stock_levels for cook stock
-- quantities and test chef/cook access on an isolated staging database.
-- ============================================================
