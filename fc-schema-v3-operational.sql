-- ============================================================
-- Hanoura Kitchen Pro - Food Cost V3
-- Consolidated staging schema (schema foundation)
-- Depends on existing public.kitchens, public.members and auth.uid()
--
-- IMPORTANT:
-- 1) Upload this file to the Feature/food-cost-v2 branch only.
-- 2) DO NOT execute it against production or the existing Supabase project.
-- 3) This file creates the V3 data model and integrity protections.
--    It is NOT yet the complete operational engine: posting RPCs,
--    chronological WAC replay, period closing, RLS policies and grants
--    must be implemented and tested in a separate reviewed phase.
-- ============================================================

begin;

-- ------------------------------------------------------------
-- 1. Tenant authorization helper
-- Only the currently approved V1 roles are accepted.
-- ------------------------------------------------------------

create or replace function public.fc3_role(p_kitchen_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select m.role
  from public.members m
  join public.kitchens k on k.id = m.kitchen_id
  where m.user_id = auth.uid()
    and m.kitchen_id = p_kitchen_id
    and k.active is true
    and m.role in ('chef','cook')
  limit 1
$$;

-- ------------------------------------------------------------
-- 2. Ingredient master data
-- ------------------------------------------------------------

create table public.fc3_items (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null references public.kitchens(id),
  item_code text not null,
  name text not null,
  category text,
  base_unit text not null check (base_unit in ('g','ml','pc')),
  density_g_per_ml numeric(18,8)
    check (density_g_per_ml is null or density_g_per_ml > 0),
  yield_pct numeric(7,4) not null default 100
    check (yield_pct > 0 and yield_pct <= 100),
  minimum_stock numeric(24,10) not null default 0
    check (minimum_stock >= 0),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (kitchen_id,item_code),
  unique (kitchen_id,name),
  unique (kitchen_id,id)
);

-- ------------------------------------------------------------
-- 3. Item-specific units
-- factor_to_base converts one unit into the item's base unit.
-- ------------------------------------------------------------

create table public.fc3_item_units (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null,
  item_id uuid not null,
  unit_code text not null,
  unit_name text not null,
  factor_to_base numeric(24,10) not null check (factor_to_base > 0),
  is_purchase_unit boolean not null default true,
  is_usage_unit boolean not null default true,
  is_default_purchase boolean not null default false,
  created_at timestamptz not null default now(),
  unique (kitchen_id,item_id,unit_code),
  foreign key (kitchen_id,item_id)
    references public.fc3_items(kitchen_id,id)
);

create unique index fc3_item_units_one_default_purchase
on public.fc3_item_units(kitchen_id,item_id)
where is_default_purchase;

-- ------------------------------------------------------------
-- 4. Idempotent operation registry
-- ------------------------------------------------------------

create table public.fc3_operations (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null references public.kitchens(id),
  request_id uuid not null,
  operation_type text not null check (operation_type in (
    'opening','purchase','production','waste',
    'stock_count','return','adjustment'
  )),
  operation_date date not null,
  status text not null default 'posted'
    check (status in ('posted','reversed')),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (kitchen_id,request_id),
  unique (kitchen_id,id)
);

-- ------------------------------------------------------------
-- 5. Immutable inventory movement ledger
-- Positive qty/value add inventory; negative qty/value consume it.
-- ------------------------------------------------------------

create table public.fc3_movements (
  id bigint generated always as identity primary key,
  kitchen_id uuid not null,
  item_id uuid not null,
  operation_id uuid not null,
  line_no integer not null check (line_no > 0),
  movement_type text not null check (movement_type in (
    'opening','purchase','production','waste',
    'stock_count','return','adjustment'
  )),
  movement_date date not null,
  qty_base numeric(24,10) not null check (qty_base <> 0),
  unit_cost numeric(24,10) not null check (unit_cost >= 0),
  value numeric(24,10) not null,
  conversion_factor numeric(24,10),
  source_unit text,
  reason text,
  note text,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (kitchen_id,operation_id,line_no),
  unique (kitchen_id,id),
  foreign key (kitchen_id,item_id)
    references public.fc3_items(kitchen_id,id),
  foreign key (kitchen_id,operation_id)
    references public.fc3_operations(kitchen_id,id),
  check (
    (qty_base > 0 and value >= 0)
    or (qty_base < 0 and value <= 0)
  )
);

create index fc3_movements_item_date_idx
on public.fc3_movements(kitchen_id,item_id,movement_date,id);

create index fc3_operations_date_idx
on public.fc3_operations(kitchen_id,operation_date);

-- ------------------------------------------------------------
-- 6. Current inventory balance cache
-- ------------------------------------------------------------

create table public.fc3_item_balances (
  kitchen_id uuid not null,
  item_id uuid not null,
  on_hand numeric(24,10) not null default 0 check (on_hand >= 0),
  average_cost numeric(24,10) not null default 0 check (average_cost >= 0),
  inventory_value numeric(24,10) not null default 0 check (inventory_value >= 0),
  last_cost numeric(24,10) not null default 0 check (last_cost >= 0),
  last_recalculated_at timestamptz not null default now(),
  primary key (kitchen_id,item_id),
  foreign key (kitchen_id,item_id)
    references public.fc3_items(kitchen_id,id)
);

-- ------------------------------------------------------------
-- 7. Historical movement valuations
-- ------------------------------------------------------------

create table public.fc3_movement_valuations (
  movement_id bigint primary key,
  kitchen_id uuid not null,
  item_id uuid not null,
  qty_after numeric(24,10) not null,
  average_cost_after numeric(24,10) not null check (average_cost_after >= 0),
  inventory_value_after numeric(24,10) not null check (inventory_value_after >= 0),
  applied_unit_cost numeric(24,10) not null check (applied_unit_cost >= 0),
  applied_value numeric(24,10) not null,
  recalculated_at timestamptz not null default now(),
  foreign key (movement_id) references public.fc3_movements(id),
  foreign key (kitchen_id,item_id)
    references public.fc3_items(kitchen_id,id)
);

create index fc3_valuations_item_idx
on public.fc3_movement_valuations(kitchen_id,item_id);

-- ------------------------------------------------------------
-- 8. Historical average-cost records
-- ------------------------------------------------------------

create table public.fc3_cost_history (
  id bigint generated always as identity primary key,
  kitchen_id uuid not null,
  item_id uuid not null,
  effective_on date not null,
  average_cost numeric(24,10) not null check (average_cost >= 0),
  inventory_qty numeric(24,10) not null,
  inventory_value numeric(24,10) not null,
  source_movement_id bigint,
  recorded_at timestamptz not null default now(),
  foreign key (kitchen_id,item_id)
    references public.fc3_items(kitchen_id,id),
  foreign key (source_movement_id)
    references public.fc3_movements(id)
);

create index fc3_cost_history_item_date_idx
on public.fc3_cost_history(kitchen_id,item_id,effective_on,id);

-- ------------------------------------------------------------
-- 9. Recipe master
-- ------------------------------------------------------------

create table public.fc3_recipes (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null references public.kitchens(id),
  recipe_code text not null,
  name text not null,
  category text,
  image_url text,
  portions numeric(18,6) not null default 1 check (portions > 0),
  batch_yield_qty numeric(24,10)
    check (batch_yield_qty is null or batch_yield_qty > 0),
  batch_yield_unit text,
  is_sub_recipe boolean not null default false,
  cooked_yield_pct numeric(7,4) not null default 100
    check (cooked_yield_pct > 0 and cooked_yield_pct <= 100),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (kitchen_id,recipe_code),
  unique (kitchen_id,name),
  unique (kitchen_id,id)
);

-- ------------------------------------------------------------
-- 10. Recipe ingredients
-- Exactly one of item_id or sub_recipe_id is required.
-- ------------------------------------------------------------

create table public.fc3_recipe_lines (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null,
  recipe_id uuid not null,
  item_id uuid,
  sub_recipe_id uuid,
  qty_base numeric(24,10) not null check (qty_base > 0),
  line_note text,
  created_at timestamptz not null default now(),
  check ((item_id is null) <> (sub_recipe_id is null)),
  foreign key (kitchen_id,recipe_id)
    references public.fc3_recipes(kitchen_id,id) on delete cascade,
  foreign key (kitchen_id,item_id)
    references public.fc3_items(kitchen_id,id),
  foreign key (kitchen_id,sub_recipe_id)
    references public.fc3_recipes(kitchen_id,id)
);

create index fc3_recipe_lines_recipe_idx
on public.fc3_recipe_lines(kitchen_id,recipe_id);
create index fc3_recipe_lines_item_idx
on public.fc3_recipe_lines(kitchen_id,item_id);
create index fc3_recipe_lines_sub_idx
on public.fc3_recipe_lines(kitchen_id,sub_recipe_id);

-- ------------------------------------------------------------
-- 11. Recipe selling price and target food cost
-- ------------------------------------------------------------

create table public.fc3_recipe_prices (
  kitchen_id uuid not null,
  recipe_id uuid not null,
  sell_price numeric(24,8) check (sell_price is null or sell_price > 0),
  target_food_cost_pct numeric(7,4) not null default 30
    check (target_food_cost_pct > 0 and target_food_cost_pct < 100),
  updated_at timestamptz not null default now(),
  updated_by uuid default auth.uid(),
  primary key (kitchen_id,recipe_id),
  foreign key (kitchen_id,recipe_id)
    references public.fc3_recipes(kitchen_id,id) on delete cascade
);

-- ------------------------------------------------------------
-- 12. Kitchen opening inventory
-- ------------------------------------------------------------

create table public.fc3_opening_balances (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null,
  item_id uuid not null,
  opening_date date not null,
  opening_qty_base numeric(24,10) not null check (opening_qty_base >= 0),
  opening_unit_cost numeric(24,10) not null check (opening_unit_cost >= 0),
  opening_value numeric(24,10)
    generated always as (opening_qty_base * opening_unit_cost) stored,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (kitchen_id,item_id),
  foreign key (kitchen_id,item_id)
    references public.fc3_items(kitchen_id,id)
);

-- ------------------------------------------------------------
-- 13. Purchase documents
-- ------------------------------------------------------------

create table public.fc3_purchases (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null references public.kitchens(id),
  supplier_name text,
  invoice_number text,
  purchased_on date not null,
  currency text not null default 'MYR',
  exchange_rate numeric(18,8) not null default 1 check (exchange_rate > 0),
  status text not null default 'draft'
    check (status in ('draft','posted','cancelled')),
  notes text,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (kitchen_id,id)
);

-- ------------------------------------------------------------
-- 14. Purchase lines
-- Ordered quantities are separate from received quantities.
-- Each partial receipt is recorded in fc3_receipt_lines.
-- net_cost_base_currency is the total net line cost converted
-- into the kitchen's base currency; receipt unit costs are
-- recorded separately from actual received quantities.
-- ------------------------------------------------------------

create table public.fc3_purchase_lines (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null,
  purchase_id uuid not null,
  item_id uuid not null,
  purchase_qty numeric(24,10) not null check (purchase_qty > 0),
  purchase_unit text not null,
  conversion_factor numeric(24,10) not null check (conversion_factor > 0),
  ordered_qty_base numeric(24,10)
    generated always as (purchase_qty * conversion_factor) stored,
  unit_price numeric(24,8) not null check (unit_price >= 0),
  discount numeric(24,8) not null default 0 check (discount >= 0),
  extra_cost numeric(24,8) not null default 0 check (extra_cost >= 0),
  net_cost_base_currency numeric(24,10) not null
    check (net_cost_base_currency >= 0),
  created_at timestamptz not null default now(),
  unique (kitchen_id,id),
  foreign key (kitchen_id,purchase_id)
    references public.fc3_purchases(kitchen_id,id),
  foreign key (kitchen_id,item_id)
    references public.fc3_items(kitchen_id,id)
);

create index fc3_purchase_lines_item_idx
on public.fc3_purchase_lines(kitchen_id,item_id);

-- ------------------------------------------------------------
-- 15. Partial receipts
-- A purchase line can be received through multiple receipts.
-- ------------------------------------------------------------

create table public.fc3_receipts (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null,
  purchase_id uuid not null,
  receipt_number text,
  received_on date not null,
  status text not null default 'draft'
    check (status in ('draft','posted','cancelled')),
  movement_operation_id uuid,
  notes text,
  created_by uuid default auth.uid(),
  approved_by uuid,
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  unique (kitchen_id,id),
  foreign key (kitchen_id,purchase_id)
    references public.fc3_purchases(kitchen_id,id),
  foreign key (kitchen_id,movement_operation_id)
    references public.fc3_operations(kitchen_id,id)
);

create index fc3_receipts_purchase_idx
on public.fc3_receipts(kitchen_id,purchase_id,received_on);

create table public.fc3_receipt_lines (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null,
  receipt_id uuid not null,
  purchase_line_id uuid not null,
  received_qty_base numeric(24,10) not null check (received_qty_base > 0),
  unit_cost_base_currency numeric(24,10) not null
    check (unit_cost_base_currency >= 0),
  movement_id bigint unique,
  created_at timestamptz not null default now(),
  foreign key (kitchen_id,receipt_id)
    references public.fc3_receipts(kitchen_id,id),
  foreign key (kitchen_id,purchase_line_id)
    references public.fc3_purchase_lines(kitchen_id,id),
  foreign key (kitchen_id,movement_id)
    references public.fc3_movements(kitchen_id,id)
);

create index fc3_receipt_lines_receipt_idx
on public.fc3_receipt_lines(kitchen_id,receipt_id);
create index fc3_receipt_lines_purchase_line_idx
on public.fc3_receipt_lines(kitchen_id,purchase_line_id);

-- ------------------------------------------------------------
-- 16. Receipt line validation
-- Draft quantities reserve ordered quantity too, preventing
-- multiple drafts from collectively exceeding the order.
-- Locks the purchase line to serialize concurrent receipt edits.
-- ------------------------------------------------------------

create or replace function public.fc3_validate_receipt_line()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_purchase_id uuid;
  v_ordered_qty numeric(24,10);
  v_received_qty numeric(24,10);
  v_receipt_status text;
  v_old_purchase_line_id uuid;
begin
  if tg_op = 'UPDATE' then
    if new.kitchen_id <> old.kitchen_id
       or new.receipt_id <> old.receipt_id
       or new.purchase_line_id <> old.purchase_line_id then
      raise exception 'Receipt line ownership fields cannot be changed';
    end if;
  end if;

  select r.purchase_id, r.status
    into v_purchase_id, v_receipt_status
  from public.fc3_receipts r
  where r.kitchen_id = new.kitchen_id
    and r.id = new.receipt_id
  for update;

  if not found then
    raise exception 'Receipt not found';
  end if;

  if v_receipt_status <> 'draft' then
    raise exception 'Receipt is not editable';
  end if;

  select pl.ordered_qty_base
    into v_ordered_qty
  from public.fc3_purchase_lines pl
  where pl.kitchen_id = new.kitchen_id
    and pl.id = new.purchase_line_id
    and pl.purchase_id = v_purchase_id
  for update;

  if not found then
    raise exception 'Purchase line does not belong to this receipt';
  end if;

  select coalesce(sum(rl.received_qty_base),0)
    into v_received_qty
  from public.fc3_receipt_lines rl
  join public.fc3_receipts r
    on r.kitchen_id = rl.kitchen_id
   and r.id = rl.receipt_id
  where rl.kitchen_id = new.kitchen_id
    and rl.purchase_line_id = new.purchase_line_id
    and r.status <> 'cancelled'
    and rl.id <> new.id;

  if v_received_qty + new.received_qty_base > v_ordered_qty then
    raise exception 'Received quantity exceeds ordered quantity';
  end if;

  return new;
end;
$$;

create trigger fc3_receipt_line_validate
before insert or update on public.fc3_receipt_lines
for each row execute function public.fc3_validate_receipt_line();

-- ------------------------------------------------------------
-- 17. Immutable posted receipts and receipt lines
-- Receipt status changes to posted must be performed only by
-- a future secured posting RPC after movements are created.
-- No client-controlled session variable is used as a bypass.
-- ------------------------------------------------------------

create or replace function public.fc3_protect_receipt()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_status text;
begin
  if tg_table_name = 'fc3_receipts' then
    if tg_op = 'DELETE' then
      if old.status <> 'draft' then
        raise exception 'Only draft receipts can be deleted';
      end if;
      return old;
    end if;

    if old.status = 'posted' then
      raise exception 'Posted receipts cannot be changed';
    end if;

    if new.kitchen_id <> old.kitchen_id
       or new.purchase_id <> old.purchase_id
       or new.id <> old.id then
      raise exception 'Receipt identity fields cannot be changed';
    end if;

    if old.status = 'draft' and new.status = 'posted' then
      raise exception 'Receipt posting RPC is not installed yet';
    end if;

    if old.status = 'cancelled' and new.status <> 'cancelled' then
      raise exception 'Cancelled receipts cannot be reopened';
    end if;

    return new;
  end if;

  if tg_op = 'DELETE' then
    select r.status into v_status
    from public.fc3_receipts r
    where r.kitchen_id = old.kitchen_id
      and r.id = old.receipt_id;

    if v_status <> 'draft' then
      raise exception 'Only draft receipt lines can be deleted';
    end if;
    return old;
  end if;

  raise exception 'Receipt lines are immutable after insertion; delete and recreate while draft';
end;
$$;

create trigger fc3_receipts_protect
before update or delete on public.fc3_receipts
for each row execute function public.fc3_protect_receipt();

create trigger fc3_receipt_lines_protect
before update or delete on public.fc3_receipt_lines
for each row execute function public.fc3_protect_receipt();

-- ------------------------------------------------------------
-- 18. Protect inventory movements and operations
-- Reversal is intentionally blocked until a secured reversal
-- RPC creates compensating ledger movements atomically.
-- ------------------------------------------------------------

create or replace function public.fc3_prevent_movement_change()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'Inventory movements are immutable';
end;
$$;

create trigger fc3_movements_no_update
before update on public.fc3_movements
for each row execute function public.fc3_prevent_movement_change();

create trigger fc3_movements_no_delete
before delete on public.fc3_movements
for each row execute function public.fc3_prevent_movement_change();

create or replace function public.fc3_protect_operations()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'Operations are immutable; use a secured reversal procedure';
end;
$$;

create trigger fc3_operations_protect_update
before update on public.fc3_operations
for each row execute function public.fc3_protect_operations();

create trigger fc3_operations_protect_delete
before delete on public.fc3_operations
for each row execute function public.fc3_protect_operations();

-- ------------------------------------------------------------
-- 19. Tenant read isolation and client privilege baseline
-- All direct client writes are denied. Future SECURITY DEFINER RPCs
-- will be the only approved write path after their own review/tests.
-- ------------------------------------------------------------

revoke all on table
  public.fc3_items,
  public.fc3_item_units,
  public.fc3_operations,
  public.fc3_movements,
  public.fc3_item_balances,
  public.fc3_movement_valuations,
  public.fc3_cost_history,
  public.fc3_recipes,
  public.fc3_recipe_lines,
  public.fc3_recipe_prices,
  public.fc3_opening_balances,
  public.fc3_purchases,
  public.fc3_purchase_lines,
  public.fc3_receipts,
  public.fc3_receipt_lines
from anon, authenticated;

grant select on table
  public.fc3_items,
  public.fc3_item_units,
  public.fc3_operations,
  public.fc3_movements,
  public.fc3_item_balances,
  public.fc3_movement_valuations,
  public.fc3_cost_history,
  public.fc3_recipes,
  public.fc3_recipe_lines,
  public.fc3_recipe_prices,
  public.fc3_opening_balances,
  public.fc3_purchases,
  public.fc3_purchase_lines,
  public.fc3_receipts,
  public.fc3_receipt_lines
to authenticated;

revoke all on function public.fc3_role(uuid) from public;
grant execute on function public.fc3_role(uuid) to authenticated;

alter table public.fc3_items enable row level security;
alter table public.fc3_item_units enable row level security;
alter table public.fc3_operations enable row level security;
alter table public.fc3_movements enable row level security;
alter table public.fc3_item_balances enable row level security;
alter table public.fc3_movement_valuations enable row level security;
alter table public.fc3_cost_history enable row level security;
alter table public.fc3_recipes enable row level security;
alter table public.fc3_recipe_lines enable row level security;
alter table public.fc3_recipe_prices enable row level security;
alter table public.fc3_opening_balances enable row level security;
alter table public.fc3_purchases enable row level security;
alter table public.fc3_purchase_lines enable row level security;
alter table public.fc3_receipts enable row level security;
alter table public.fc3_receipt_lines enable row level security;

create policy fc3_items_tenant_read on public.fc3_items
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_item_units_tenant_read on public.fc3_item_units
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_operations_tenant_read on public.fc3_operations
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_movements_tenant_read on public.fc3_movements
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_item_balances_tenant_read on public.fc3_item_balances
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_movement_valuations_tenant_read on public.fc3_movement_valuations
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_cost_history_tenant_read on public.fc3_cost_history
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_recipes_tenant_read on public.fc3_recipes
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_recipe_lines_tenant_read on public.fc3_recipe_lines
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_recipe_prices_tenant_read on public.fc3_recipe_prices
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_opening_balances_tenant_read on public.fc3_opening_balances
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_purchases_tenant_read on public.fc3_purchases
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_purchase_lines_tenant_read on public.fc3_purchase_lines
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_receipts_tenant_read on public.fc3_receipts
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_receipt_lines_tenant_read on public.fc3_receipt_lines
for select to authenticated using (public.fc3_role(kitchen_id) is not null);

-- ------------------------------------------------------------
-- END OF CURRENT STAGING FOUNDATION
-- This remains intentionally uncommitted and NOT executable yet.
-- Operational posting RPCs, chronological WAC replay, period close,
-- role-specific write authorization, and PostgreSQL tests are pending.
-- ------------------------------------------------------------


-- ============================================================
-- 20. V3 operational engine (secured RPC write path)
-- This section is intended for a fresh, isolated staging database.
-- ============================================================

-- A movement's identity order is the deterministic tie-breaker for
-- movements on the same effective date. Backdated entries replay all
-- later movements for that kitchen/item.

create or replace function public.fc3_assert_role(p_kitchen_id uuid, p_allowed text[] default array['chef','cook']::text[])
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare v_role text;
begin
  select public.fc3_role(p_kitchen_id) into v_role;
  if v_role is null or not (v_role = any(p_allowed)) then
    raise exception 'Not authorized for this kitchen';
  end if;
  return v_role;
end;
$$;

revoke all on function public.fc3_assert_role(uuid,text[]) from public, anon;
grant execute on function public.fc3_assert_role(uuid,text[]) to authenticated;

-- Rebuild one item's full WAC timeline atomically. Negative stock at any
-- point in chronological order aborts the calling transaction.
create or replace function public.fc3_replay_item(p_kitchen_id uuid, p_item_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  v_qty numeric(24,10) := 0;
  v_avg numeric(24,10) := 0;
  v_value numeric(24,10) := 0;
  v_applied_cost numeric(24,10);
  v_applied_value numeric(24,10);
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_kitchen_id::text || ':' || p_item_id::text, 0));
  if not exists (select 1 from public.fc3_items i where i.kitchen_id=p_kitchen_id and i.id=p_item_id) then
    raise exception 'Item not found';
  end if;

  delete from public.fc3_movement_valuations
   where kitchen_id=p_kitchen_id and item_id=p_item_id;
  delete from public.fc3_cost_history
   where kitchen_id=p_kitchen_id and item_id=p_item_id;

  for r in
    select m.* from public.fc3_movements m
     where m.kitchen_id=p_kitchen_id and m.item_id=p_item_id
     order by m.movement_date, m.id
  loop
    if r.qty_base > 0 then
      v_applied_cost := r.unit_cost;
      v_applied_value := round(r.qty_base * r.unit_cost, 10);
      if v_qty + r.qty_base > 0 then
        v_avg := round(((v_qty * v_avg) + v_applied_value) / (v_qty + r.qty_base), 10);
      end if;
      v_qty := v_qty + r.qty_base;
      v_value := round(v_qty * v_avg, 10);
    else
      if v_qty + r.qty_base < -0.0000000001 then
        raise exception 'Insufficient stock on % for item %; chronological balance would be %', r.movement_date, p_item_id, v_qty+r.qty_base;
      end if;
      v_applied_cost := v_avg;
      v_applied_value := round(r.qty_base * v_avg, 10);
      v_qty := greatest(0, v_qty + r.qty_base);
      if v_qty = 0 then v_avg := 0; v_value := 0;
      else v_value := round(v_qty * v_avg, 10); end if;
    end if;

    -- Keep the source ledger immutable. Recomputed WAC/value lives in
    -- fc3_movement_valuations; source movement inputs are never rewritten.

    insert into public.fc3_movement_valuations
      (movement_id,kitchen_id,item_id,qty_after,average_cost_after,inventory_value_after,applied_unit_cost,applied_value,recalculated_at)
    values (r.id,p_kitchen_id,p_item_id,v_qty,v_avg,v_value,v_applied_cost,v_applied_value,now());

    insert into public.fc3_cost_history
      (kitchen_id,item_id,effective_on,average_cost,inventory_qty,inventory_value,source_movement_id)
    values (p_kitchen_id,p_item_id,r.movement_date,v_avg,v_qty,v_value,r.id);
  end loop;

  insert into public.fc3_item_balances(kitchen_id,item_id,on_hand,average_cost,inventory_value,last_cost,last_recalculated_at)
  values (p_kitchen_id,p_item_id,v_qty,v_avg,v_value,coalesce((
    select m.unit_cost from public.fc3_movements m
     where m.kitchen_id=p_kitchen_id and m.item_id=p_item_id and m.qty_base>0
     order by m.movement_date desc,m.id desc limit 1
  ),0),now())
  on conflict (kitchen_id,item_id) do update set
    on_hand=excluded.on_hand, average_cost=excluded.average_cost,
    inventory_value=excluded.inventory_value,last_cost=excluded.last_cost,
    last_recalculated_at=now();
