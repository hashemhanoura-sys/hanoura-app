-- ============================================================
-- Hanoura Kitchen Pro - Food Cost V3 - FINAL consolidated schema
-- Part A: data model, integrity guards, read-only RLS (from the reviewed draft)
-- Part B: versioned WAC replay, secured RPCs, workflows, period close
--
-- STATUS: written and statically reviewed; NOT YET EXECUTED on PostgreSQL.
-- Run only on a brand-new isolated staging database (see docs/RUNBOOK.md).
-- NEVER run on the production / existing Supabase project.
-- Assumes existing public.kitchens(id, active), public.members(kitchen_id,
-- user_id, role) and auth.uid(); verify these against the real schema first.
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


-- ============================================================
-- PART B - V3 hardening, workflows and secured RPCs
-- ============================================================
-- Rules implemented here (policy decisions, see docs/RUNBOOK.md):
--  * Deterministic replay order per item:
--      movement_date, then rank (opening 0, inflow 1, outflow 2,
--      stock_count 3), then movement id.
--  * Negative stock is never allowed (replay aborts the transaction).
--  * Inflows are valued at their own recorded value; outflows at the
--    running weighted average. Inventory value is carried exactly (10
--    decimals); the last outflow of a zero balance absorbs rounding.
--  * Cost history and valuations are versioned, never deleted.
--  * Closed periods reject any movement dated inside them.
--  * Lock order: kitchen period lock (shared) -> item locks sorted by id.

-- ------------------------------------------------------------
-- B1. Schema evolution of foundation tables
-- ------------------------------------------------------------

alter table public.fc3_operations drop constraint if exists fc3_operations_operation_type_check;
alter table public.fc3_operations add constraint fc3_operations_operation_type_check
  check (operation_type in ('opening','purchase','production','waste',
                            'stock_count','return','adjustment','reversal'));
alter table public.fc3_operations add column payload_hash text not null default '';
alter table public.fc3_operations add column reversal_of_operation_id uuid;
alter table public.fc3_operations add foreign key (kitchen_id,reversal_of_operation_id)
  references public.fc3_operations(kitchen_id,id);

alter table public.fc3_movements drop constraint if exists fc3_movements_movement_type_check;
alter table public.fc3_movements add constraint fc3_movements_movement_type_check
  check (movement_type in ('opening','purchase','production','waste',
                           'stock_count','return','adjustment','reversal'));
alter table public.fc3_movements add column reverses_movement_id bigint
  references public.fc3_movements(id);
create unique index fc3_movements_one_reversal
  on public.fc3_movements(reverses_movement_id) where reverses_movement_id is not null;

alter table public.fc3_movement_valuations add column seq integer not null default 0;

alter table public.fc3_cost_history add column superseded_at timestamptz;
create unique index fc3_cost_history_one_current
  on public.fc3_cost_history(source_movement_id) where superseded_at is null;

alter table public.fc3_purchases add column receipt_status text not null default 'none'
  check (receipt_status in ('none','partial','complete'));

alter table public.fc3_receipts drop constraint if exists fc3_receipts_status_check;
alter table public.fc3_receipts add constraint fc3_receipts_status_check
  check (status in ('draft','posted','cancelled','reversed'));
create unique index fc3_receipt_lines_one_per_purchase_line
  on public.fc3_receipt_lines(kitchen_id,receipt_id,purchase_line_id);

alter table public.fc3_recipes add column output_item_id uuid;
alter table public.fc3_recipes add foreign key (kitchen_id,output_item_id)
  references public.fc3_items(kitchen_id,id);
alter table public.fc3_recipes add check
  (batch_yield_unit is null or batch_yield_unit in ('g','ml','pc'));
alter table public.fc3_recipes add check
  (is_sub_recipe is false or (batch_yield_qty is not null and batch_yield_unit is not null));

-- ------------------------------------------------------------
-- B2. New tables
-- ------------------------------------------------------------

create table public.fc3_code_counters (
  kitchen_id uuid not null references public.kitchens(id),
  kind text not null check (kind in ('item','recipe')),
  last_value bigint not null default 0,
  primary key (kitchen_id,kind)
);

create table public.fc3_valuation_history (
  id bigint generated always as identity primary key,
  run_id uuid not null,
  movement_id bigint not null references public.fc3_movements(id),
  kitchen_id uuid not null,
  item_id uuid not null,
  seq integer not null,
  qty_after numeric(24,10) not null,
  average_cost_after numeric(24,10) not null,
  inventory_value_after numeric(24,10) not null,
  applied_unit_cost numeric(24,10) not null,
  applied_value numeric(24,10) not null,
  valid_from timestamptz not null,
  superseded_at timestamptz not null default now()
);
create index fc3_valuation_history_idx
  on public.fc3_valuation_history(kitchen_id,item_id,movement_id);

create table public.fc3_periods (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null references public.kitchens(id),
  request_id uuid not null,
  period_start date not null,
  period_end date not null,
  note text,
  closed_by uuid default auth.uid(),
  closed_at timestamptz not null default now(),
  check (period_start <= period_end),
  unique (kitchen_id,request_id),
  unique (kitchen_id,id)
);
create index fc3_periods_range_idx on public.fc3_periods(kitchen_id,period_start,period_end);

create table public.fc3_period_balances (
  period_id uuid not null,
  kitchen_id uuid not null,
  item_id uuid not null,
  closing_qty numeric(24,10) not null,
  closing_average_cost numeric(24,10) not null,
  closing_value numeric(24,10) not null,
  primary key (period_id,item_id),
  foreign key (kitchen_id,period_id) references public.fc3_periods(kitchen_id,id),
  foreign key (kitchen_id,item_id) references public.fc3_items(kitchen_id,id)
);

create table public.fc3_stock_counts (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null,
  item_id uuid not null,
  operation_id uuid not null,
  count_date date not null,
  counted_qty numeric(24,10) not null check (counted_qty >= 0),
  book_qty numeric(24,10) not null,
  delta_qty numeric(24,10) not null,
  reason_code text check (reason_code is null or reason_code in
    ('loss','theft','measurement','spoilage','data_entry','other')),
  note text,
  counted_by uuid not null,
  counted_at timestamptz not null default now(),
  check (delta_qty = 0 or reason_code is not null),
  unique (kitchen_id,operation_id),
  foreign key (kitchen_id,item_id) references public.fc3_items(kitchen_id,id),
  foreign key (kitchen_id,operation_id) references public.fc3_operations(kitchen_id,id)
);
create index fc3_stock_counts_item_idx on public.fc3_stock_counts(kitchen_id,item_id,count_date);

create table public.fc3_waste_requests (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null references public.kitchens(id),
  request_id uuid not null,
  payload_hash text not null,
  item_id uuid not null,
  waste_date date not null,
  qty_base numeric(24,10) not null check (qty_base > 0),
  reason_code text not null check (reason_code in
    ('spoilage','expired','prep_error','damaged','spill','other')),
  note text,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  requested_by uuid not null,
  requested_at timestamptz not null default now(),
  decided_by uuid,
  decided_at timestamptz,
  decision_note text,
  decision_request_id uuid,
  operation_id uuid,
  check ((status = 'pending') = (decided_by is null)),
  check ((status = 'approved') = (operation_id is not null)),
  unique (kitchen_id,request_id),
  unique (kitchen_id,id),
  foreign key (kitchen_id,item_id) references public.fc3_items(kitchen_id,id),
  foreign key (kitchen_id,operation_id) references public.fc3_operations(kitchen_id,id)
);
create unique index fc3_waste_decision_request_idx
  on public.fc3_waste_requests(kitchen_id,decision_request_id) where decision_request_id is not null;
create index fc3_waste_status_idx on public.fc3_waste_requests(kitchen_id,status,waste_date);

create table public.fc3_production_runs (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null,
  operation_id uuid not null,
  recipe_id uuid not null,
  output_item_id uuid not null,
  production_date date not null,
  output_qty numeric(24,10) not null check (output_qty > 0),
  consumed_value numeric(24,10) not null check (consumed_value >= 0),
  output_unit_cost numeric(24,10) not null check (output_unit_cost >= 0),
  details jsonb not null,
  note text,
  created_by uuid not null,
  created_at timestamptz not null default now(),
  unique (kitchen_id,operation_id),
  foreign key (kitchen_id,operation_id) references public.fc3_operations(kitchen_id,id),
  foreign key (kitchen_id,recipe_id) references public.fc3_recipes(kitchen_id,id),
  foreign key (kitchen_id,output_item_id) references public.fc3_items(kitchen_id,id)
);

create table public.fc3_recipe_cost_snapshots (
  id bigint generated always as identity primary key,
  kitchen_id uuid not null,
  recipe_id uuid not null,
  computed_at timestamptz not null default now(),
  reason text not null check (reason in ('recipe_edit','ingredient_cost_change','manual')),
  cost_total numeric(24,10) not null check (cost_total >= 0),
  cost_per_portion numeric(24,10) not null,
  cost_per_yield_unit numeric(24,10),
  has_missing_cost boolean not null,
  missing_items jsonb not null default '[]'::jsonb,
  previous_snapshot_id bigint references public.fc3_recipe_cost_snapshots(id),
  change_pct numeric(12,4),
  alert boolean not null default false,
  computed_by uuid default auth.uid(),
  foreign key (kitchen_id,recipe_id) references public.fc3_recipes(kitchen_id,id)
);
create index fc3_recipe_snapshots_idx
  on public.fc3_recipe_cost_snapshots(kitchen_id,recipe_id,id desc);

-- ------------------------------------------------------------
-- B3. Immutability / append-only guards
-- ------------------------------------------------------------

create or replace function public.fc3_block_change()
returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception 'Record in % is immutable', tg_table_name;
end; $$;

create trigger fc3_periods_immutable before update or delete on public.fc3_periods
  for each row execute function public.fc3_block_change();
create trigger fc3_period_balances_immutable before update or delete on public.fc3_period_balances
  for each row execute function public.fc3_block_change();
create trigger fc3_stock_counts_immutable before update or delete on public.fc3_stock_counts
  for each row execute function public.fc3_block_change();
create trigger fc3_production_runs_immutable before update or delete on public.fc3_production_runs
  for each row execute function public.fc3_block_change();
create trigger fc3_recipe_snapshots_immutable before update or delete on public.fc3_recipe_cost_snapshots
  for each row execute function public.fc3_block_change();
create trigger fc3_valuation_history_immutable before update or delete on public.fc3_valuation_history
  for each row execute function public.fc3_block_change();

create or replace function public.fc3_protect_waste_request()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then raise exception 'Waste requests cannot be deleted'; end if;
  if old.status <> 'pending' then raise exception 'Decided waste requests are immutable'; end if;
  if (new.id,new.kitchen_id,new.request_id,new.payload_hash,new.item_id,new.waste_date,
      new.qty_base,new.reason_code,new.note,new.requested_by,new.requested_at)
     is distinct from
     (old.id,old.kitchen_id,old.request_id,old.payload_hash,old.item_id,old.waste_date,
      old.qty_base,old.reason_code,old.note,old.requested_by,old.requested_at) then
    raise exception 'Waste request content cannot be changed';
  end if;
  return new;
end; $$;
create trigger fc3_waste_requests_protect before update or delete on public.fc3_waste_requests
  for each row execute function public.fc3_protect_waste_request();

