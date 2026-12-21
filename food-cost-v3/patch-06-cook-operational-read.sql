-- Hanoura Kitchen Pro - Food Cost V3
-- Patch 06: cook operational read access without cost leakage
-- Safe to re-run. Run after fc-schema-v3-final-FIXED.sql and patch-05.
--
-- Cook may read recipes, recipe lines, and receipts directly because
-- those tables contain no price/cost columns.
--
-- Balances, movements, purchases, purchase lines, and receipt lines
-- remain chef-only as raw tables because they contain cost, price,
-- supplier, invoice, currency, or exchange-rate data. Cook receives
-- quantity/operational-only views instead.

begin;

-- Role helper used by policies and operational views.
revoke all on function public.fc3_role(uuid) from public, anon;
grant execute on function public.fc3_role(uuid) to authenticated;

-- Ensure RLS is enabled on every table touched by this patch.
alter table public.fc3_recipes enable row level security;
alter table public.fc3_recipe_lines enable row level security;
alter table public.fc3_receipts enable row level security;
alter table public.fc3_item_balances enable row level security;
alter table public.fc3_movements enable row level security;
alter table public.fc3_purchases enable row level security;
alter table public.fc3_purchase_lines enable row level security;
alter table public.fc3_receipt_lines enable row level security;

-- Authenticated users get SELECT only. RLS decides chef vs cook rows.
-- All writes must continue through SECURITY DEFINER RPC functions.
revoke all on table
  public.fc3_recipes,
  public.fc3_recipe_lines,
  public.fc3_receipts,
  public.fc3_item_balances,
  public.fc3_movements,
  public.fc3_purchases,
  public.fc3_purchase_lines,
  public.fc3_receipt_lines
from public, anon;

revoke insert, update, delete, truncate, references, trigger on table
  public.fc3_recipes,
  public.fc3_recipe_lines,
  public.fc3_receipts,
  public.fc3_item_balances,
  public.fc3_movements,
  public.fc3_purchases,
  public.fc3_purchase_lines,
  public.fc3_receipt_lines
from authenticated;

grant select on table
  public.fc3_recipes,
  public.fc3_recipe_lines,
  public.fc3_receipts,
  public.fc3_item_balances,
  public.fc3_movements,
  public.fc3_purchases,
  public.fc3_purchase_lines,
  public.fc3_receipt_lines
to authenticated;

-- Safe operational tables: chef and cook may read their kitchen rows.
drop policy if exists fc3_recipes_chef_only on public.fc3_recipes;
drop policy if exists fc3_recipes_operational_read on public.fc3_recipes;
create policy fc3_recipes_operational_read
  on public.fc3_recipes
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) in ('chef', 'cook'));

drop policy if exists fc3_recipe_lines_chef_only on public.fc3_recipe_lines;
drop policy if exists fc3_recipe_lines_operational_read on public.fc3_recipe_lines;
create policy fc3_recipe_lines_operational_read
  on public.fc3_recipe_lines
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) in ('chef', 'cook'));

drop policy if exists fc3_receipts_chef_only on public.fc3_receipts;
drop policy if exists fc3_receipts_operational_read on public.fc3_receipts;
create policy fc3_receipts_operational_read
  on public.fc3_receipts
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) in ('chef', 'cook'));

-- Sensitive raw tables remain chef-only.
drop policy if exists fc3_balances_chef_only on public.fc3_item_balances;
drop policy if exists fc3_item_balances_operational_read on public.fc3_item_balances;
create policy fc3_balances_chef_only
  on public.fc3_item_balances
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_movements_chef_only on public.fc3_movements;
drop policy if exists fc3_movements_operational_read on public.fc3_movements;
create policy fc3_movements_chef_only
  on public.fc3_movements
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_purchases_chef_only on public.fc3_purchases;
drop policy if exists fc3_purchases_operational_read on public.fc3_purchases;
create policy fc3_purchases_chef_only
  on public.fc3_purchases
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_purchase_lines_chef_only on public.fc3_purchase_lines;
drop policy if exists fc3_purchase_lines_operational_read on public.fc3_purchase_lines;
create policy fc3_purchase_lines_chef_only
  on public.fc3_purchase_lines
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) = 'chef');