end;
$$;

revoke all on function public.fc3_replay_item(uuid,uuid) from public, anon, authenticated;

-- Internal operation creation. Request UUID makes retries idempotent.
create or replace function public.fc3_begin_operation(
  p_kitchen_id uuid, p_request_id uuid, p_type text, p_date date
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if p_request_id is null then raise exception 'request_id is required'; end if;
  insert into public.fc3_operations(kitchen_id,request_id,operation_type,operation_date,created_by)
  values(p_kitchen_id,p_request_id,p_type,p_date,auth.uid())
  on conflict (kitchen_id,request_id) do nothing;
  select id into v_id from public.fc3_operations where kitchen_id=p_kitchen_id and request_id=p_request_id;
  if not exists (select 1 from public.fc3_operations where id=v_id and operation_type=p_type and operation_date=p_date) then
    raise exception 'request_id was already used for a different operation';
  end if;
  return v_id;
end; $$;
revoke all on function public.fc3_begin_operation(uuid,uuid,text,date) from public,anon,authenticated;

-- Create an ingredient and its item-specific base unit in one transaction.
create or replace function public.fc3_create_item(
 p_kitchen_id uuid,p_code text,p_name text,p_base_unit text,p_category text default null,
 p_density numeric default null,p_minimum numeric default 0
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
 perform public.fc3_assert_role(p_kitchen_id,array['chef']::text[]);
 if p_base_unit not in ('g','ml','pc') then raise exception 'Base unit must be g, ml or pc'; end if;
 insert into public.fc3_items(kitchen_id,item_code,name,category,base_unit,density_g_per_ml,minimum_stock)
 values(p_kitchen_id,trim(p_code),trim(p_name),p_category,p_base_unit,p_density,p_minimum) returning id into v_id;
 insert into public.fc3_item_units(kitchen_id,item_id,unit_code,unit_name,factor_to_base,is_purchase_unit,is_usage_unit,is_default_purchase)
 values(p_kitchen_id,v_id,p_base_unit,p_base_unit,1,true,true,true);
 insert into public.fc3_item_balances(kitchen_id,item_id) values(p_kitchen_id,v_id);
 return v_id;
end; $$;

-- Add additional purchase/usage unit conversion for an existing item.
create or replace function public.fc3_add_item_unit(
 p_kitchen_id uuid,p_item_id uuid,p_unit_code text,p_unit_name text,p_factor numeric,
 p_purchase boolean default true,p_usage boolean default true,p_default_purchase boolean default false
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
 perform public.fc3_assert_role(p_kitchen_id,array['chef']::text[]);
 if p_factor <= 0 then raise exception 'Conversion factor must be positive'; end if;
 if p_default_purchase then
   update public.fc3_item_units set is_default_purchase=false where kitchen_id=p_kitchen_id and item_id=p_item_id;
 end if;
 insert into public.fc3_item_units(kitchen_id,item_id,unit_code,unit_name,factor_to_base,is_purchase_unit,is_usage_unit,is_default_purchase)
 values(p_kitchen_id,p_item_id,trim(p_unit_code),trim(p_unit_name),p_factor,p_purchase,p_usage,p_default_purchase)
 returning id into v_id;
 return v_id;
end; $$;

-- Opening stock is a dated positive movement. Each kitchen/item has one
-- opening balance; it can be set only once through this RPC.
create or replace function public.fc3_set_opening_balance(
 p_kitchen_id uuid,p_request_id uuid,p_item_id uuid,p_date date,p_qty numeric,p_unit_cost numeric
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_op uuid;
begin
 perform public.fc3_assert_role(p_kitchen_id,array['chef']::text[]);
 if p_qty < 0 or p_unit_cost < 0 then raise exception 'Opening quantity and cost cannot be negative'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_kitchen_id::text||':'||p_item_id::text,0));
 if exists(select 1 from public.fc3_movements where kitchen_id=p_kitchen_id and item_id=p_item_id and movement_date<p_date) then
   raise exception 'Opening balance date must be the earliest inventory date';
 end if;
 v_op := public.fc3_begin_operation(p_kitchen_id,p_request_id,'opening',p_date);
 if exists(select 1 from public.fc3_opening_balances where kitchen_id=p_kitchen_id and item_id=p_item_id) then return v_op; end if;
 if exists(select 1 from public.fc3_movements where kitchen_id=p_kitchen_id and operation_id=v_op) then return v_op; end if;
 insert into public.fc3_opening_balances(kitchen_id,item_id,opening_date,opening_qty_base,opening_unit_cost)
 values(p_kitchen_id,p_item_id,p_date,p_qty,p_unit_cost);
 if p_qty > 0 then
   insert into public.fc3_movements(kitchen_id,item_id,operation_id,line_no,movement_type,movement_date,qty_base,unit_cost,value,source_unit,created_by)
   values(p_kitchen_id,p_item_id,v_op,1,'opening',p_date,p_qty,p_unit_cost,round(p_qty*p_unit_cost,10),'base',auth.uid());
 end if;
 perform public.fc3_replay_item(p_kitchen_id,p_item_id);
 return v_op;
end; $$;

-- Record waste using current WAC; stock cannot go negative.
create or replace function public.fc3_post_waste(
 p_kitchen_id uuid,p_request_id uuid,p_item_id uuid,p_date date,p_qty_base numeric,p_reason text,p_note text default null
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_op uuid; v_bal public.fc3_item_balances%rowtype;
begin
 perform public.fc3_assert_role(p_kitchen_id,array['chef','cook']::text[]);
 if p_qty_base <= 0 then raise exception 'Waste quantity must be positive'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_kitchen_id::text||':'||p_item_id::text,0));
 v_op := public.fc3_begin_operation(p_kitchen_id,p_request_id,'waste',p_date);
 if exists(select 1 from public.fc3_movements where kitchen_id=p_kitchen_id and operation_id=v_op) then return v_op; end if;
 select * into v_bal from public.fc3_item_balances where kitchen_id=p_kitchen_id and item_id=p_item_id;
 if not found or v_bal.on_hand < p_qty_base then raise exception 'Insufficient current stock'; end if;
 insert into public.fc3_movements(kitchen_id,item_id,operation_id,line_no,movement_type,movement_date,qty_base,unit_cost,value,reason,note,created_by)
 values(p_kitchen_id,p_item_id,v_op,1,'waste',p_date,-p_qty_base,v_bal.average_cost,-round(p_qty_base*v_bal.average_cost,10),p_reason,p_note,auth.uid());
 perform public.fc3_replay_item(p_kitchen_id,p_item_id);
 return v_op;
end; $$;

-- Physical count: p_counted_qty is the actual quantity in base units.
-- The signed delta is posted at current WAC; increases use current WAC.
create or replace function public.fc3_post_stock_count(
 p_kitchen_id uuid,p_request_id uuid,p_item_id uuid,p_date date,p_counted_qty numeric,p_note text default null
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_op uuid; v_bal public.fc3_item_balances%rowtype; v_delta numeric(24,10);
begin
 perform public.fc3_assert_role(p_kitchen_id,array['chef']::text[]);
 if p_counted_qty < 0 then raise exception 'Counted quantity cannot be negative'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_kitchen_id::text||':'||p_item_id::text,0));
 v_op := public.fc3_begin_operation(p_kitchen_id,p_request_id,'stock_count',p_date);
 if exists(select 1 from public.fc3_movements where kitchen_id=p_kitchen_id and operation_id=v_op) then return v_op; end if;
 select * into v_bal from public.fc3_item_balances where kitchen_id=p_kitchen_id and item_id=p_item_id;
 if not found then raise exception 'Item balance not found'; end if;
 if exists(select 1 from public.fc3_movements where kitchen_id=p_kitchen_id and item_id=p_item_id and movement_date>p_date) then
   raise exception 'Stock counts must be dated on or after the latest movement for this item';
 end if;
 v_delta := round(p_counted_qty-v_bal.on_hand,10);
 if abs(v_delta) > 0.0000000001 then
   insert into public.fc3_movements(kitchen_id,item_id,operation_id,line_no,movement_type,movement_date,qty_base,unit_cost,value,note,created_by)
   values(p_kitchen_id,p_item_id,v_op,1,'stock_count',p_date,v_delta,v_bal.average_cost,round(v_delta*v_bal.average_cost,10),p_note,auth.uid());
 end if;
 perform public.fc3_replay_item(p_kitchen_id,p_item_id);
 return v_op;