create or replace function public.fc3_protect_cost_history()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then raise exception 'Cost history cannot be deleted'; end if;
  if old.superseded_at is null and new.superseded_at is not null
     and (new.id,new.kitchen_id,new.item_id,new.effective_on,new.average_cost,
          new.inventory_qty,new.inventory_value,new.source_movement_id,new.recorded_at)
         is not distinct from
         (old.id,old.kitchen_id,old.item_id,old.effective_on,old.average_cost,
          old.inventory_qty,old.inventory_value,old.source_movement_id,old.recorded_at) then
    return new;
  end if;
  raise exception 'Cost history is append-only; rows may only be marked superseded';
end; $$;
create trigger fc3_cost_history_protect before update or delete on public.fc3_cost_history
  for each row execute function public.fc3_protect_cost_history();

create or replace function public.fc3_protect_valuations()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then raise exception 'Valuations cannot be deleted'; end if;
  if (new.movement_id,new.kitchen_id,new.item_id) is distinct from
     (old.movement_id,old.kitchen_id,old.item_id) then
    raise exception 'Valuation identity cannot be changed';
  end if;
  return new;
end; $$;
create trigger fc3_valuations_protect before update or delete on public.fc3_movement_valuations
  for each row execute function public.fc3_protect_valuations();

create or replace function public.fc3_protect_code()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_table_name = 'fc3_items' and new.item_code is distinct from old.item_code then
    raise exception 'Item code is permanent';
  end if;
  if tg_table_name = 'fc3_recipes' and new.recipe_code is distinct from old.recipe_code then
    raise exception 'Recipe code is permanent';
  end if;
  if new.kitchen_id is distinct from old.kitchen_id then
    raise exception 'kitchen_id cannot be changed';
  end if;
  return new;
end; $$;
create trigger fc3_items_code_guard before update on public.fc3_items
  for each row execute function public.fc3_protect_code();
create trigger fc3_recipes_code_guard before update on public.fc3_recipes
  for each row execute function public.fc3_protect_code();

-- Operations: only posted -> reversed is allowed; nothing else, never deleted.
create or replace function public.fc3_protect_operations()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then raise exception 'Operations are immutable'; end if;
  if old.status = 'posted' and new.status = 'reversed'
     and (new.id,new.kitchen_id,new.request_id,new.operation_type,new.operation_date,
          new.payload_hash,new.created_by,new.created_at,new.reversal_of_operation_id)
         is not distinct from
         (old.id,old.kitchen_id,old.request_id,old.operation_type,old.operation_date,
          old.payload_hash,old.created_by,old.created_at,old.reversal_of_operation_id) then
    return new;
  end if;
  raise exception 'Operations are immutable; use fc3_reverse_operation';
end; $$;

-- Receipt lines: validation with reversal-aware quantity accounting.
create or replace function public.fc3_validate_receipt_line()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_purchase_id uuid; v_ordered numeric(24,10); v_received numeric(24,10);
  v_receipt_status text; v_purchase_status text;
begin
  if tg_op = 'UPDATE' and (new.kitchen_id <> old.kitchen_id
     or new.receipt_id <> old.receipt_id or new.purchase_line_id <> old.purchase_line_id) then
    raise exception 'Receipt line ownership fields cannot be changed';
  end if;

  select r.purchase_id, r.status into v_purchase_id, v_receipt_status
  from public.fc3_receipts r
  where r.kitchen_id = new.kitchen_id and r.id = new.receipt_id for update;
  if not found then raise exception 'Receipt not found'; end if;
  if v_receipt_status <> 'draft' then raise exception 'Receipt is not editable'; end if;

  select p.status into v_purchase_status from public.fc3_purchases p
  where p.kitchen_id = new.kitchen_id and p.id = v_purchase_id;
  if v_purchase_status <> 'posted' then raise exception 'Purchase is not confirmed'; end if;

  -- Serialises concurrent receipt edits on the same purchase line.
  select pl.ordered_qty_base into v_ordered from public.fc3_purchase_lines pl
  where pl.kitchen_id = new.kitchen_id and pl.id = new.purchase_line_id
    and pl.purchase_id = v_purchase_id for update;
  if not found then raise exception 'Purchase line does not belong to this receipt'; end if;

  select coalesce(sum(rl.received_qty_base),0) into v_received
  from public.fc3_receipt_lines rl
  join public.fc3_receipts r on r.kitchen_id = rl.kitchen_id and r.id = rl.receipt_id
  where rl.kitchen_id = new.kitchen_id and rl.purchase_line_id = new.purchase_line_id
    and r.status not in ('cancelled','reversed') and rl.id <> new.id;

  if v_received + new.received_qty_base > v_ordered then
    raise exception 'Received quantity exceeds ordered quantity';
  end if;
  return new;
end; $$;

-- Receipts / receipt lines protection (posting and reversal transitions).
create or replace function public.fc3_protect_receipt()
returns trigger language plpgsql set search_path = '' as $$
declare v_status text;
begin
  if tg_table_name = 'fc3_receipts' then
    if tg_op = 'DELETE' then
      if old.status <> 'draft' then raise exception 'Only draft receipts can be deleted'; end if;
      return old;
    end if;
    if new.kitchen_id <> old.kitchen_id or new.purchase_id <> old.purchase_id or new.id <> old.id then
      raise exception 'Receipt identity fields cannot be changed';
    end if;
    if old.status = 'posted' then
      if new.status = 'reversed'
         and (new.receipt_number,new.received_on,new.movement_operation_id,new.created_by,
              new.approved_by,new.approved_at)
             is not distinct from
             (old.receipt_number,old.received_on,old.movement_operation_id,old.created_by,
              old.approved_by,old.approved_at) then
        return new;
      end if;
      raise exception 'Posted receipts cannot be changed';
    end if;
    if old.status in ('cancelled','reversed') then
      raise exception 'Closed receipts cannot be changed';
    end if;
    if new.status = 'posted' then
      if new.movement_operation_id is null
         or not exists(select 1 from public.fc3_operations o
                       where o.kitchen_id = old.kitchen_id and o.id = new.movement_operation_id
                         and o.operation_type = 'purchase')
         or exists(select 1 from public.fc3_receipt_lines rl
                   where rl.kitchen_id = old.kitchen_id and rl.receipt_id = old.id
                     and rl.movement_id is null)
         or not exists(select 1 from public.fc3_receipt_lines rl
                       where rl.kitchen_id = old.kitchen_id and rl.receipt_id = old.id) then
        raise exception 'Receipt cannot be posted without its purchase movements';
      end if;
    end if;
    return new;
  end if;

  if tg_op = 'DELETE' then
    select r.status into v_status from public.fc3_receipts r
    where r.kitchen_id = old.kitchen_id and r.id = old.receipt_id;
    if v_status <> 'draft' then raise exception 'Only draft receipt lines can be deleted'; end if;
    return old;
  end if;
  if old.movement_id is null and new.movement_id is not null
     and old.kitchen_id = new.kitchen_id and old.receipt_id = new.receipt_id
     and old.purchase_line_id = new.purchase_line_id
     and old.received_qty_base = new.received_qty_base
     and old.unit_cost_base_currency = new.unit_cost_base_currency then
    select r.status into v_status from public.fc3_receipts r
    where r.kitchen_id = old.kitchen_id and r.id = old.receipt_id;
    if v_status = 'draft' and exists(select 1 from public.fc3_movements m
        where m.kitchen_id = new.kitchen_id and m.id = new.movement_id
          and m.movement_type = 'purchase') then
      return new;
    end if;
  end if;
  raise exception 'Receipt lines are immutable except for the posting movement link';
end; $$;

-- ------------------------------------------------------------
-- B4. Core helpers (internal; never granted to clients)
-- ------------------------------------------------------------

create or replace function public.fc3_assert_role(
  p_kitchen_id uuid, p_allowed text[] default array['chef','cook']::text[]
) returns text
language plpgsql stable security definer set search_path = '' as $$
declare v_role text;
begin
  v_role := public.fc3_role(p_kitchen_id);
  if v_role is null or not (v_role = any(p_allowed)) then
    raise exception 'Not authorized for this kitchen' using errcode = '42501';
  end if;
  return v_role;
end; $$;

create or replace function public.fc3_next_code(p_kitchen_id uuid, p_kind text, p_prefix text)
returns text language plpgsql security definer set search_path = '' as $$
declare v_n bigint;
begin
  insert into public.fc3_code_counters as c (kitchen_id,kind,last_value)
  values (p_kitchen_id,p_kind,1)
  on conflict (kitchen_id,kind) do update set last_value = c.last_value + 1
  returning c.last_value into v_n;
  return p_prefix || '-' || lpad(v_n::text, 6, '0');
end; $$;

create or replace function public.fc3_assert_period_open(p_kitchen_id uuid, p_date date)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if exists(select 1 from public.fc3_periods p
            where p.kitchen_id = p_kitchen_id and p_date between p.period_start and p.period_end) then
    raise exception 'Date % falls inside a closed period', p_date;
  end if;
end; $$;

-- Takes the locks every writer needs, always in the same order:
-- 1) shared kitchen period lock, 2) item locks sorted by id.
create or replace function public.fc3_lock_write(p_kitchen_id uuid, p_date date, p_items uuid[])
returns void language plpgsql security definer set search_path = '' as $$
declare v_item uuid; v_n integer; v_found integer;
begin
  perform pg_catalog.pg_advisory_xact_lock_shared(
    pg_catalog.hashtextextended('fc3:period:' || p_kitchen_id::text, 0));
  perform public.fc3_assert_period_open(p_kitchen_id, p_date);
  select count(distinct x) into v_n from unnest(p_items) as x;
  select count(*) into v_found from public.fc3_items i
  where i.kitchen_id = p_kitchen_id and i.id in (select distinct y from unnest(p_items) as y);
  if v_n <> v_found then raise exception 'Item does not belong to this kitchen'; end if;
  for v_item in select distinct z from unnest(p_items) as z order by z loop
    perform pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended('fc3:item:' || p_kitchen_id::text || ':' || v_item::text, 0));
  end loop;
end; $$;

