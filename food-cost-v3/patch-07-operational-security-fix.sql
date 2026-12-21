-- Hanoura Kitchen Pro - Food Cost V3
-- Patch 07: operational security fix
-- Closes opening-balance cost leak, limits operations visibility,
-- adds purchasing-safe item/unit/balance/low-stock access,
-- and adds cook-safe production and stock-count visibility.
-- Safe to re-run. Run after patch-06-cook-operational-read.sql.

begin;

-- [STRIPPED 71 bytes]1) Opening balances contain unit cost and value: chef only.
-- [STRIPPED 74 bytes] table public.fc3_opening_balances enable row level security;

drop policy if exists fc3_opening_balances_tenant_read
  on public.fc3_opening_balances;
drop policy if exists fc3_opening_balances_chef_only
  on public.fc3_opening_balances;

create policy fc3_opening_balances_chef_only
  on public.fc3_opening_balances
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) = 'chef');

-- [STRIPPED 71 bytes]2) Operations contain payload_hash only, no payload or costs.
--    Still limit visibility to chef and cook; purchasing does not need
--    the full kitchen operation log.
-- [STRIPPED 74 bytes] table public.fc3_operations enable row level security;

drop policy if exists fc3_operations_tenant_read
  on public.fc3_operations;
drop policy if exists fc3_operations_operational_read
  on public.fc3_operations;

create policy fc3_operations_operational_read
  on public.fc3_operations
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) in ('chef', 'cook'));

-- [STRIPPED 71 bytes]3) Items and units contain no prices or costs.
--    Purchasing needs them for daily orders.
-- [STRIPPED 74 bytes] table public.fc3_items enable row level security;
alter table public.fc3_item_units enable row level security;

drop policy if exists fc3_items_kitchen
  on public.fc3_items;
drop policy if exists fc3_items_operational_read
  on public.fc3_items;

create policy fc3_items_kitchen
  on public.fc3_items
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) in ('chef', 'cook', 'purchasing'));

drop policy if exists fc3_item_units_kitchen
  on public.fc3_item_units;
drop policy if exists fc3_item_units_operational_read
  on public.fc3_item_units;

create policy fc3_item_units_kitchen
  on public.fc3_item_units
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) in ('chef', 'cook', 'purchasing'));

-- [STRIPPED 71 bytes]4) Stock counts contain quantities only, no costs.
--    Chef and cook may read them; purchasing may not.
-- [STRIPPED 74 bytes] table public.fc3_stock_counts enable row level security;

drop policy if exists fc3_stock_counts_chef_only
  on public.fc3_stock_counts;
drop policy if exists fc3_stock_counts_operational_read
  on public.fc3_stock_counts;

create policy fc3_stock_counts_operational_read
  on public.fc3_stock_counts
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) in ('chef', 'cook'));

-- [STRIPPED 71 bytes]5) Operational balances: quantities only.
--    Purchasing needs on-hand quantities for daily orders.
-- [STRIPPED 75 bytes] or replace view public.fc3_operational_balances as
select
  kitchen_id,
  item_id,
  on_hand,
  last_recalculated_at
from public.fc3_item_balances
where public.fc3_role(kitchen_id) in ('chef', 'cook', 'purchasing');

alter view public.fc3_operational_balances
  set (security_invoker = false);

revoke all on table public.fc3_operational_balances
  from public, anon;
revoke insert, update, delete, truncate, references, trigger
  on table public.fc3_operational_balances
  from authenticated;
grant select on table public.fc3_operational_balances
  to authenticated, service_role;

-- [STRIPPED 71 bytes]6) Operational production runs: no consumed value, no output unit
--    cost, and no details JSON.
-- [STRIPPED 75 bytes] or replace view public.fc3_operational_production_runs as
select
  id,
  kitchen_id,
  operation_id,
  recipe_id,
  output_item_id,
  production_date,
  output_qty,
  note,
  created_by,
  created_at
from public.fc3_production_runs
where public.fc3_role(kitchen_id) in ('chef', 'cook');

alter view public.fc3_operational_production_runs
  set (security_invoker = false);

revoke all on table public.fc3_operational_production_runs
  from public, anon;
revoke insert, update, delete, truncate, references, trigger
  on table public.fc3_operational_production_runs
  from authenticated;
grant select on table public.fc3_operational_production_runs
  to authenticated, service_role;

-- [STRIPPED 71 bytes]7) Operational low-stock alerts: item identity, category, base unit,
--    minimum stock, and on-hand quantity only. No costs or prices.
-- [STRIPPED 75 bytes] or replace view public.fc3_operational_low_stock as
select
  i.kitchen_id,
  i.id as item_id,
  i.item_code,
  i.name,
  i.category,
  i.base_unit,
  i.minimum_stock,
  b.on_hand
from public.fc3_items i
join public.fc3_item_balances b
  on b.kitchen_id = i.kitchen_id
 and b.item_id = i.id
where i.is_active
  and i.minimum_stock > 0
  and b.on_hand < i.minimum_stock
  and public.fc3_role(i.kitchen_id) in ('chef', 'cook', 'purchasing');

alter view public.fc3_operational_low_stock
  set (security_invoker = false);

revoke all on table public.fc3_operational_low_stock
  from public, anon;
revoke insert, update, delete, truncate, references, trigger
  on table public.fc3_operational_low_stock
  from authenticated;
grant select on table public.fc3_operational_low_stock
  to authenticated, service_role;

commit;
