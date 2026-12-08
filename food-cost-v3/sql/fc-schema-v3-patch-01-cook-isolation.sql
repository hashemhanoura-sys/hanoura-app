-- ============================================================
-- Hanoura Kitchen Pro - Food Cost V3 - PATCH 01: cook isolation
--
-- STATUS: written for review. NOT EXECUTED anywhere.
-- Run ONLY on the separate staging Supabase project, AFTER
-- fc-schema-v3-final.sql has been applied there unchanged.
-- NEVER run on the production project.
--
-- Decisions implemented:
--  1. fc3_post_production stays chef-only (no change needed here).
--  2. cook cannot read item prices/costs, recipe costs or financial
--     purchase data: enforced by RLS and function roles, not by the UI.
--  3. store is still excluded (fc3_role only accepts chef / cook).
--
-- Tables left readable by chef AND cook (no cost columns):
--   fc3_items, fc3_item_units, fc3_recipes, fc3_recipe_lines
-- ============================================================

begin;

-- ------------------------------------------------------------
-- 0. Preconditions: the original schema must be present.
-- ------------------------------------------------------------
do $$
begin
  if to_regclass('public.fc3_waste_requests') is null
     or to_regprocedure('public.fc3_role(uuid)') is null
     or to_regprocedure('public.fc3_assert_role(uuid,text[])') is null
     or to_regprocedure('public.fc3_calc_recipe_cost(uuid,uuid,integer)') is null then
    raise exception 'Apply fc-schema-v3-final.sql first';
  end if;
end $$;

-- ------------------------------------------------------------
-- 1. Financial tables: read access for chef only.
-- ------------------------------------------------------------

drop policy if exists fc3_operations_tenant_read on public.fc3_operations;
create policy fc3_operations_chef_read on public.fc3_operations
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_movements_tenant_read on public.fc3_movements;
create policy fc3_movements_chef_read on public.fc3_movements
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_item_balances_tenant_read on public.fc3_item_balances;
create policy fc3_item_balances_chef_read on public.fc3_item_balances
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_movement_valuations_tenant_read on public.fc3_movement_valuations;
create policy fc3_movement_valuations_chef_read on public.fc3_movement_valuations
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_cost_history_tenant_read on public.fc3_cost_history;
create policy fc3_cost_history_chef_read on public.fc3_cost_history
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_valuation_history_tenant_read on public.fc3_valuation_history;
create policy fc3_valuation_history_chef_read on public.fc3_valuation_history
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_recipe_prices_tenant_read on public.fc3_recipe_prices;
create policy fc3_recipe_prices_chef_read on public.fc3_recipe_prices
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_recipe_snapshots_tenant_read on public.fc3_recipe_cost_snapshots;
create policy fc3_recipe_snapshots_chef_read on public.fc3_recipe_cost_snapshots
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_opening_balances_tenant_read on public.fc3_opening_balances;
create policy fc3_opening_balances_chef_read on public.fc3_opening_balances
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_purchases_tenant_read on public.fc3_purchases;
create policy fc3_purchases_chef_read on public.fc3_purchases
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_purchase_lines_tenant_read on public.fc3_purchase_lines;
create policy fc3_purchase_lines_chef_read on public.fc3_purchase_lines
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_receipts_tenant_read on public.fc3_receipts;
create policy fc3_receipts_chef_read on public.fc3_receipts
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_receipt_lines_tenant_read on public.fc3_receipt_lines;
create policy fc3_receipt_lines_chef_read on public.fc3_receipt_lines
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_production_runs_tenant_read on public.fc3_production_runs;
create policy fc3_production_runs_chef_read on public.fc3_production_runs
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_periods_tenant_read on public.fc3_periods;
create policy fc3_periods_chef_read on public.fc3_periods
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_period_balances_tenant_read on public.fc3_period_balances;
create policy fc3_period_balances_chef_read on public.fc3_period_balances
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_stock_counts_tenant_read on public.fc3_stock_counts;
create policy fc3_stock_counts_chef_read on public.fc3_stock_counts
for select to authenticated using (public.fc3_role(kitchen_id) = 'chef');