end; $$;

-- Purchase document creation and line entry. Amounts are entered in the
-- kitchen base currency after any currency conversion by the client.
create or replace function public.fc3_create_purchase(
 p_kitchen_id uuid,p_supplier text,p_invoice text,p_date date,p_currency text,p_exchange_rate numeric,p_notes text default null
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
 perform public.fc3_assert_role(p_kitchen_id,array['chef']::text[]);
 if p_exchange_rate <= 0 then raise exception 'Exchange rate must be positive'; end if;
 insert into public.fc3_purchases(kitchen_id,supplier_name,invoice_number,purchased_on,currency,exchange_rate,notes,created_by)
 values(p_kitchen_id,p_supplier,p_invoice,p_date,coalesce(p_currency,'MYR'),p_exchange_rate,p_notes,auth.uid()) returning id into v_id;
 return v_id;
end; $$;

create or replace function public.fc3_add_purchase_line(
 p_kitchen_id uuid,p_purchase_id uuid,p_item_id uuid,p_qty numeric,p_unit text,p_factor numeric,
 p_unit_price numeric,p_discount numeric default 0,p_extra_cost numeric default 0,p_net_base numeric default null
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_net numeric(24,10);
begin
 perform public.fc3_assert_role(p_kitchen_id,array['chef']::text[]);
 if p_qty<=0 or p_factor<=0 or p_unit_price<0 or p_discount<0 or p_extra_cost<0 then raise exception 'Invalid purchase line values'; end if;
 v_net := coalesce(p_net_base,round((p_qty*p_unit_price-p_discount+p_extra_cost),10));
 if v_net<0 then raise exception 'Net cost cannot be negative'; end if;
 insert into public.fc3_purchase_lines(kitchen_id,purchase_id,item_id,purchase_qty,purchase_unit,conversion_factor,unit_price,discount,extra_cost,net_cost_base_currency)
 select p_kitchen_id,p_purchase_id,p_item_id,p_qty,p_unit,p_factor,p_unit_price,p_discount,p_extra_cost,v_net
 where exists(select 1 from public.fc3_purchases p where p.kitchen_id=p_kitchen_id and p.id=p_purchase_id and p.status='draft')
 returning id into v_id;
 if v_id is null then raise exception 'Draft purchase not found'; end if;
 return v_id;
end; $$;

create or replace function public.fc3_create_receipt(
 p_kitchen_id uuid,p_purchase_id uuid,p_receipt_number text,p_received_on date,p_notes text default null
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
 perform public.fc3_assert_role(p_kitchen_id,array['chef']::text[]);
 insert into public.fc3_receipts(kitchen_id,purchase_id,receipt_number,received_on,notes,created_by)
 select p_kitchen_id,p_purchase_id,p_receipt_number,p_received_on,p_notes,auth.uid()
 where exists(select 1 from public.fc3_purchases p where p.kitchen_id=p_kitchen_id and p.id=p_purchase_id and p.status='draft')
 returning id into v_id;
 if v_id is null then raise exception 'Draft purchase not found'; end if;
 return v_id;
end; $$;

create or replace function public.fc3_add_receipt_line(
 p_kitchen_id uuid,p_receipt_id uuid,p_purchase_line_id uuid,p_received_qty_base numeric,p_unit_cost_base numeric
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
 perform public.fc3_assert_role(p_kitchen_id,array['chef']::text[]);
 if p_received_qty_base<=0 or p_unit_cost_base<0 then raise exception 'Invalid receipt quantity or unit cost'; end if;
 insert into public.fc3_receipt_lines(kitchen_id,receipt_id,purchase_line_id,received_qty_base,unit_cost_base_currency)
 values(p_kitchen_id,p_receipt_id,p_purchase_line_id,p_received_qty_base,p_unit_cost_base) returning id into v_id;
 return v_id;
end; $$;

-- Receipt posting creates immutable purchase movements and replays WAC.
create or replace function public.fc3_post_receipt(
 p_kitchen_id uuid,p_request_id uuid,p_receipt_id uuid
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
 v_receipt public.fc3_receipts%rowtype; v_op uuid; r record; v_line_no integer:=0;
begin
 perform public.fc3_assert_role(p_kitchen_id,array['chef']::text[]);
 select * into v_receipt from public.fc3_receipts where kitchen_id=p_kitchen_id and id=p_receipt_id for update;
 if not found then raise exception 'Receipt not found'; end if;
 if v_receipt.status='posted' then return v_receipt.movement_operation_id; end if;
 if v_receipt.status<>'draft' then raise exception 'Receipt is not draft'; end if;
 v_op := public.fc3_begin_operation(p_kitchen_id,p_request_id,'purchase',v_receipt.received_on);
 if exists(select 1 from public.fc3_movements where kitchen_id=p_kitchen_id and operation_id=v_op) then
   raise exception 'Request already has movements; inspect operation before retry';
 end if;
 for r in
   select rl.*,pl.item_id,pl.ordered_qty_base,pl.net_cost_base_currency,pl.purchase_id
   from public.fc3_receipt_lines rl
   join public.fc3_purchase_lines pl on pl.kitchen_id=rl.kitchen_id and pl.id=rl.purchase_line_id
   where rl.kitchen_id=p_kitchen_id and rl.receipt_id=p_receipt_id
   order by rl.id
   for update of rl
 loop
   if r.purchase_id<>v_receipt.purchase_id then raise exception 'Receipt line purchase mismatch'; end if;
   v_line_no:=v_line_no+1;
   insert into public.fc3_movements(kitchen_id,item_id,operation_id,line_no,movement_type,movement_date,qty_base,unit_cost,value,source_unit,created_by)
   values(p_kitchen_id,r.item_id,v_op,v_line_no,'purchase',v_receipt.received_on,r.received_qty_base,r.unit_cost_base_currency,round(r.received_qty_base*r.unit_cost_base_currency,10),'base',auth.uid())
   returning id into r.movement_id;
   update public.fc3_receipt_lines set movement_id=r.movement_id where id=r.id;
 end loop;
 if v_line_no=0 then raise exception 'Receipt has no lines'; end if;
 -- The protected receipt trigger is replaced below to permit this exact
 -- draft->posted transition only when its operation and movement links exist.
 update public.fc3_receipts set status='posted',movement_operation_id=v_op,approved_by=auth.uid(),approved_at=now()
 where kitchen_id=p_kitchen_id and id=p_receipt_id;
 for r in select distinct pl.item_id from public.fc3_receipt_lines rl join public.fc3_purchase_lines pl on pl.kitchen_id=rl.kitchen_id and pl.id=rl.purchase_line_id where rl.kitchen_id=p_kitchen_id and rl.receipt_id=p_receipt_id loop
   perform public.fc3_replay_item(p_kitchen_id,r.item_id);
 end loop;
 return v_op;
end; $$;

-- Replace the initial guard with a narrow, verifiable posting transition.
create or replace function public.fc3_protect_receipt()
returns trigger language plpgsql set search_path = '' as $$
declare v_status text;
begin
 if tg_table_name='fc3_receipts' then
   if tg_op='DELETE' then
     if old.status<>'draft' then raise exception 'Only draft receipts can be deleted'; end if;
     return old;
   end if;
   if old.status='posted' then raise exception 'Posted receipts cannot be changed'; end if;
   if new.kitchen_id<>old.kitchen_id or new.purchase_id<>old.purchase_id or new.id<>old.id then raise exception 'Receipt identity fields cannot be changed'; end if;
   if old.status='draft' and new.status='posted' then
     if new.movement_operation_id is null or not exists(select 1 from public.fc3_operations o where o.kitchen_id=old.kitchen_id and o.id=new.movement_operation_id and o.operation_type='purchase')
       or exists(select 1 from public.fc3_receipt_lines rl where rl.kitchen_id=old.kitchen_id and rl.receipt_id=old.id and rl.movement_id is null)
       or not exists(select 1 from public.fc3_receipt_lines rl where rl.kitchen_id=old.kitchen_id and rl.receipt_id=old.id) then
       raise exception 'Receipt cannot be posted without its purchase movements';
     end if;
   end if;
   if old.status='cancelled' and new.status<>'cancelled' then raise exception 'Cancelled receipts cannot be reopened'; end if;
   return new;
 end if;
 if tg_op='DELETE' then
   select r.status into v_status from public.fc3_receipts r where r.kitchen_id=old.kitchen_id and r.id=old.receipt_id;
   if v_status<>'draft' then raise exception 'Only draft receipt lines can be deleted'; end if;
   return old;
 end if;
 -- Permit only assigning a movement link during receipt posting.
 if old.movement_id is null and new.movement_id is not null
    and old.kitchen_id=new.kitchen_id and old.receipt_id=new.receipt_id
    and old.purchase_line_id=new.purchase_line_id
    and old.received_qty_base=new.received_qty_base
    and old.unit_cost_base_currency=new.unit_cost_base_currency then
   select r.status into v_status from public.fc3_receipts r where r.kitchen_id=old.kitchen_id and r.id=old.receipt_id;
   if v_status='draft' and exists(select 1 from public.fc3_movements m where m.kitchen_id=new.kitchen_id and m.id=new.movement_id and m.movement_type='purchase') then return new; end if;
 end if;
 raise exception 'Receipt lines are immutable except for posting movement link';
end; $$;

-- Function access is the only approved client write route.
revoke all on function public.fc3_create_item(uuid,text,text,text,text,numeric,numeric) from public,anon;
revoke all on function public.fc3_add_item_unit(uuid,uuid,text,text,numeric,boolean,boolean,boolean) from public,anon;
revoke all on function public.fc3_set_opening_balance(uuid,uuid,uuid,date,numeric,numeric) from public,anon;
revoke all on function public.fc3_post_waste(uuid,uuid,uuid,date,numeric,text,text) from public,anon;
revoke all on function public.fc3_post_stock_count(uuid,uuid,uuid,date,numeric,text) from public,anon;
revoke all on function public.fc3_create_purchase(uuid,text,text,date,text,numeric,text) from public,anon;
revoke all on function public.fc3_add_purchase_line(uuid,uuid,uuid,numeric,text,numeric,numeric,numeric,numeric,numeric) from public,anon;
revoke all on function public.fc3_create_receipt(uuid,uuid,text,date,text) from public,anon;
revoke all on function public.fc3_add_receipt_line(uuid,uuid,uuid,numeric,numeric) from public,anon;
revoke all on function public.fc3_post_receipt(uuid,uuid,uuid) from public,anon;

grant execute on function public.fc3_create_item(uuid,text,text,text,text,numeric,numeric) to authenticated;
grant execute on function public.fc3_add_item_unit(uuid,uuid,text,text,numeric,boolean,boolean,boolean) to authenticated;
grant execute on function public.fc3_set_opening_balance(uuid,uuid,uuid,date,numeric,numeric) to authenticated;
grant execute on function public.fc3_post_waste(uuid,uuid,uuid,date,numeric,text,text) to authenticated;
grant execute on function public.fc3_post_stock_count(uuid,uuid,uuid,date,numeric,text) to authenticated;
grant execute on function public.fc3_create_purchase(uuid,text,text,date,text,numeric,text) to authenticated;
grant execute on function public.fc3_add_purchase_line(uuid,uuid,uuid,numeric,text,numeric,numeric,numeric,numeric,numeric) to authenticated;
grant execute on function public.fc3_create_receipt(uuid,uuid,text,date,text) to authenticated;
grant execute on function public.fc3_add_receipt_line(uuid,uuid,uuid,numeric,numeric) to authenticated;
grant execute on function public.fc3_post_receipt(uuid,uuid,uuid) to authenticated;

-- Protect helper functions from direct client invocation.
revoke all on function public.fc3_replay_item(uuid,uuid) from public,anon,authenticated;
revoke all on function public.fc3_begin_operation(uuid,uuid,text,date) from public,anon,authenticated;

-- The foundation's RLS policies remain read-only. All data changes above
-- pass through SECURITY DEFINER RPCs with explicit kitchen-role checks.

-- ============================================================
-- END V3 OPERATIONAL STAGING SCRIPT
-- IMPORTANT: review and test on a brand-new isolated PostgreSQL/Supabase
-- staging project before any production deployment. Not tested here.
-- ============================================================
