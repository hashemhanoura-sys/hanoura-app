-- Hanoura Kitchen Pro - Food Cost V3
-- Patch 07: operational security fix
-- Version 4: purchasing role resolution fixed.
-- Safe to re-run. Run after patch-06.

begin;

-- 1) Opening balances contain cost and value: chef only.
alter table public.fc3_opening_balances enable row level security;

drop policy if exists fc3_opening_balances_tenant_read
  on public.fc3_opening_balances;
drop policy if exists fc3_opening_balances_chef_only
  on public.fc3_opening_balances;

create policy fc3_opening_balances_chef_only
  on public.fc3_opening_balances
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) = 'chef');

-- 2) Operations: chef and cook only.
alter table public.fc3_operations enable row level security;

drop policy if exists fc3_operations_tenant_read
  on public.fc3_operations;
drop policy if exists fc3_operations_operational_read
  on public.fc3_operations;

create policy fc3_operations_operational_read
  on public.fc3_operations
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) in ('chef', 'cook'));

-- 3) Items and units: purchasing may read them.
alter table public.fc3_items enable row level security;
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

-- 4) Stock counts: quantities only, chef and cook.
alter table public.fc3_stock_counts enable row level security;

drop policy if exists fc3_stock_counts_chef_only
  on public.fc3_stock_counts;
drop policy if exists fc3_stock_counts_operational_read
  on public.fc3_stock_counts;

create policy fc3_stock_counts_operational_read
  on public.fc3_stock_counts
  for select
  to authenticated
  using (public.fc3_role(kitchen_id) in ('chef', 'cook'));

-- 5) Operational balances: quantities only.
create or replace view public.fc3_operational_balances as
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

-- 6) Operational production runs: no cost and no details.
create or replace view public.fc3_operational_production_runs as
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

-- 7) Operational low-stock alerts: quantities only.
create or replace view public.fc3_operational_low_stock as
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

-- 8) Resolve purchasing role as well as chef and cook.
create or replace function public.fc3_role(p_kitchen_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $fc3_role$
  select m.role
  from public.members m
  join public.kitchens k
    on k.id = m.kitchen_id
  where m.user_id = auth.uid()
    and m.kitchen_id = p_kitchen_id
    and k.active is true
    and m.role in ('chef', 'cook', 'purchasing')
  limit 1
$fc3_role$;

revoke all on function public.fc3_role(uuid)
  from public, anon;
grant execute on function public.fc3_role(uuid)
  to authenticated;

commit;