drop policy if exists fc3_receipt_lines_chef_only on public.fc3_receipt_lines;
drop policy if exists fc3_receipt_lines_operational_read on public.fc3_receipt_lines;
create policy fc3_receipt_lines_chef_only
  on public.fc3_receipt_lines
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) = 'chef');

-- Quantity-only stock balances.
-- Excluded: average_cost, inventory_value, last_cost.
create or replace view public.fc3_operational_balances as
select
  kitchen_id,
  item_id,
  on_hand,
  last_recalculated_at
from public.fc3_item_balances
where public.fc3_role(kitchen_id) in ('chef', 'cook');

-- Quantity-only movements.
-- Excluded: unit_cost, value.
create or replace view public.fc3_operational_movements as
select
  id,
  kitchen_id,
  item_id,
  operation_id,
  line_no,
  movement_type,
  movement_date,
  qty_base,
  conversion_factor,
  source_unit,
  reason,
  note,
  created_by,
  created_at,
  reverses_movement_id
from public.fc3_movements
where public.fc3_role(kitchen_id) in ('chef', 'cook');

-- Operational purchase headers.
-- Excluded: supplier_name, invoice_number, currency, exchange_rate.
create or replace view public.fc3_operational_purchases as
select
  id,
  kitchen_id,
  purchased_on,
  status,
  receipt_status,
  notes,
  created_by,
  created_at
from public.fc3_purchases
where public.fc3_role(kitchen_id) in ('chef', 'cook');

-- Quantity-only purchase lines.
-- Excluded: unit_price, discount, extra_cost, net_cost_base_currency.
create or replace view public.fc3_operational_purchase_lines as
select
  id,
  kitchen_id,
  purchase_id,
  item_id,
  purchase_qty,
  purchase_unit,
  conversion_factor,
  ordered_qty_base,
  created_at
from public.fc3_purchase_lines
where public.fc3_role(kitchen_id) in ('chef', 'cook');

-- Quantity-only receipt lines.
-- Excluded: unit_cost_base_currency.
create or replace view public.fc3_operational_receipt_lines as
select
  id,
  kitchen_id,
  receipt_id,
  purchase_line_id,
  received_qty_base,
  movement_id,
  created_at
from public.fc3_receipt_lines
where public.fc3_role(kitchen_id) in ('chef', 'cook');

-- These views intentionally run with owner rights so cook can read the
-- filtered quantity columns while the raw tables remain chef-only.
-- The fc3_role(kitchen_id) filter inside every view is the tenant and
-- role boundary; do not remove it.
alter view public.fc3_operational_balances set (security_invoker = false);
alter view public.fc3_operational_movements set (security_invoker = false);
alter view public.fc3_operational_purchases set (security_invoker = false);
alter view public.fc3_operational_purchase_lines set (security_invoker = false);
alter view public.fc3_operational_receipt_lines set (security_invoker = false);

revoke all on table
  public.fc3_operational_balances,
  public.fc3_operational_movements,
  public.fc3_operational_purchases,
  public.fc3_operational_purchase_lines,
  public.fc3_operational_receipt_lines
from public, anon;

grant select on table
  public.fc3_operational_balances,
  public.fc3_operational_movements,
  public.fc3_operational_purchases,
  public.fc3_operational_purchase_lines,
  public.fc3_operational_receipt_lines
to authenticated;

do $do$
begin
  if exists (select 1 from pg_catalog.pg_roles where rolname = 'service_role') then
    execute 'grant select on table '
      || 'public.fc3_operational_balances, '
      || 'public.fc3_operational_movements, '
      || 'public.fc3_operational_purchases, '
      || 'public.fc3_operational_purchase_lines, '
      || 'public.fc3_operational_receipt_lines '
      || 'to service_role';
  end if;

  -- PostgreSQL 17+ adds the MAINTAIN table privilege.
  if current_setting('server_version_num')::integer >= 170000 then
    execute 'revoke maintain on table '
      || 'public.fc3_recipes, '
      || 'public.fc3_recipe_lines, '
      || 'public.fc3_receipts, '
      || 'public.fc3_item_balances, '
      || 'public.fc3_movements, '
      || 'public.fc3_purchases, '
      || 'public.fc3_purchase_lines, '
      || 'public.fc3_receipt_lines '
      || 'from anon, authenticated';
  end if;
end $do$;

commit;