-- Idempotent operation registry. The payload fingerprint binds a request_id
-- to its data; reuse with different data (or by another user) is rejected.
create or replace function public.fc3_begin_operation(
  p_kitchen_id uuid, p_request_id uuid, p_type text, p_date date,
  p_payload jsonb, p_reversal_of uuid default null
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_hash text;
  v_op public.fc3_operations%rowtype;
begin
  if p_request_id is null then raise exception 'request_id is required'; end if;
  v_hash := encode(pg_catalog.sha256(pg_catalog.convert_to(
              coalesce(p_payload,'{}'::jsonb)::text, 'UTF8')), 'hex');
  insert into public.fc3_operations
    (kitchen_id,request_id,operation_type,operation_date,payload_hash,created_by,reversal_of_operation_id)
  values (p_kitchen_id,p_request_id,p_type,p_date,v_hash,auth.uid(),p_reversal_of)
  on conflict (kitchen_id,request_id) do nothing;
  select * into v_op from public.fc3_operations o
  where o.kitchen_id = p_kitchen_id and o.request_id = p_request_id;
  if v_op.operation_type <> p_type or v_op.operation_date <> p_date
     or v_op.payload_hash <> v_hash
     or v_op.created_by is distinct from auth.uid() then
    raise exception 'request_id was already used for a different operation';
  end if;
  return v_op.id;
end; $$;

create or replace function public.fc3_assert_fence(
  p_kitchen_id uuid, p_item_id uuid, p_date date, p_is_count boolean
) returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_is_count then
    if exists(select 1 from public.fc3_stock_counts c
              where c.kitchen_id = p_kitchen_id and c.item_id = p_item_id and c.count_date > p_date) then
      raise exception 'A later stock count exists for this item';
    end if;
  else
    if exists(select 1 from public.fc3_stock_counts c
              where c.kitchen_id = p_kitchen_id and c.item_id = p_item_id and c.count_date >= p_date) then
      raise exception 'Movement date must be after the latest stock count of this item';
    end if;
  end if;
end; $$;

create or replace function public.fc3_insert_movement(
  p_kitchen_id uuid, p_op uuid, p_line integer, p_item uuid, p_type text, p_date date,
  p_qty numeric, p_unit_cost numeric, p_value numeric default null,
  p_source_unit text default null, p_reason text default null, p_note text default null,
  p_reverses bigint default null
) returns bigint language plpgsql security definer set search_path = '' as $$
declare v_id bigint;
begin
  perform public.fc3_assert_fence(p_kitchen_id, p_item, p_date, p_type = 'stock_count');
  insert into public.fc3_movements
    (kitchen_id,item_id,operation_id,line_no,movement_type,movement_date,qty_base,
     unit_cost,value,source_unit,reason,note,reverses_movement_id,created_by)
  values (p_kitchen_id,p_item,p_op,p_line,p_type,p_date,p_qty,p_unit_cost,
          coalesce(p_value, round(p_qty * p_unit_cost, 10)),
          p_source_unit,p_reason,p_note,p_reverses,auth.uid())
  returning id into v_id;
  return v_id;
end; $$;

-- ------------------------------------------------------------
-- B5. Chronological WAC replay (versioned, never destructive)
-- ------------------------------------------------------------

create or replace function public.fc3_replay_item(p_kitchen_id uuid, p_item_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  r record; v_old record; v_ch record;
  v_run uuid := gen_random_uuid();
  v_qty numeric := 0; v_value numeric := 0; v_avg numeric := 0; v_last_cost numeric := 0;
  v_seq integer := 0; v_ap_cost numeric; v_ap_value numeric;
begin
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('fc3:item:' || p_kitchen_id::text || ':' || p_item_id::text, 0));
  if not exists(select 1 from public.fc3_items i where i.kitchen_id = p_kitchen_id and i.id = p_item_id) then
    raise exception 'Item not found';
  end if;

  for r in
    select m.id, m.movement_date, m.qty_base, m.unit_cost, m.value
    from public.fc3_movements m
    where m.kitchen_id = p_kitchen_id and m.item_id = p_item_id
    order by m.movement_date,
             case when m.movement_type = 'opening' then 0
                  when m.movement_type = 'stock_count' then 3
                  when m.qty_base > 0 then 1 else 2 end,
             m.id
  loop
    v_seq := v_seq + 1;
    if r.qty_base > 0 then
      v_ap_value := r.value;
      v_ap_cost := r.unit_cost;
      v_qty := v_qty + r.qty_base;
      v_value := v_value + v_ap_value;
      v_last_cost := r.unit_cost;
    else
      if v_qty + r.qty_base < 0 then
        raise exception 'Insufficient stock for item % on %: chronological balance would be %',
          p_item_id, r.movement_date, v_qty + r.qty_base;
      end if;
      if v_qty + r.qty_base = 0 then
        v_ap_value := -v_value;
      else
        v_ap_value := -round((-r.qty_base) * v_value / v_qty, 10);
      end if;
      v_ap_cost := round(abs(v_ap_value) / (-r.qty_base), 10);
      v_qty := v_qty + r.qty_base;
      v_value := v_value + v_ap_value;
    end if;
    if v_qty = 0 then v_avg := 0; else v_avg := round(v_value / v_qty, 10); end if;

    select * into v_old from public.fc3_movement_valuations v where v.movement_id = r.id;
    if not found then
      insert into public.fc3_movement_valuations
        (movement_id,kitchen_id,item_id,qty_after,average_cost_after,inventory_value_after,
         applied_unit_cost,applied_value,seq)
      values (r.id,p_kitchen_id,p_item_id,v_qty,v_avg,v_value,v_ap_cost,v_ap_value,v_seq);
    elsif (v_old.seq,v_old.qty_after,v_old.average_cost_after,v_old.inventory_value_after,
           v_old.applied_unit_cost,v_old.applied_value)
          is distinct from (v_seq,v_qty,v_avg,v_value,v_ap_cost,v_ap_value) then
      insert into public.fc3_valuation_history
        (run_id,movement_id,kitchen_id,item_id,seq,qty_after,average_cost_after,
         inventory_value_after,applied_unit_cost,applied_value,valid_from)
      values (v_run,v_old.movement_id,v_old.kitchen_id,v_old.item_id,v_old.seq,v_old.qty_after,
              v_old.average_cost_after,v_old.inventory_value_after,v_old.applied_unit_cost,
              v_old.applied_value,v_old.recalculated_at);
      update public.fc3_movement_valuations
         set seq = v_seq, qty_after = v_qty, average_cost_after = v_avg,
             inventory_value_after = v_value, applied_unit_cost = v_ap_cost,
             applied_value = v_ap_value, recalculated_at = now()
       where movement_id = r.id;
    end if;

    select * into v_ch from public.fc3_cost_history h
    where h.source_movement_id = r.id and h.superseded_at is null;
    if not found then
      insert into public.fc3_cost_history
        (kitchen_id,item_id,effective_on,average_cost,inventory_qty,inventory_value,source_movement_id)
      values (p_kitchen_id,p_item_id,r.movement_date,v_avg,v_qty,v_value,r.id);
    elsif (v_ch.effective_on,v_ch.average_cost,v_ch.inventory_qty,v_ch.inventory_value)
          is distinct from (r.movement_date,v_avg,v_qty,v_value) then
      update public.fc3_cost_history set superseded_at = now() where id = v_ch.id;
      insert into public.fc3_cost_history
        (kitchen_id,item_id,effective_on,average_cost,inventory_qty,inventory_value,source_movement_id)
      values (p_kitchen_id,p_item_id,r.movement_date,v_avg,v_qty,v_value,r.id);
    end if;
  end loop;

  insert into public.fc3_item_balances
    (kitchen_id,item_id,on_hand,average_cost,inventory_value,last_cost,last_recalculated_at)
  values (p_kitchen_id,p_item_id,v_qty,v_avg,v_value,v_last_cost,now())
  on conflict (kitchen_id,item_id) do update set
    on_hand = excluded.on_hand, average_cost = excluded.average_cost,
    inventory_value = excluded.inventory_value, last_cost = excluded.last_cost,
    last_recalculated_at = now();
end; $$;

-- Replays several items in id order (same order as locks) then refreshes
-- the cost snapshots of every recipe that depends on them.
create or replace function public.fc3_replay_items(p_kitchen_id uuid, p_items uuid[])
returns void language plpgsql security definer set search_path = '' as $$
declare v_item uuid;
begin
  for v_item in select distinct z from unnest(p_items) as z order by z loop
    perform public.fc3_replay_item(p_kitchen_id, v_item);
  end loop;
  perform public.fc3_refresh_recipe_costs(p_kitchen_id, p_items);
end; $$;

-- Unit conversion: item-registered units win; standard mass/volume units
-- fall back to g/ml, crossing families only when density is defined.
create or replace function public.fc3_to_base(
  p_kitchen_id uuid, p_item_id uuid, p_qty numeric, p_unit text
) returns numeric language plpgsql security definer set search_path = '' as $$
declare
  v_unit text := lower(trim(p_unit)); v_factor numeric; v_base text; v_density numeric;
  v_mass numeric; v_vol numeric;
begin
  select u.factor_to_base into v_factor from public.fc3_item_units u
  where u.kitchen_id = p_kitchen_id and u.item_id = p_item_id and u.unit_code = v_unit;
  if found then return p_qty * v_factor; end if;
  select i.base_unit, i.density_g_per_ml into v_base, v_density from public.fc3_items i
  where i.kitchen_id = p_kitchen_id and i.id = p_item_id;
  if not found then raise exception 'Item not found'; end if;
  v_mass := case v_unit when 'mg' then 0.001 when 'g' then 1 when 'kg' then 1000 end;
  v_vol  := case v_unit when 'ml' then 1 when 'l' then 1000 end;
  if v_mass is not null then
    if v_base = 'g' then return p_qty * v_mass; end if;
    if v_base = 'ml' then
      if v_density is null then raise exception 'Density required for weight-to-volume conversion'; end if;
      return p_qty * v_mass / v_density;
    end if;
  elsif v_vol is not null then
    if v_base = 'ml' then return p_qty * v_vol; end if;
    if v_base = 'g' then
      if v_density is null then raise exception 'Density required for volume-to-weight conversion'; end if;
      return p_qty * v_vol * v_density;
    end if;
  end if;
  raise exception 'Unit % is not defined for this item', p_unit;
end; $$;

create or replace function public.fc3_convert_to_base(
  p_kitchen_id uuid, p_item_id uuid, p_qty numeric, p_unit text
) returns numeric language plpgsql security definer set search_path = '' as $$
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef','cook']::text[]);
  return public.fc3_to_base(p_kitchen_id, p_item_id, p_qty, p_unit);
end; $$;

-- ------------------------------------------------------------
-- B6. Items and units
-- ------------------------------------------------------------

create or replace function public.fc3_create_item(
  p_kitchen_id uuid, p_name text, p_base_unit text, p_category text default null,
  p_density numeric default null, p_minimum numeric default 0, p_yield_pct numeric default 100
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  if p_name is null or trim(p_name) = '' then raise exception 'Item name is required'; end if;
  if p_base_unit not in ('g','ml','pc') then raise exception 'Base unit must be g, ml or pc'; end if;
  if p_density is not null and p_density <= 0 then raise exception 'Density must be positive'; end if;
  if p_minimum < 0 then raise exception 'Minimum stock cannot be negative'; end if;
  if p_yield_pct <= 0 or p_yield_pct > 100 then raise exception 'Yield must be in (0,100]'; end if;
  insert into public.fc3_items(kitchen_id,item_code,name,category,base_unit,density_g_per_ml,minimum_stock,yield_pct)
  values (p_kitchen_id, public.fc3_next_code(p_kitchen_id,'item','ITM'), trim(p_name), p_category,
          p_base_unit, p_density, p_minimum, p_yield_pct)
  returning id into v_id;
  insert into public.fc3_item_units(kitchen_id,item_id,unit_code,unit_name,factor_to_base,
                                    is_purchase_unit,is_usage_unit,is_default_purchase)
  values (p_kitchen_id, v_id, p_base_unit, p_base_unit, 1, true, true, true);
  insert into public.fc3_item_balances(kitchen_id,item_id) values (p_kitchen_id, v_id);
  return v_id;
end; $$;

create or replace function public.fc3_update_item(
  p_kitchen_id uuid, p_item_id uuid, p_name text, p_category text, p_density numeric,
  p_minimum numeric, p_yield_pct numeric, p_active boolean
) returns void
language plpgsql security definer set search_path = '' as $$
declare v_old public.fc3_items%rowtype; v_on_hand numeric;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('fc3:item:' || p_kitchen_id::text || ':' || p_item_id::text, 0));
  select * into v_old from public.fc3_items i where i.kitchen_id = p_kitchen_id and i.id = p_item_id;
  if not found then raise exception 'Item does not belong to this kitchen'; end if;
  if p_name is null or trim(p_name) = '' then raise exception 'Item name is required'; end if;
  if p_density is not null and p_density <= 0 then raise exception 'Density must be positive'; end if;
  if p_minimum < 0 then raise exception 'Minimum stock cannot be negative'; end if;
  if p_yield_pct <= 0 or p_yield_pct > 100 then raise exception 'Yield must be in (0,100]'; end if;
  if v_old.is_active and not p_active then
    select b.on_hand into v_on_hand from public.fc3_item_balances b
    where b.kitchen_id = p_kitchen_id and b.item_id = p_item_id;
    if coalesce(v_on_hand,0) > 0 then raise exception 'Cannot deactivate an item that has stock'; end if;
  end if;
  update public.fc3_items set name = trim(p_name), category = p_category, density_g_per_ml = p_density,
         minimum_stock = p_minimum, yield_pct = p_yield_pct, is_active = p_active
   where kitchen_id = p_kitchen_id and id = p_item_id;
  if v_old.yield_pct <> p_yield_pct or v_old.density_g_per_ml is distinct from p_density then
    perform public.fc3_refresh_recipe_costs(p_kitchen_id, array[p_item_id]);
  end if;
end; $$;

create or replace function public.fc3_add_item_unit(
  p_kitchen_id uuid, p_item_id uuid, p_unit_code text, p_unit_name text, p_factor numeric,
  p_purchase boolean default true, p_usage boolean default true, p_default_purchase boolean default false
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  if p_factor is null or p_factor <= 0 then raise exception 'Conversion factor must be positive'; end if;
  if not exists(select 1 from public.fc3_items i where i.kitchen_id = p_kitchen_id and i.id = p_item_id) then
    raise exception 'Item does not belong to this kitchen';
  end if;
  if p_default_purchase then
    update public.fc3_item_units set is_default_purchase = false
     where kitchen_id = p_kitchen_id and item_id = p_item_id;
  end if;
  insert into public.fc3_item_units(kitchen_id,item_id,unit_code,unit_name,factor_to_base,
                                    is_purchase_unit,is_usage_unit,is_default_purchase)
  values (p_kitchen_id,p_item_id,lower(trim(p_unit_code)),trim(p_unit_name),p_factor,
          p_purchase,p_usage,p_default_purchase)
  returning id into v_id;
  return v_id;
end; $$;

-- ------------------------------------------------------------
-- B7. Opening balance (one per item, never orphaned)
-- ------------------------------------------------------------

create or replace function public.fc3_set_opening_balance(
  p_kitchen_id uuid, p_request_id uuid, p_item_id uuid, p_date date, p_qty numeric, p_unit_cost numeric
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_op uuid; v_payload jsonb;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  if p_qty is null or p_unit_cost is null or p_qty < 0 or p_unit_cost < 0 then
    raise exception 'Opening quantity and cost cannot be negative';
  end if;
  perform public.fc3_lock_write(p_kitchen_id, p_date, array[p_item_id]);
  v_payload := jsonb_build_object('item_id',p_item_id,'qty',p_qty,'unit_cost',p_unit_cost);

  if exists(select 1 from public.fc3_opening_balances ob
            where ob.kitchen_id = p_kitchen_id and ob.item_id = p_item_id) then
    if exists(select 1 from public.fc3_operations o where o.kitchen_id = p_kitchen_id
              and o.request_id = p_request_id and o.operation_type = 'opening') then
      return public.fc3_begin_operation(p_kitchen_id,p_request_id,'opening',p_date,v_payload);
    end if;
    raise exception 'An opening balance already exists for this item';
  end if;
  if exists(select 1 from public.fc3_movements m where m.kitchen_id = p_kitchen_id
            and m.item_id = p_item_id and m.movement_date < p_date) then
    raise exception 'Opening balance date must be the earliest inventory date';
  end if;
  v_op := public.fc3_begin_operation(p_kitchen_id,p_request_id,'opening',p_date,v_payload);
  insert into public.fc3_opening_balances(kitchen_id,item_id,opening_date,opening_qty_base,opening_unit_cost)
  values (p_kitchen_id,p_item_id,p_date,p_qty,p_unit_cost);
  if p_qty > 0 then
    perform public.fc3_insert_movement(p_kitchen_id,v_op,1,p_item_id,'opening',p_date,p_qty,p_unit_cost,
                                       null,'base');
    perform public.fc3_replay_items(p_kitchen_id, array[p_item_id]);
  end if;
  return v_op;
end; $$;

-- ------------------------------------------------------------
-- B8. Purchases, partial receipts
-- ------------------------------------------------------------

create or replace function public.fc3_create_purchase(
  p_kitchen_id uuid, p_supplier text, p_invoice text, p_date date, p_currency text,
  p_exchange_rate numeric, p_notes text default null
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  if p_exchange_rate is null or p_exchange_rate <= 0 then raise exception 'Exchange rate must be positive'; end if;
  insert into public.fc3_purchases(kitchen_id,supplier_name,invoice_number,purchased_on,currency,exchange_rate,notes,created_by)
  values (p_kitchen_id,p_supplier,p_invoice,p_date,upper(coalesce(p_currency,'MYR')),p_exchange_rate,p_notes,auth.uid())
  returning id into v_id;
  return v_id;
end; $$;

-- Net cost is always computed server-side:
--   (qty * unit_price - discount + extra_cost) * exchange_rate.
-- Sales tax is intentionally not part of item cost in V1.
create or replace function public.fc3_add_purchase_line(
  p_kitchen_id uuid, p_purchase_id uuid, p_item_id uuid, p_qty numeric, p_unit text, p_factor numeric,
  p_unit_price numeric, p_discount numeric default 0, p_extra_cost numeric default 0,
  p_net_base numeric default null
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid; v_rate numeric(18,8); v_registered numeric(24,10); v_expected numeric(24,10);
  v_active boolean; v_unit text := lower(trim(p_unit));
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  if p_qty is null or p_qty <= 0 or p_factor is null or p_factor <= 0
     or p_unit_price is null or p_unit_price < 0 or p_discount < 0 or p_extra_cost < 0 then
    raise exception 'Invalid purchase line values';
  end if;
  select p.exchange_rate into v_rate from public.fc3_purchases p
  where p.kitchen_id = p_kitchen_id and p.id = p_purchase_id and p.status = 'draft' for update;
  if not found then raise exception 'Draft purchase not found'; end if;
  select i.is_active into v_active from public.fc3_items i
  where i.kitchen_id = p_kitchen_id and i.id = p_item_id;
  if not found then raise exception 'Item does not belong to this kitchen'; end if;
  if not v_active then raise exception 'Item is inactive'; end if;
  select u.factor_to_base into v_registered from public.fc3_item_units u
  where u.kitchen_id = p_kitchen_id and u.item_id = p_item_id and u.unit_code = v_unit and u.is_purchase_unit;
  if not found then raise exception 'Purchase unit is not registered for this item'; end if;
  if v_registered <> p_factor then
    raise exception 'Purchase conversion factor does not match the registered item unit';
  end if;
  if p_discount > p_qty * p_unit_price then raise exception 'Discount exceeds the line value'; end if;
  v_expected := round((p_qty * p_unit_price - p_discount + p_extra_cost) * v_rate, 10);
  if p_net_base is not null and abs(p_net_base - v_expected) > 0.0000001 then
    raise exception 'Supplied base-currency net cost does not match the server calculation';
  end if;
  insert into public.fc3_purchase_lines(kitchen_id,purchase_id,item_id,purchase_qty,purchase_unit,
         conversion_factor,unit_price,discount,extra_cost,net_cost_base_currency)
  values (p_kitchen_id,p_purchase_id,p_item_id,p_qty,v_unit,v_registered,p_unit_price,p_discount,
          p_extra_cost,v_expected)
  returning id into v_id;
  return v_id;
end; $$;

create or replace function public.fc3_confirm_purchase(p_kitchen_id uuid, p_purchase_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  perform 1 from public.fc3_purchases p
  where p.kitchen_id = p_kitchen_id and p.id = p_purchase_id and p.status = 'draft' for update;
  if not found then raise exception 'Draft purchase not found'; end if;
  if not exists(select 1 from public.fc3_purchase_lines l
                where l.kitchen_id = p_kitchen_id and l.purchase_id = p_purchase_id) then
    raise exception 'Purchase has no lines';
  end if;
  update public.fc3_purchases set status = 'posted' where kitchen_id = p_kitchen_id and id = p_purchase_id;
end; $$;

create or replace function public.fc3_cancel_purchase(p_kitchen_id uuid, p_purchase_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  perform 1 from public.fc3_purchases p
  where p.kitchen_id = p_kitchen_id and p.id = p_purchase_id and p.status in ('draft','posted') for update;
  if not found then raise exception 'Purchase not found or already cancelled'; end if;
  if exists(select 1 from public.fc3_receipts r where r.kitchen_id = p_kitchen_id
            and r.purchase_id = p_purchase_id and r.status in ('draft','posted')) then
    raise exception 'Purchase has active receipts';
  end if;
  update public.fc3_purchases set status = 'cancelled' where kitchen_id = p_kitchen_id and id = p_purchase_id;
end; $$;

create or replace function public.fc3_create_receipt(
  p_kitchen_id uuid, p_purchase_id uuid, p_receipt_number text, p_received_on date,
  p_notes text default null
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  insert into public.fc3_receipts(kitchen_id,purchase_id,receipt_number,received_on,notes,created_by)
  select p_kitchen_id,p_purchase_id,p_receipt_number,p_received_on,p_notes,auth.uid()
  where exists(select 1 from public.fc3_purchases p where p.kitchen_id = p_kitchen_id
               and p.id = p_purchase_id and p.status = 'posted')
  returning id into v_id;
  if v_id is null then raise exception 'Confirmed purchase not found'; end if;
  return v_id;
end; $$;

-- The unit cost is NOT accepted from the client: it is derived from the
-- purchase line (net base-currency cost / ordered base quantity).
create or replace function public.fc3_add_receipt_line(
  p_kitchen_id uuid, p_receipt_id uuid, p_purchase_line_id uuid, p_received_qty_base numeric
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid; v_net numeric(24,10); v_ordered numeric(24,10); v_pl_purchase uuid; v_r_purchase uuid;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  if p_received_qty_base is null or p_received_qty_base <= 0 then
    raise exception 'Received quantity must be positive';
  end if;
  select pl.net_cost_base_currency, pl.ordered_qty_base, pl.purchase_id
    into v_net, v_ordered, v_pl_purchase
  from public.fc3_purchase_lines pl where pl.kitchen_id = p_kitchen_id and pl.id = p_purchase_line_id;
  if not found then raise exception 'Purchase line not found'; end if;
  select r.purchase_id into v_r_purchase from public.fc3_receipts r
  where r.kitchen_id = p_kitchen_id and r.id = p_receipt_id and r.status = 'draft' for update;
  if not found then raise exception 'Draft receipt not found'; end if;
  if v_r_purchase <> v_pl_purchase then
    raise exception 'Receipt and purchase line do not belong to the same purchase';
  end if;
  insert into public.fc3_receipt_lines(kitchen_id,receipt_id,purchase_line_id,received_qty_base,unit_cost_base_currency)
  values (p_kitchen_id,p_receipt_id,p_purchase_line_id,p_received_qty_base,round(v_net / v_ordered, 10))
  returning id into v_id;
  return v_id;
end; $$;

create or replace function public.fc3_cancel_receipt(p_kitchen_id uuid, p_receipt_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  perform 1 from public.fc3_receipts r
  where r.kitchen_id = p_kitchen_id and r.id = p_receipt_id and r.status = 'draft' for update;
  if not found then raise exception 'Draft receipt not found'; end if;
  update public.fc3_receipts set status = 'cancelled' where kitchen_id = p_kitchen_id and id = p_receipt_id;
end; $$;

create or replace function public.fc3_update_receipt_status(p_kitchen_id uuid, p_purchase_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_any boolean; v_all boolean;
begin
  select coalesce(bool_or(x.recv > 0), false), coalesce(bool_and(x.recv >= x.ordered), false)
    into v_any, v_all
  from (select pl.ordered_qty_base as ordered,
               coalesce((select sum(rl.received_qty_base)
                         from public.fc3_receipt_lines rl
                         join public.fc3_receipts r on r.kitchen_id = rl.kitchen_id and r.id = rl.receipt_id
                         where rl.kitchen_id = pl.kitchen_id and rl.purchase_line_id = pl.id
                           and r.status = 'posted'), 0) as recv
        from public.fc3_purchase_lines pl
        where pl.kitchen_id = p_kitchen_id and pl.purchase_id = p_purchase_id) x;
  update public.fc3_purchases
     set receipt_status = case when v_all then 'complete' when v_any then 'partial' else 'none' end
   where kitchen_id = p_kitchen_id and id = p_purchase_id;
end; $$;

create or replace function public.fc3_post_receipt(
  p_kitchen_id uuid, p_request_id uuid, p_receipt_id uuid
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_receipt public.fc3_receipts%rowtype; v_op uuid; r record; v_line integer := 0;
  v_items uuid[]; v_prior_qty numeric; v_prior_val numeric; v_value numeric(24,10);
  v_mid bigint; v_existing_request uuid;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  select * into v_receipt from public.fc3_receipts x
  where x.kitchen_id = p_kitchen_id and x.id = p_receipt_id for update;
  if not found then raise exception 'Receipt not found'; end if;
  if v_receipt.status = 'posted' then
    select o.request_id into v_existing_request from public.fc3_operations o
    where o.kitchen_id = p_kitchen_id and o.id = v_receipt.movement_operation_id;
    if v_existing_request = p_request_id then return v_receipt.movement_operation_id; end if;
    raise exception 'Receipt was already posted by a different request';
  end if;
  if v_receipt.status <> 'draft' then raise exception 'Receipt is not draft'; end if;

  select array_agg(distinct pl.item_id) into v_items
  from public.fc3_receipt_lines rl
  join public.fc3_purchase_lines pl on pl.kitchen_id = rl.kitchen_id and pl.id = rl.purchase_line_id
  where rl.kitchen_id = p_kitchen_id and rl.receipt_id = p_receipt_id;
  if v_items is null then raise exception 'Receipt has no lines'; end if;

  perform public.fc3_lock_write(p_kitchen_id, v_receipt.received_on, v_items);
  v_op := public.fc3_begin_operation(p_kitchen_id,p_request_id,'purchase',v_receipt.received_on,
            jsonb_build_object('receipt_id',p_receipt_id));

  for r in
    select rl.id as rl_id, rl.purchase_line_id, rl.received_qty_base, rl.unit_cost_base_currency,
           pl.item_id, pl.ordered_qty_base, pl.net_cost_base_currency
    from public.fc3_receipt_lines rl
    join public.fc3_purchase_lines pl on pl.kitchen_id = rl.kitchen_id and pl.id = rl.purchase_line_id
    where rl.kitchen_id = p_kitchen_id and rl.receipt_id = p_receipt_id
    order by rl.id
  loop
    v_line := v_line + 1;
    select coalesce(sum(x.received_qty_base),0), coalesce(sum(m.value),0)
      into v_prior_qty, v_prior_val
    from public.fc3_receipt_lines x
    join public.fc3_receipts rr on rr.kitchen_id = x.kitchen_id and rr.id = x.receipt_id
    join public.fc3_movements m on m.kitchen_id = x.kitchen_id and m.id = x.movement_id
    where x.kitchen_id = p_kitchen_id and x.purchase_line_id = r.purchase_line_id and rr.status = 'posted';
    -- The receipt that completes a line absorbs the rounding remainder so the
    -- total received value equals the purchase line net cost exactly.
    if v_prior_qty + r.received_qty_base = r.ordered_qty_base then
      v_value := r.net_cost_base_currency - v_prior_val;
    else
      v_value := round(r.received_qty_base * r.unit_cost_base_currency, 10);
    end if;
    if v_value < 0 then raise exception 'Computed receipt value is negative'; end if;
    v_mid := public.fc3_insert_movement(p_kitchen_id,v_op,v_line,r.item_id,'purchase',
               v_receipt.received_on,r.received_qty_base,r.unit_cost_base_currency,v_value,'base');
    update public.fc3_receipt_lines set movement_id = v_mid where id = r.rl_id;
  end loop;

  update public.fc3_receipts set status = 'posted', movement_operation_id = v_op,
         approved_by = auth.uid(), approved_at = now()
   where kitchen_id = p_kitchen_id and id = p_receipt_id;
  perform public.fc3_update_receipt_status(p_kitchen_id, v_receipt.purchase_id);
  perform public.fc3_replay_items(p_kitchen_id, v_items);
  return v_op;
end; $$;

-- ------------------------------------------------------------
-- B9. Waste: request -> chef decision -> single posting
-- ------------------------------------------------------------

create or replace function public.fc3_submit_waste(
  p_kitchen_id uuid, p_request_id uuid, p_item_id uuid, p_date date, p_qty_base numeric,
  p_reason_code text, p_note text default null
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_hash text; v_row public.fc3_waste_requests%rowtype;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef','cook']::text[]);
  if p_request_id is null then raise exception 'request_id is required'; end if;
  if p_qty_base is null or p_qty_base <= 0 then raise exception 'Waste quantity must be positive'; end if;
  if p_date is null then raise exception 'Waste date is required'; end if;
  v_hash := encode(pg_catalog.sha256(pg_catalog.convert_to(
      jsonb_build_object('item_id',p_item_id,'date',p_date,'qty',p_qty_base,
                         'reason',p_reason_code,'note',p_note)::text,'UTF8')),'hex');
  if not exists(select 1 from public.fc3_items i where i.kitchen_id = p_kitchen_id
                and i.id = p_item_id and i.is_active) then
    raise exception 'Active item not found in this kitchen';
  end if;
  perform public.fc3_assert_period_open(p_kitchen_id, p_date);
  insert into public.fc3_waste_requests(kitchen_id,request_id,payload_hash,item_id,waste_date,qty_base,
                                        reason_code,note,requested_by)
  values (p_kitchen_id,p_request_id,v_hash,p_item_id,p_date,p_qty_base,p_reason_code,p_note,auth.uid())
  on conflict (kitchen_id,request_id) do nothing;
  select * into v_row from public.fc3_waste_requests w
  where w.kitchen_id = p_kitchen_id and w.request_id = p_request_id;
  if v_row.payload_hash <> v_hash or v_row.requested_by is distinct from auth.uid() then
    raise exception 'request_id was already used for a different waste request';
  end if;
  return v_row.id;
end; $$;

create or replace function public.fc3_decide_waste(
  p_kitchen_id uuid, p_decision_request_id uuid, p_waste_request_id uuid,
  p_approve boolean, p_note text default null
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_w public.fc3_waste_requests%rowtype; v_op uuid; v_bal public.fc3_item_balances%rowtype;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  if p_decision_request_id is null or p_approve is null then
    raise exception 'decision request_id and decision are required';
  end if;
  select * into v_w from public.fc3_waste_requests w
  where w.kitchen_id = p_kitchen_id and w.id = p_waste_request_id for update;
  if not found then raise exception 'Waste request not found'; end if;
  if v_w.status <> 'pending' then
    if v_w.decision_request_id = p_decision_request_id and ((v_w.status = 'approved') = p_approve) then
      return v_w.id;
    end if;
    raise exception 'Waste request was already decided';
  end if;

  if not p_approve then
    update public.fc3_waste_requests set status = 'rejected', decided_by = auth.uid(),
           decided_at = now(), decision_note = p_note, decision_request_id = p_decision_request_id
     where id = v_w.id;
    return v_w.id;
  end if;

  perform public.fc3_lock_write(p_kitchen_id, v_w.waste_date, array[v_w.item_id]);
  select * into v_bal from public.fc3_item_balances b
  where b.kitchen_id = p_kitchen_id and b.item_id = v_w.item_id;
  if not found or v_bal.on_hand < v_w.qty_base then raise exception 'Insufficient current stock'; end if;
  v_op := public.fc3_begin_operation(p_kitchen_id,p_decision_request_id,'waste',v_w.waste_date,
            jsonb_build_object('waste_request_id',v_w.id));
  perform public.fc3_insert_movement(p_kitchen_id,v_op,1,v_w.item_id,'waste',v_w.waste_date,
            -v_w.qty_base,v_bal.average_cost,null,null,v_w.reason_code,v_w.note);
  update public.fc3_waste_requests set status = 'approved', decided_by = auth.uid(), decided_at = now(),
         decision_note = p_note, decision_request_id = p_decision_request_id, operation_id = v_op
   where id = v_w.id;
  perform public.fc3_replay_items(p_kitchen_id, array[v_w.item_id]);
  return v_w.id;
end; $$;

-- ------------------------------------------------------------
-- B10. Stock count
-- ------------------------------------------------------------

create or replace function public.fc3_post_stock_count(
  p_kitchen_id uuid, p_request_id uuid, p_item_id uuid, p_date date, p_counted_qty numeric,
  p_reason_code text default null, p_note text default null
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_op uuid; v_bal public.fc3_item_balances%rowtype; v_delta numeric(24,10);
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  if p_counted_qty is null or p_counted_qty < 0 then raise exception 'Counted quantity cannot be negative'; end if;
  perform public.fc3_lock_write(p_kitchen_id, p_date, array[p_item_id]);
  v_op := public.fc3_begin_operation(p_kitchen_id,p_request_id,'stock_count',p_date,
            jsonb_build_object('item_id',p_item_id,'counted',p_counted_qty,'reason',p_reason_code,'note',p_note));
  if exists(select 1 from public.fc3_stock_counts c where c.kitchen_id = p_kitchen_id and c.operation_id = v_op) then
    return v_op;
  end if;
  select * into v_bal from public.fc3_item_balances b where b.kitchen_id = p_kitchen_id and b.item_id = p_item_id;
  if not found then raise exception 'Item balance not found'; end if;
  perform public.fc3_assert_fence(p_kitchen_id, p_item_id, p_date, true);
  if exists(select 1 from public.fc3_movements m where m.kitchen_id = p_kitchen_id
            and m.item_id = p_item_id and m.movement_date > p_date) then
    raise exception 'Stock count date precedes existing movements of this item';
  end if;
  v_delta := round(p_counted_qty - v_bal.on_hand, 10);
  if v_delta <> 0 and p_reason_code is null then raise exception 'A reason is required when the count differs'; end if;
  insert into public.fc3_stock_counts(kitchen_id,item_id,operation_id,count_date,counted_qty,book_qty,
                                      delta_qty,reason_code,note,counted_by)
  values (p_kitchen_id,p_item_id,v_op,p_date,p_counted_qty,v_bal.on_hand,v_delta,p_reason_code,p_note,auth.uid());
  if v_delta <> 0 then
    perform public.fc3_insert_movement(p_kitchen_id,v_op,1,p_item_id,'stock_count',p_date,v_delta,
              v_bal.average_cost,null,null,p_reason_code,p_note);
    perform public.fc3_replay_items(p_kitchen_id, array[p_item_id]);
  end if;
  return v_op;
end; $$;

-- ------------------------------------------------------------
-- B11. Recipe costing, snapshots, sub-recipes
-- ------------------------------------------------------------

-- Cost of one full batch of a recipe from live balances.
-- Item cost: average cost, falling back to last purchase cost when stock is
-- zero; if neither exists the item is reported in "missing" (never invented).
-- Line cost = qty_base * unit cost / (yield_pct / 100).
-- Sub-recipe line cost = qty * (sub batch cost / sub batch_yield_qty).
create or replace function public.fc3_calc_recipe_cost(
  p_kitchen_id uuid, p_recipe_id uuid, p_depth integer default 0
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  r record; v_total numeric := 0; v_unit numeric; v_missing jsonb := '[]'::jsonb;
  v_sub jsonb; v_yield numeric;
begin
  if p_depth > 25 then raise exception 'Sub-recipe nesting too deep or cyclic'; end if;
  for r in
    select l.item_id, l.sub_recipe_id, l.qty_base, i.yield_pct, b.average_cost, b.last_cost
    from public.fc3_recipe_lines l
    left join public.fc3_items i on i.kitchen_id = l.kitchen_id and i.id = l.item_id
    left join public.fc3_item_balances b on b.kitchen_id = l.kitchen_id and b.item_id = l.item_id
    where l.kitchen_id = p_kitchen_id and l.recipe_id = p_recipe_id
    order by l.id
  loop
    if r.item_id is not null then
      v_unit := case when coalesce(r.average_cost,0) > 0 then r.average_cost
                     else coalesce(r.last_cost,0) end;
      if v_unit = 0 then v_missing := v_missing || to_jsonb(r.item_id::text); end if;
      v_total := v_total + r.qty_base * v_unit * 100 / r.yield_pct;
    else
      select sr.batch_yield_qty into v_yield from public.fc3_recipes sr
      where sr.kitchen_id = p_kitchen_id and sr.id = r.sub_recipe_id;
      if v_yield is null or v_yield <= 0 then raise exception 'Sub-recipe has no batch yield'; end if;
      v_sub := public.fc3_calc_recipe_cost(p_kitchen_id, r.sub_recipe_id, p_depth + 1);
      v_total := v_total + (v_sub->>'total')::numeric / v_yield * r.qty_base;
      v_missing := v_missing || (v_sub->'missing');
    end if;
  end loop;
  return jsonb_build_object('total', v_total, 'missing', v_missing);
end; $$;

-- Appends a snapshot only when cost (or the missing-cost set) changed.
-- Snapshots are immutable, so past reports never change silently.
create or replace function public.fc3_take_recipe_snapshot(
  p_kitchen_id uuid, p_recipe_id uuid, p_reason text
) returns void language plpgsql security definer set search_path = '' as $$
declare
  v_rec public.fc3_recipes%rowtype; v_calc jsonb; v_total numeric(24,10); v_missing jsonb;
  v_prev public.fc3_recipe_cost_snapshots%rowtype; v_change numeric;
begin
  select * into v_rec from public.fc3_recipes x where x.kitchen_id = p_kitchen_id and x.id = p_recipe_id;
  if not found then raise exception 'Recipe not found'; end if;
  if not v_rec.is_active then return; end if;
  v_calc := public.fc3_calc_recipe_cost(p_kitchen_id, p_recipe_id);
  v_total := round((v_calc->>'total')::numeric, 10);
  v_missing := v_calc->'missing';
  select * into v_prev from public.fc3_recipe_cost_snapshots s
  where s.kitchen_id = p_kitchen_id and s.recipe_id = p_recipe_id order by s.id desc limit 1;
  if found then
    if v_prev.cost_total = v_total and v_prev.missing_items = v_missing then return; end if;
    if v_prev.cost_total > 0 then
      v_change := round((v_total - v_prev.cost_total) / v_prev.cost_total * 100, 4);
    end if;
  end if;
  insert into public.fc3_recipe_cost_snapshots
    (kitchen_id,recipe_id,reason,cost_total,cost_per_portion,cost_per_yield_unit,has_missing_cost,
     missing_items,previous_snapshot_id,change_pct,alert)
  values (p_kitchen_id,p_recipe_id,p_reason,v_total,round(v_total / v_rec.portions, 10),
          case when v_rec.batch_yield_qty is null then null
               else round(v_total / v_rec.batch_yield_qty, 10) end,
          jsonb_array_length(v_missing) > 0, v_missing,
          case when v_prev.id is null then null else v_prev.id end,
          v_change, v_change is not null and abs(v_change) >= 5);
end; $$;

create or replace function public.fc3_snapshot_recipe_chain(
  p_kitchen_id uuid, p_recipe_id uuid, p_reason text
) returns void language plpgsql security definer set search_path = '' as $$
declare v_r uuid;
begin
  for v_r in
    with recursive up(rid) as (
      select p_recipe_id
      union
      select l.recipe_id from public.fc3_recipe_lines l join up on l.sub_recipe_id = up.rid
      where l.kitchen_id = p_kitchen_id)
    select rid from up order by rid
  loop
    perform public.fc3_take_recipe_snapshot(p_kitchen_id, v_r, p_reason);
  end loop;
end; $$;

create or replace function public.fc3_refresh_recipe_costs(p_kitchen_id uuid, p_items uuid[])
returns void language plpgsql security definer set search_path = '' as $$
declare v_r uuid;
begin
  for v_r in
    with recursive up(rid) as (
      select l.recipe_id from public.fc3_recipe_lines l
      where l.kitchen_id = p_kitchen_id and l.item_id = any(p_items)
      union
      select l.recipe_id from public.fc3_recipe_lines l join up on l.sub_recipe_id = up.rid
      where l.kitchen_id = p_kitchen_id)
    select rid from up order by rid
  loop
    perform public.fc3_take_recipe_snapshot(p_kitchen_id, v_r, 'ingredient_cost_change');
  end loop;
end; $$;

create or replace function public.fc3_create_recipe(
  p_kitchen_id uuid, p_name text, p_category text, p_portions numeric,
  p_batch_qty numeric, p_batch_unit text, p_is_sub boolean, p_output_item_id uuid default null
) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_base text;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  if p_name is null or trim(p_name) = '' then raise exception 'Recipe name is required'; end if;
  if p_portions is null or p_portions <= 0 then raise exception 'Portions must be positive'; end if;
  if (p_is_sub or p_output_item_id is not null)
     and (p_batch_qty is null or p_batch_qty <= 0 or p_batch_unit is null) then
    raise exception 'Batch yield quantity and unit are required for sub-recipes and produced items';
  end if;
  if p_output_item_id is not null then
    select i.base_unit into v_base from public.fc3_items i
    where i.kitchen_id = p_kitchen_id and i.id = p_output_item_id;
    if not found then raise exception 'Output item does not belong to this kitchen'; end if;
    if v_base <> p_batch_unit then raise exception 'Batch yield unit must equal the output item base unit'; end if;
  end if;
  insert into public.fc3_recipes(kitchen_id,recipe_code,name,category,portions,batch_yield_qty,
                                 batch_yield_unit,is_sub_recipe,output_item_id)
  values (p_kitchen_id, public.fc3_next_code(p_kitchen_id,'recipe','RCP'), trim(p_name), p_category,
          p_portions, p_batch_qty, p_batch_unit, p_is_sub, p_output_item_id)
  returning id into v_id;
  insert into public.fc3_recipe_prices(kitchen_id,recipe_id) values (p_kitchen_id, v_id);
  perform public.fc3_take_recipe_snapshot(p_kitchen_id, v_id, 'recipe_edit');
  return v_id;
end; $$;

create or replace function public.fc3_update_recipe(
  p_kitchen_id uuid, p_recipe_id uuid, p_name text, p_category text, p_portions numeric,
  p_batch_qty numeric, p_batch_unit text, p_output_item_id uuid, p_active boolean
) returns void language plpgsql security definer set search_path = '' as $$
declare v_base text; v_is_sub boolean;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('fc3:recipes:' || p_kitchen_id::text, 0));
  select r.is_sub_recipe into v_is_sub from public.fc3_recipes r
  where r.kitchen_id = p_kitchen_id and r.id = p_recipe_id for update;
  if not found then raise exception 'Recipe not found'; end if;
  if p_name is null or trim(p_name) = '' then raise exception 'Recipe name is required'; end if;
  if p_portions is null or p_portions <= 0 then raise exception 'Portions must be positive'; end if;
  if (v_is_sub or p_output_item_id is not null)
     and (p_batch_qty is null or p_batch_qty <= 0 or p_batch_unit is null) then
    raise exception 'Batch yield quantity and unit are required for sub-recipes and produced items';
  end if;
  if p_output_item_id is not null then
    select i.base_unit into v_base from public.fc3_items i
    where i.kitchen_id = p_kitchen_id and i.id = p_output_item_id;
    if not found then raise exception 'Output item does not belong to this kitchen'; end if;
    if v_base <> p_batch_unit then raise exception 'Batch yield unit must equal the output item base unit'; end if;
  end if;
  if exists(select 1 from public.fc3_recipe_lines l where l.kitchen_id = p_kitchen_id
            and l.sub_recipe_id = p_recipe_id) and (not p_active or p_batch_unit is null) then
    raise exception 'Recipe is used as a sub-recipe and cannot be deactivated or lose its yield unit';
  end if;
  update public.fc3_recipes set name = trim(p_name), category = p_category, portions = p_portions,
         batch_yield_qty = p_batch_qty, batch_yield_unit = p_batch_unit,
         output_item_id = p_output_item_id, is_active = p_active
   where kitchen_id = p_kitchen_id and id = p_recipe_id;
  perform public.fc3_snapshot_recipe_chain(p_kitchen_id, p_recipe_id, 'recipe_edit');
end; $$;

create or replace function public.fc3_set_recipe_line(
  p_kitchen_id uuid, p_recipe_id uuid, p_item_id uuid, p_sub_recipe_id uuid,
  p_qty numeric, p_unit text
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid; v_qty_base numeric; v_sub public.fc3_recipes%rowtype; v_active boolean;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('fc3:recipes:' || p_kitchen_id::text, 0));
  if p_qty is null or p_qty <= 0 then raise exception 'Quantity must be positive'; end if;
  if (p_item_id is null) = (p_sub_recipe_id is null) then
    raise exception 'Exactly one of item or sub-recipe is required';
  end if;
  perform 1 from public.fc3_recipes r where r.kitchen_id = p_kitchen_id and r.id = p_recipe_id and r.is_active;
  if not found then raise exception 'Active recipe not found'; end if;

  if p_item_id is not null then
    select i.is_active into v_active from public.fc3_items i where i.kitchen_id = p_kitchen_id and i.id = p_item_id;
    if not found then raise exception 'Item does not belong to this kitchen'; end if;
    if not v_active then raise exception 'Item is inactive'; end if;
    v_qty_base := public.fc3_to_base(p_kitchen_id, p_item_id, p_qty, p_unit);
  else
    if p_sub_recipe_id = p_recipe_id then raise exception 'A recipe cannot contain itself'; end if;
    select * into v_sub from public.fc3_recipes r where r.kitchen_id = p_kitchen_id and r.id = p_sub_recipe_id;
    if not found then raise exception 'Sub-recipe not found in this kitchen'; end if;
    if not v_sub.is_sub_recipe or not v_sub.is_active or v_sub.batch_yield_qty is null then
      raise exception 'Referenced recipe is not an active sub-recipe with a batch yield';
    end if;
    if lower(trim(p_unit)) <> v_sub.batch_yield_unit then
      raise exception 'Sub-recipe quantity must be expressed in its yield unit (%)', v_sub.batch_yield_unit;
    end if;
    if exists(
      with recursive d(rid) as (
        select p_sub_recipe_id
        union
        select l.sub_recipe_id from public.fc3_recipe_lines l join d on l.recipe_id = d.rid
        where l.kitchen_id = p_kitchen_id and l.sub_recipe_id is not null)
      select 1 from d where rid = p_recipe_id) then
      raise exception 'Circular sub-recipe dependency detected';
    end if;
    v_qty_base := p_qty;
  end if;

  insert into public.fc3_recipe_lines(kitchen_id,recipe_id,item_id,sub_recipe_id,qty_base)
  values (p_kitchen_id,p_recipe_id,p_item_id,p_sub_recipe_id,v_qty_base)
  returning id into v_id;
  perform public.fc3_snapshot_recipe_chain(p_kitchen_id, p_recipe_id, 'recipe_edit');
  return v_id;
end; $$;

create or replace function public.fc3_remove_recipe_line(p_kitchen_id uuid, p_line_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_recipe uuid;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('fc3:recipes:' || p_kitchen_id::text, 0));
  delete from public.fc3_recipe_lines l
  where l.kitchen_id = p_kitchen_id and l.id = p_line_id returning l.recipe_id into v_recipe;
  if v_recipe is null then raise exception 'Recipe line not found'; end if;
  perform public.fc3_snapshot_recipe_chain(p_kitchen_id, v_recipe, 'recipe_edit');
end; $$;

create or replace function public.fc3_set_recipe_price(
  p_kitchen_id uuid, p_recipe_id uuid, p_sell_price numeric, p_target_pct numeric
) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  if p_sell_price is not null and p_sell_price <= 0 then raise exception 'Selling price must be positive'; end if;
  if p_target_pct <= 0 or p_target_pct >= 100 then raise exception 'Target food cost must be in (0,100)'; end if;
  update public.fc3_recipe_prices set sell_price = p_sell_price, target_food_cost_pct = p_target_pct,
         updated_at = now(), updated_by = auth.uid()
   where kitchen_id = p_kitchen_id and recipe_id = p_recipe_id;
  if not found then raise exception 'Recipe not found'; end if;
end; $$;

create or replace function public.fc3_recipe_cost(p_kitchen_id uuid, p_recipe_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_rec public.fc3_recipes%rowtype; v_calc jsonb; v_total numeric;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef','cook']::text[]);
  select * into v_rec from public.fc3_recipes r where r.kitchen_id = p_kitchen_id and r.id = p_recipe_id;
  if not found then raise exception 'Recipe not found'; end if;
  v_calc := public.fc3_calc_recipe_cost(p_kitchen_id, p_recipe_id);
  v_total := (v_calc->>'total')::numeric;
  return jsonb_build_object('total', v_total, 'per_portion', v_total / v_rec.portions,
    'per_yield_unit', case when v_rec.batch_yield_qty is null then null else v_total / v_rec.batch_yield_qty end,
    'missing_items', v_calc->'missing');
end; $$;

-- ------------------------------------------------------------
-- B12. Production (batch preparation of a recipe into a stock item)
-- Policy: no backdating before the latest movement of any consumed item
-- (ingredient cost at posting time becomes the output's cost).
-- ------------------------------------------------------------

create or replace function public.fc3_post_production(
  p_kitchen_id uuid, p_request_id uuid, p_recipe_id uuid, p_date date, p_output_qty numeric,
  p_note text default null
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_rec public.fc3_recipes%rowtype; v_scale numeric; v_need jsonb; v_items uuid[]; v_op uuid;
  r record; v_bal public.fc3_item_balances%rowtype; v_line integer := 0;
  v_total numeric(24,10) := 0; v_val numeric(24,10); v_details jsonb := '[]'::jsonb;
  v_latest date; v_out_cost numeric(24,10);
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  if p_output_qty is null or p_output_qty <= 0 then raise exception 'Output quantity must be positive'; end if;
  select * into v_rec from public.fc3_recipes x where x.kitchen_id = p_kitchen_id and x.id = p_recipe_id;
  if not found or not v_rec.is_active then raise exception 'Active recipe not found'; end if;
  if v_rec.output_item_id is null or v_rec.batch_yield_qty is null then
    raise exception 'Recipe has no output item or batch yield';
  end if;
  if exists(select 1 from public.fc3_recipe_lines l
            join public.fc3_recipes sr on sr.kitchen_id = l.kitchen_id and sr.id = l.sub_recipe_id
            where l.kitchen_id = p_kitchen_id and l.recipe_id = p_recipe_id and sr.output_item_id is null) then
    raise exception 'A sub-recipe used by this recipe has no output stock item';
  end if;
  v_scale := p_output_qty / v_rec.batch_yield_qty;

  select jsonb_agg(jsonb_build_object('item', y.item_id, 'need', y.n) order by y.item_id)
    into v_need
  from (select x.item_id, round(sum(x.need), 10) as n
        from (select l.item_id as item_id, l.qty_base * v_scale * 100 / i.yield_pct as need
              from public.fc3_recipe_lines l
              join public.fc3_items i on i.kitchen_id = l.kitchen_id and i.id = l.item_id
              where l.kitchen_id = p_kitchen_id and l.recipe_id = p_recipe_id and l.item_id is not null
              union all
              select sr.output_item_id, l.qty_base * v_scale
              from public.fc3_recipe_lines l
              join public.fc3_recipes sr on sr.kitchen_id = l.kitchen_id and sr.id = l.sub_recipe_id
              where l.kitchen_id = p_kitchen_id and l.recipe_id = p_recipe_id
                and l.sub_recipe_id is not null) x
        group by x.item_id) y;
  if v_need is null then raise exception 'Recipe has no lines'; end if;
  select array_agg((e->>'item')::uuid) into v_items from jsonb_array_elements(v_need) e;
  if v_rec.output_item_id = any(v_items) then raise exception 'Recipe consumes its own output item'; end if;

  perform public.fc3_lock_write(p_kitchen_id, p_date, v_items || v_rec.output_item_id);
  v_op := public.fc3_begin_operation(p_kitchen_id,p_request_id,'production',p_date,
            jsonb_build_object('recipe_id',p_recipe_id,'output_qty',p_output_qty,'note',p_note));
  if exists(select 1 from public.fc3_production_runs pr where pr.kitchen_id = p_kitchen_id
            and pr.operation_id = v_op) then
    return v_op;
  end if;

  for r in select (e->>'item')::uuid as item_id, (e->>'need')::numeric as need
           from jsonb_array_elements(v_need) e order by 1 loop
    if r.need <= 0 then raise exception 'Required quantity is too small to post'; end if;
    select * into v_bal from public.fc3_item_balances b where b.kitchen_id = p_kitchen_id and b.item_id = r.item_id;
    if not found or v_bal.on_hand < r.need then raise exception 'Insufficient stock for item %', r.item_id; end if;
    if v_bal.average_cost <= 0 then raise exception 'Ingredient cost unavailable for item %', r.item_id; end if;
    select max(m.movement_date) into v_latest from public.fc3_movements m
    where m.kitchen_id = p_kitchen_id and m.item_id = r.item_id;
    if v_latest > p_date then
      raise exception 'Production cannot be dated before the latest movement of ingredient %', r.item_id;
    end if;
    v_val := round(r.need * v_bal.average_cost, 10);
    v_total := v_total + v_val;
    v_line := v_line + 1;
    perform public.fc3_insert_movement(p_kitchen_id,v_op,v_line,r.item_id,'production',p_date,
              -r.need,v_bal.average_cost,-v_val);
    v_details := v_details || jsonb_build_object('item_id',r.item_id,'qty',r.need,
                   'unit_cost',v_bal.average_cost,'value',v_val);
  end loop;

  v_out_cost := round(v_total / p_output_qty, 10);
  v_line := v_line + 1;
  perform public.fc3_insert_movement(p_kitchen_id,v_op,v_line,v_rec.output_item_id,'production',p_date,
            p_output_qty,v_out_cost,v_total);
  insert into public.fc3_production_runs(kitchen_id,operation_id,recipe_id,output_item_id,production_date,
                                         output_qty,consumed_value,output_unit_cost,details,note,created_by)
  values (p_kitchen_id,v_op,p_recipe_id,v_rec.output_item_id,p_date,p_output_qty,v_total,v_out_cost,
          v_details,p_note,auth.uid());
  perform public.fc3_replay_items(p_kitchen_id, v_items || v_rec.output_item_id);
  return v_op;
end; $$;

-- ------------------------------------------------------------
-- B13. Reversal (compensating movements; history is never edited)
-- ------------------------------------------------------------

create or replace function public.fc3_reverse_operation(
  p_kitchen_id uuid, p_request_id uuid, p_operation_id uuid, p_date date, p_reason text
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_o public.fc3_operations%rowtype; v_items uuid[]; v_rev uuid; m record; v_line integer := 0;
  v_unit numeric; v_val numeric; v_purchase uuid; v_existing uuid;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  select * into v_o from public.fc3_operations o
  where o.kitchen_id = p_kitchen_id and o.id = p_operation_id for update;
  if not found then raise exception 'Operation not found'; end if;
  if v_o.operation_type in ('opening','reversal') then raise exception 'This operation type cannot be reversed'; end if;
  if v_o.status = 'reversed' then
    select rv.id into v_existing from public.fc3_operations rv
    where rv.kitchen_id = p_kitchen_id and rv.request_id = p_request_id
      and rv.operation_type = 'reversal' and rv.reversal_of_operation_id = v_o.id;
    if v_existing is not null then return v_existing; end if;
    raise exception 'Operation was already reversed';
  end if;
  if p_date is null or p_date < v_o.operation_date then
    raise exception 'Reversal date cannot precede the original operation date';
  end if;
  select array_agg(distinct mv.item_id) into v_items from public.fc3_movements mv
  where mv.kitchen_id = p_kitchen_id and mv.operation_id = v_o.id;
  if v_items is null then raise exception 'Operation has no movements to reverse'; end if;

  perform public.fc3_lock_write(p_kitchen_id, p_date, v_items);
  v_rev := public.fc3_begin_operation(p_kitchen_id,p_request_id,'reversal',p_date,
             jsonb_build_object('operation_id',v_o.id,'reason',p_reason), v_o.id);
  for m in select * from public.fc3_movements mv
           where mv.kitchen_id = p_kitchen_id and mv.operation_id = v_o.id order by mv.line_no loop
    v_line := v_line + 1;
    v_val := null;
    if m.qty_base > 0 then
      select coalesce(b.average_cost,0) into v_unit from public.fc3_item_balances b
      where b.kitchen_id = p_kitchen_id and b.item_id = m.item_id;
    else
      -- Reversing an outflow restores exactly the value that left the stock.
      select coalesce(v.applied_unit_cost, m.unit_cost), -v.applied_value into v_unit, v_val
      from public.fc3_movement_valuations v where v.movement_id = m.id;
    end if;
    perform public.fc3_insert_movement(p_kitchen_id,v_rev,v_line,m.item_id,'reversal',p_date,
              -m.qty_base,coalesce(v_unit,0),v_val,null,p_reason,null,m.id);
  end loop;
  update public.fc3_operations set status = 'reversed' where id = v_o.id;
  if v_o.operation_type = 'purchase' then
    for v_purchase in
      select distinct r.purchase_id from public.fc3_receipts r
      where r.kitchen_id = p_kitchen_id and r.movement_operation_id = v_o.id and r.status = 'posted'
    loop
      update public.fc3_receipts set status = 'reversed'
       where kitchen_id = p_kitchen_id and purchase_id = v_purchase
         and movement_operation_id = v_o.id and status = 'posted';
      perform public.fc3_update_receipt_status(p_kitchen_id, v_purchase);
    end loop;
  end if;
  perform public.fc3_replay_items(p_kitchen_id, v_items);
  return v_rev;
end; $$;

-- ------------------------------------------------------------
-- B14. Period close
-- Takes the kitchen period lock exclusively: it waits for in-flight writers
-- and blocks new ones until it commits. After commit, writers see the closed
-- period and are rejected. Corrections go into the next open period.
-- ------------------------------------------------------------

create or replace function public.fc3_close_period(
  p_kitchen_id uuid, p_request_id uuid, p_start date, p_end date, p_note text default null
) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_ex public.fc3_periods%rowtype; v_max_end date;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);
  if p_request_id is null or p_start is null or p_end is null or p_start > p_end then
    raise exception 'Invalid period';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('fc3:period:' || p_kitchen_id::text, 0));
  select * into v_ex from public.fc3_periods p where p.kitchen_id = p_kitchen_id and p.request_id = p_request_id;
  if found then
    if v_ex.period_start = p_start and v_ex.period_end = p_end then return v_ex.id; end if;
    raise exception 'request_id was already used for a different period';
  end if;
  if p_end > current_date then raise exception 'A period cannot end in the future'; end if;
  if exists(select 1 from public.fc3_periods p where p.kitchen_id = p_kitchen_id
            and p.period_start <= p_end and p.period_end >= p_start) then
    raise exception 'Period overlaps a closed period';
  end if;
  select max(p.period_end) into v_max_end from public.fc3_periods p where p.kitchen_id = p_kitchen_id;
  if v_max_end is not null and p_start <> v_max_end + 1 then
    raise exception 'Periods must be closed contiguously; next start must be %', v_max_end + 1;
  end if;
  if exists(select 1 from public.fc3_receipts r where r.kitchen_id = p_kitchen_id
            and r.status = 'draft' and r.received_on between p_start and p_end) then
    raise exception 'Draft receipts exist inside the period';
  end if;
  if exists(select 1 from public.fc3_waste_requests w where w.kitchen_id = p_kitchen_id
            and w.status = 'pending' and w.waste_date between p_start and p_end) then
    raise exception 'Pending waste requests exist inside the period';
  end if;
  insert into public.fc3_periods(kitchen_id,request_id,period_start,period_end,note)
  values (p_kitchen_id,p_request_id,p_start,p_end,p_note) returning id into v_id;
  insert into public.fc3_period_balances(period_id,kitchen_id,item_id,closing_qty,closing_average_cost,closing_value)
  select v_id, i.kitchen_id, i.id, coalesce(v.qty_after,0), coalesce(v.average_cost_after,0),
         coalesce(v.inventory_value_after,0)
  from public.fc3_items i
  left join lateral (
    select mv.qty_after, mv.average_cost_after, mv.inventory_value_after
    from public.fc3_movement_valuations mv
    join public.fc3_movements m on m.id = mv.movement_id
    where mv.kitchen_id = i.kitchen_id and mv.item_id = i.id and m.movement_date <= p_end
    order by mv.seq desc limit 1) v on true
  where i.kitchen_id = p_kitchen_id;
  return v_id;
end; $$;

-- ------------------------------------------------------------
-- B15. Reporting views (security_invoker: RLS of the caller applies)
-- ------------------------------------------------------------

create view public.fc3_purchase_line_receipts with (security_invoker = true) as
select pl.kitchen_id, pl.purchase_id, pl.id as purchase_line_id, pl.item_id,
       pl.ordered_qty_base,
       coalesce(sum(rl.received_qty_base) filter (where r.status = 'posted'), 0) as received_qty_base,
       pl.ordered_qty_base
         - coalesce(sum(rl.received_qty_base) filter (where r.status = 'posted'), 0) as remaining_qty_base,
       coalesce(sum(m.value) filter (where r.status = 'posted'), 0) as received_value,
       pl.net_cost_base_currency
from public.fc3_purchase_lines pl
left join public.fc3_receipt_lines rl on rl.kitchen_id = pl.kitchen_id and rl.purchase_line_id = pl.id
left join public.fc3_receipts r on r.kitchen_id = rl.kitchen_id and r.id = rl.receipt_id
left join public.fc3_movements m on m.kitchen_id = rl.kitchen_id and m.id = rl.movement_id
group by pl.kitchen_id, pl.purchase_id, pl.id, pl.item_id, pl.ordered_qty_base, pl.net_cost_base_currency;

create view public.fc3_received_purchases_export with (security_invoker = true) as
select p.kitchen_id, p.invoice_number, p.supplier_name, p.currency, p.exchange_rate,
       r.receipt_number, r.received_on, i.item_code, i.name as item_name,
       rl.received_qty_base, rl.unit_cost_base_currency, m.value as received_value,
       p.receipt_status
from public.fc3_receipt_lines rl
join public.fc3_receipts r on r.kitchen_id = rl.kitchen_id and r.id = rl.receipt_id and r.status = 'posted'
join public.fc3_purchases p on p.kitchen_id = r.kitchen_id and p.id = r.purchase_id
join public.fc3_purchase_lines pl on pl.kitchen_id = rl.kitchen_id and pl.id = rl.purchase_line_id
join public.fc3_items i on i.kitchen_id = pl.kitchen_id and i.id = pl.item_id
join public.fc3_movements m on m.kitchen_id = rl.kitchen_id and m.id = rl.movement_id;

create view public.fc3_low_stock with (security_invoker = true) as
select i.kitchen_id, i.id as item_id, i.item_code, i.name, i.minimum_stock, b.on_hand
from public.fc3_items i
join public.fc3_item_balances b on b.kitchen_id = i.kitchen_id and b.item_id = i.id
where i.is_active and i.minimum_stock > 0 and b.on_hand < i.minimum_stock;

create view public.fc3_recipe_current_cost with (security_invoker = true) as
select distinct on (s.kitchen_id, s.recipe_id)
       s.kitchen_id, s.recipe_id, s.id as snapshot_id, s.computed_at, s.cost_total,
       s.cost_per_portion, s.cost_per_yield_unit, s.has_missing_cost, s.change_pct, s.alert
from public.fc3_recipe_cost_snapshots s
order by s.kitchen_id, s.recipe_id, s.id desc;

-- ------------------------------------------------------------
-- B16. RLS and privileges for the new tables
-- ------------------------------------------------------------

alter table public.fc3_code_counters enable row level security;
alter table public.fc3_valuation_history enable row level security;
alter table public.fc3_periods enable row level security;
alter table public.fc3_period_balances enable row level security;
alter table public.fc3_stock_counts enable row level security;
alter table public.fc3_waste_requests enable row level security;
alter table public.fc3_production_runs enable row level security;
alter table public.fc3_recipe_cost_snapshots enable row level security;

revoke all on table
  public.fc3_code_counters, public.fc3_valuation_history, public.fc3_periods,
  public.fc3_period_balances, public.fc3_stock_counts, public.fc3_waste_requests,
  public.fc3_production_runs, public.fc3_recipe_cost_snapshots
from anon, authenticated;

grant select on table
  public.fc3_valuation_history, public.fc3_periods, public.fc3_period_balances,
  public.fc3_stock_counts, public.fc3_waste_requests, public.fc3_production_runs,
  public.fc3_recipe_cost_snapshots
to authenticated;

create policy fc3_valuation_history_tenant_read on public.fc3_valuation_history
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_periods_tenant_read on public.fc3_periods
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_period_balances_tenant_read on public.fc3_period_balances
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_stock_counts_tenant_read on public.fc3_stock_counts
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_waste_requests_tenant_read on public.fc3_waste_requests
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_production_runs_tenant_read on public.fc3_production_runs
for select to authenticated using (public.fc3_role(kitchen_id) is not null);
create policy fc3_recipe_snapshots_tenant_read on public.fc3_recipe_cost_snapshots
for select to authenticated using (public.fc3_role(kitchen_id) is not null);

revoke all on table
  public.fc3_purchase_line_receipts, public.fc3_received_purchases_export,
  public.fc3_low_stock, public.fc3_recipe_current_cost
from anon, authenticated;
grant select on table
  public.fc3_purchase_line_receipts, public.fc3_received_purchases_export,
  public.fc3_low_stock, public.fc3_recipe_current_cost
to authenticated;

-- ------------------------------------------------------------
-- B17. Function privileges: explicit allow-list
-- Everything in public named fc3_* is first revoked from PUBLIC, anon and
-- authenticated (Supabase default privileges may grant EXECUTE explicitly),
-- then only the client RPC allow-list is granted back to authenticated.
-- ------------------------------------------------------------

do $$
declare
  f record;
  v_allow text[] := array[
    'fc3_role','fc3_create_item','fc3_update_item','fc3_add_item_unit','fc3_convert_to_base',
    'fc3_set_opening_balance','fc3_create_purchase','fc3_add_purchase_line','fc3_confirm_purchase',
    'fc3_cancel_purchase','fc3_create_receipt','fc3_add_receipt_line','fc3_cancel_receipt',
    'fc3_post_receipt','fc3_submit_waste','fc3_decide_waste','fc3_post_stock_count',
    'fc3_create_recipe','fc3_update_recipe','fc3_set_recipe_line','fc3_remove_recipe_line',
    'fc3_set_recipe_price','fc3_recipe_cost','fc3_post_production','fc3_reverse_operation',
    'fc3_close_period'];
begin
  for f in
    select p.oid::regprocedure as sig, p.proname
    from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname like 'fc3\_%'
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname = any(v_allow) then
      execute format('grant execute on function %s to authenticated', f.sig);
    end if;
  end loop;
end $$;

-- ============================================================
-- END OF Food Cost V3 FINAL SCHEMA
-- ============================================================

commit;
