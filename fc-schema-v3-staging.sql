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
-- END OF SCHEMA FOUNDATION
-- No COMMIT is included intentionally: review and test first.
-- ------------------------------------------------------------