-- ------------------------------------------------------------
-- 2. Waste requests: chef sees all, cook sees only own requests.
-- ------------------------------------------------------------

drop policy if exists fc3_waste_requests_tenant_read on public.fc3_waste_requests;
create policy fc3_waste_requests_read on public.fc3_waste_requests
for select to authenticated
using (
  public.fc3_role(kitchen_id) = 'chef'
  or (public.fc3_role(kitchen_id) = 'cook' and requested_by = auth.uid())
);

-- ------------------------------------------------------------
-- 3. fc3_recipe_cost: chef only (it returns total / per-portion cost).
-- Same signature, so existing grants are preserved.
-- ------------------------------------------------------------

create or replace function public.fc3_recipe_cost(p_kitchen_id uuid, p_recipe_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_rec public.fc3_recipes%rowtype; v_calc jsonb; v_total numeric;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  select * into v_rec from public.fc3_recipes r where r.kitchen_id = p_kitchen_id and r.id = p_recipe_id;
  if not found then raise exception 'Recipe not found'; end if;
  v_calc := public.fc3_calc_recipe_cost(p_kitchen_id, p_recipe_id);
  v_total := (v_calc->>'total')::numeric;
  return jsonb_build_object('total', v_total, 'per_portion', v_total / v_rec.portions,
    'per_yield_unit', case when v_rec.batch_yield_qty is null then null else v_total / v_rec.batch_yield_qty end,
    'missing_items', v_calc->'missing');
end; $$;

-- ------------------------------------------------------------
-- 4. fc3_stock_levels: quantities only, NO cost columns.
-- Available to chef and cook; replaces fc3_low_stock for cook
-- (that view reads item balances, which are now chef-only).
-- ------------------------------------------------------------

create or replace function public.fc3_stock_levels(p_kitchen_id uuid)
returns table (
  item_id uuid, item_code text, name text, category text, base_unit text,
  on_hand numeric, minimum_stock numeric, is_low boolean, is_active boolean
)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef','cook']::text[]);
  return query
  select i.id, i.item_code, i.name, i.category, i.base_unit,
         coalesce(b.on_hand, 0)::numeric, i.minimum_stock,
         (i.minimum_stock > 0 and coalesce(b.on_hand, 0) < i.minimum_stock),
         i.is_active
  from public.fc3_items i
  left join public.fc3_item_balances b
    on b.kitchen_id = i.kitchen_id and b.item_id = i.id
  where i.kitchen_id = p_kitchen_id
  order by i.name;
end; $$;

revoke all on function public.fc3_stock_levels(uuid) from public, anon, authenticated;
grant execute on function public.fc3_stock_levels(uuid) to authenticated;

-- ------------------------------------------------------------
-- 5. Post-conditions: fail the whole patch if anything is off.
-- ------------------------------------------------------------
do $$
declare v_bad text;
begin
  -- No remaining policy on a financial table may admit cook.
  select string_agg(tablename || '.' || policyname, ', ') into v_bad
  from pg_policies
  where schemaname = 'public'
    and tablename in ('fc3_operations','fc3_movements','fc3_item_balances',
      'fc3_movement_valuations','fc3_cost_history','fc3_valuation_history',
      'fc3_recipe_prices','fc3_recipe_cost_snapshots','fc3_opening_balances',
      'fc3_purchases','fc3_purchase_lines','fc3_receipts','fc3_receipt_lines',
      'fc3_production_runs','fc3_periods','fc3_period_balances','fc3_stock_counts')
    and qual not like '%''chef''%';
  if v_bad is not null then
    raise exception 'Financial policy not chef-only: %', v_bad;
  end if;

  -- Every fc3_* table must still have RLS enabled.
  select string_agg(c.relname, ', ') into v_bad
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind = 'r'
    and c.relname like 'fc3\_%' and not c.relrowsecurity;
  if v_bad is not null then
    raise exception 'RLS disabled on: %', v_bad;
  end if;

  -- The new function must not be executable by anon / PUBLIC.
  if has_function_privilege('anon', 'public.fc3_stock_levels(uuid)', 'execute') then
    raise exception 'anon can execute fc3_stock_levels';
  end if;
end $$;

commit;
