-- Patch 11: daily purchase-request lists for Hanoura Kitchen Pro.
-- This is not a supplier/invoice module and contains no prices or costs.
-- Chef and cook prepare and submit the list. Purchasing reads it and
-- updates line fulfilment status. Chef can cancel or reopen it.

begin;

create table if not exists public.hk_daily_orders (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null
    references public.kitchens(id) on delete cascade,
  order_date date not null,
  status text not null default 'draft'
    constraint hk_daily_orders_status_check
    check (
      status in (
        'draft',
        'submitted',
        'ordered',
        'completed',
        'cancelled'
      )
    ),
  notes text
    constraint hk_daily_orders_notes_check
    check (
      notes is null
      or (btrim(notes) <> '' and length(notes) <= 1000)
    ),
  submitted_at timestamptz,
  submitted_by uuid references auth.users(id) on delete set null,
  cancelled_at timestamptz,
  cancelled_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null
);

create unique index if not exists hk_daily_orders_kitchen_date_uidx
  on public.hk_daily_orders (kitchen_id, order_date)
  where status <> 'cancelled';

create index if not exists hk_daily_orders_kitchen_date_idx
  on public.hk_daily_orders (kitchen_id, order_date desc, status);

create table if not exists public.hk_daily_order_lines (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null
    references public.kitchens(id) on delete cascade,
  daily_order_id uuid not null
    references public.hk_daily_orders(id) on delete cascade,
  item_id uuid references public.fc3_items(id) on delete set null,
  item_unit_id uuid
    references public.fc3_item_units(id) on delete set null,
  item_code text
    constraint hk_daily_order_lines_item_code_check
    check (
      item_code is null
      or (btrim(item_code) <> '' and length(item_code) <= 64)
    ),
  item_name text not null
    constraint hk_daily_order_lines_item_name_check
    check (btrim(item_name) <> '' and length(item_name) <= 160),
  category text
    constraint hk_daily_order_lines_category_check
    check (
      category is null
      or (btrim(category) <> '' and length(category) <= 80)
    ),
  unit_code text
    constraint hk_daily_order_lines_unit_code_check
    check (
      unit_code is null
      or (btrim(unit_code) <> '' and length(unit_code) <= 32)
    ),
  unit_name text not null
    constraint hk_daily_order_lines_unit_name_check
    check (btrim(unit_name) <> '' and length(unit_name) <= 80),
  quantity numeric(14,3) not null
    constraint hk_daily_order_lines_quantity_check
    check (quantity > 0 and quantity <= 1000000),
  priority text not null default 'normal'
    constraint hk_daily_order_lines_priority_check
    check (priority in ('low', 'normal', 'urgent')),
  status text not null default 'pending'
    constraint hk_daily_order_lines_status_check
    check (
      status in (
        'pending',
        'ordered',
        'received',
        'unavailable',
        'cancelled'
      )
    ),
  notes text
    constraint hk_daily_order_lines_notes_check
    check (
      notes is null
      or (btrim(notes) <> '' and length(notes) <= 1000)
    ),
  sort_order integer not null default 0
    constraint hk_daily_order_lines_sort_order_check
    check (sort_order between -10000 and 10000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null
);

create unique index if not exists hk_daily_order_lines_item_uidx
  on public.hk_daily_order_lines (
    daily_order_id,
    item_id,
    coalesce(
      item_unit_id,
      '00000000-0000-0000-0000-000000000000'::uuid
    )
  )
  where item_id is not null and status <> 'cancelled';

create index if not exists hk_daily_order_lines_order_idx
  on public.hk_daily_order_lines (
    daily_order_id,
    status,
    sort_order
  );

create index if not exists hk_daily_order_lines_kitchen_category_idx
  on public.hk_daily_order_lines (kitchen_id, category, sort_order);

alter table public.hk_daily_orders enable row level security;
alter table public.hk_daily_order_lines enable row level security;

revoke all on table public.hk_daily_orders
  from public, anon, authenticated;
revoke all on table public.hk_daily_order_lines
  from public, anon, authenticated;
grant all on table public.hk_daily_orders to service_role;
grant all on table public.hk_daily_order_lines to service_role;

create or replace function public.hk_touch_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $hk_touch_updated_at$
begin
  new.updated_at := now();
  return new;
end;
$hk_touch_updated_at$;

drop trigger if exists hk_daily_orders_touch_updated_at
  on public.hk_daily_orders;
create trigger hk_daily_orders_touch_updated_at
before update on public.hk_daily_orders
for each row
execute function public.hk_touch_updated_at();

drop trigger if exists hk_daily_order_lines_touch_updated_at
  on public.hk_daily_order_lines;
create trigger hk_daily_order_lines_touch_updated_at
before update on public.hk_daily_order_lines
for each row
execute function public.hk_touch_updated_at();

create or replace view public.hk_daily_orders_directory
with (security_invoker = false) as
select
  o.id,
  o.kitchen_id,
  o.order_date,
  o.status,
  o.notes,
  o.submitted_at,
  o.submitted_by,
  o.cancelled_at,
  o.cancelled_by,
  o.created_at,
  o.updated_at,
  o.created_by,
  o.updated_by,
  coalesce(a.line_count, 0) as line_count,
  coalesce(a.pending_count, 0) as pending_count,
  coalesce(a.ordered_count, 0) as ordered_count,
  coalesce(a.received_count, 0) as received_count,
  coalesce(a.unavailable_count, 0) as unavailable_count,
  coalesce(a.urgent_count, 0) as urgent_count
from public.hk_daily_orders o
left join (
  select
    daily_order_id,
    count(*) filter (where status <> 'cancelled') as line_count,
    count(*) filter (where status = 'pending') as pending_count,
    count(*) filter (where status = 'ordered') as ordered_count,
    count(*) filter (where status = 'received') as received_count,
    count(*) filter (
      where status = 'unavailable'
    ) as unavailable_count,
    count(*) filter (
      where priority = 'urgent' and status <> 'cancelled'
    ) as urgent_count
  from public.hk_daily_order_lines
  group by daily_order_id
) a on a.daily_order_id = o.id
where public.fc3_role(o.kitchen_id) = any (
  array['chef', 'cook', 'purchasing']::text[]
);

create or replace view public.hk_daily_order_lines_directory
with (security_invoker = false) as
select
  l.id,
  l.kitchen_id,
  l.daily_order_id,
  o.order_date,
  o.status as order_status,
  l.item_id,
  l.item_unit_id,
  l.item_code,
  l.item_name,
  l.category,
  l.unit_code,
  l.unit_name,
  l.quantity,
  l.priority,
  l.status,
  l.notes,
  l.sort_order,
  l.created_at,
  l.updated_at,
  l.created_by,
  l.updated_by
from public.hk_daily_order_lines l
join public.hk_daily_orders o
  on o.id = l.daily_order_id
 and o.kitchen_id = l.kitchen_id
where public.fc3_role(l.kitchen_id) = any (
  array['chef', 'cook', 'purchasing']::text[]
);

revoke all on table public.hk_daily_orders_directory
  from public, anon, authenticated;
revoke all on table public.hk_daily_order_lines_directory
  from public, anon, authenticated;
grant select on table public.hk_daily_orders_directory
  to authenticated, service_role;
grant select on table public.hk_daily_order_lines_directory
  to authenticated, service_role;

create or replace function public.hk_create_daily_order(
  p_kitchen_id uuid,
  p_order_date date default null,
  p_notes text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $hk_create_daily_order$
declare
  v_id uuid;
  v_order_date date;
  v_notes text;
  v_timezone text;
begin
  perform public.fc3_assert_role(
    p_kitchen_id,
    array['chef', 'cook']::text[]
  );

  v_order_date := p_order_date;
  if v_order_date is null then
    select s.timezone
    into v_timezone
    from public.hk_kitchen_settings s
    where s.kitchen_id = p_kitchen_id;

    v_order_date := (
      now() at time zone coalesce(v_timezone, 'Asia/Kuala_Lumpur')
    )::date;
  end if;

  if v_order_date < date '2020-01-01'
     or v_order_date > current_date + 366 then
    raise exception 'Invalid order date'
      using errcode = '22023';
  end if;

  v_notes := nullif(btrim(coalesce(p_notes, '')), '');
  if v_notes is not null and length(v_notes) > 1000 then
    raise exception 'Invalid notes'
      using errcode = '22023';
  end if;

  insert into public.hk_daily_orders (
    kitchen_id,
    order_date,
    notes,
    created_by,
    updated_by
  ) values (
    p_kitchen_id,
    v_order_date,
    v_notes,
    auth.uid(),
    auth.uid()
  )
  returning id into v_id;

  return v_id;
end;
$hk_create_daily_order$;

create or replace function public.hk_add_daily_order_line(
  p_kitchen_id uuid,
  p_daily_order_id uuid,
  p_item_id uuid default null,
  p_item_unit_id uuid default null,
  p_item_name text default null,
  p_category text default null,
  p_unit_name text default null,
  p_quantity numeric default null,
  p_priority text default 'normal',
  p_notes text default null,
  p_sort_order integer default 0
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $hk_add_daily_order_line$
declare
  v_id uuid;
  v_order_status text;
  v_item_code text;
  v_item_name text;
  v_category text;
  v_unit_code text;
  v_unit_name text;
  v_priority text;
  v_notes text;
  v_item record;
  v_unit record;
begin
  perform public.fc3_assert_role(
    p_kitchen_id,
    array['chef', 'cook']::text[]
  );

  select o.status
  into v_order_status
  from public.hk_daily_orders o
  where o.id = p_daily_order_id
    and o.kitchen_id = p_kitchen_id
  for update;

  if not found then
    raise exception 'Daily order not found'
      using errcode = 'P0002';
  end if;

  if v_order_status <> 'draft' then
    raise exception 'Daily order is not draft'
      using errcode = '55000';
  end if;

  if p_quantity is null
     or p_quantity <= 0
     or p_quantity > 1000000 then
    raise exception 'Invalid quantity'
      using errcode = '22023';
  end if;

  v_priority := lower(btrim(coalesce(p_priority, '')));
  if v_priority not in ('low', 'normal', 'urgent') then
    raise exception 'Invalid priority'
      using errcode = '22023';
  end if;

  v_notes := nullif(btrim(coalesce(p_notes, '')), '');
  if v_notes is not null and length(v_notes) > 1000 then
    raise exception 'Invalid notes'
      using errcode = '22023';
  end if;

  if p_sort_order is null
     or p_sort_order < -10000
     or p_sort_order > 10000 then
    raise exception 'Invalid sort order'
      using errcode = '22023';
  end if;

  if p_item_unit_id is not null and p_item_id is null then
    raise exception 'Item unit requires an item'
      using errcode = '22023';
  end if;

  if p_item_id is not null then
    select
      i.item_code,
      i.name,
      i.category,
      i.base_unit,
      i.is_active
    into v_item
    from public.fc3_items i
    where i.id = p_item_id
      and i.kitchen_id = p_kitchen_id;

    if not found then
      raise exception 'Item not found in this kitchen'
        using errcode = 'P0002';
    end if;

    if not coalesce(v_item.is_active, false) then
      raise exception 'Item is inactive'
        using errcode = '55000';
    end if;

    v_item_code := nullif(btrim(coalesce(v_item.item_code, '')), '');
    v_item_name := btrim(v_item.name);
    v_category := nullif(btrim(coalesce(v_item.category, '')), '');
    v_unit_code := nullif(btrim(coalesce(v_item.base_unit, '')), '');
    v_unit_name := btrim(v_item.base_unit);

    if p_item_unit_id is not null then
      select u.unit_code, u.unit_name
      into v_unit
      from public.fc3_item_units u
      where u.id = p_item_unit_id
        and u.kitchen_id = p_kitchen_id
        and u.item_id = p_item_id;

      if not found then
        raise exception 'Item unit not found for this item'
          using errcode = 'P0002';
      end if;

      v_unit_code := nullif(btrim(coalesce(v_unit.unit_code, '')), '');
      v_unit_name := btrim(v_unit.unit_name);
    end if;
  else
    v_item_code := null;
    v_item_name := btrim(coalesce(p_item_name, ''));
    v_category := nullif(btrim(coalesce(p_category, '')), '');
    v_unit_code := null;
    v_unit_name := btrim(coalesce(p_unit_name, ''));

    if v_item_name = '' or length(v_item_name) > 160 then
      raise exception 'Invalid item name'
        using errcode = '22023';
    end if;

    if v_unit_name = '' or length(v_unit_name) > 80 then
      raise exception 'Invalid unit name'
        using errcode = '22023';
    end if;

    if v_category is not null and length(v_category) > 80 then
      raise exception 'Invalid category'
        using errcode = '22023';
    end if;
  end if;

  insert into public.hk_daily_order_lines (
    kitchen_id,
    daily_order_id,
    item_id,
    item_unit_id,
    item_code,
    item_name,
    category,
    unit_code,
    unit_name,
    quantity,
    priority,
    notes,
    sort_order,
    created_by,
    updated_by
  ) values (
    p_kitchen_id,
    p_daily_order_id,
    p_item_id,
    p_item_unit_id,
    v_item_code,
    v_item_name,
    v_category,
    v_unit_code,
    v_unit_name,
    p_quantity,
    v_priority,
    v_notes,
    p_sort_order,
    auth.uid(),
    auth.uid()
  )
  returning id into v_id;

  return v_id;
end;
$hk_add_daily_order_line$;

create or replace function public.hk_update_daily_order_line(
  p_kitchen_id uuid,
  p_line_id uuid,
  p_quantity numeric,
  p_priority text,
  p_notes text,
  p_sort_order integer
)
returns void
language plpgsql
security definer
set search_path = ''
as $hk_update_daily_order_line$
declare
  v_order_status text;
  v_line_status text;
  v_priority text;
  v_notes text;
begin
  perform public.fc3_assert_role(
    p_kitchen_id,
    array['chef', 'cook']::text[]
  );

  select o.status, l.status
  into v_order_status, v_line_status
  from public.hk_daily_order_lines l
  join public.hk_daily_orders o
    on o.id = l.daily_order_id
   and o.kitchen_id = l.kitchen_id
  where l.id = p_line_id
    and l.kitchen_id = p_kitchen_id
  for update of l, o;

  if not found then
    raise exception 'Daily order line not found'
      using errcode = 'P0002';
  end if;

  if v_order_status <> 'draft' then
    raise exception 'Daily order is not draft'
      using errcode = '55000';
  end if;

  if v_line_status = 'cancelled' then
    raise exception 'Daily order line is cancelled'
      using errcode = '55000';
  end if;

  if p_quantity is null
     or p_quantity <= 0
     or p_quantity > 1000000 then
    raise exception 'Invalid quantity'
      using errcode = '22023';
  end if;

  v_priority := lower(btrim(coalesce(p_priority, '')));
  if v_priority not in ('low', 'normal', 'urgent') then
    raise exception 'Invalid priority'
      using errcode = '22023';
  end if;

  v_notes := nullif(btrim(coalesce(p_notes, '')), '');
  if v_notes is not null and length(v_notes) > 1000 then
    raise exception 'Invalid notes'
      using errcode = '22023';
  end if;

  if p_sort_order is null
     or p_sort_order < -10000
     or p_sort_order > 10000 then
    raise exception 'Invalid sort order'
      using errcode = '22023';
  end if;

  update public.hk_daily_order_lines
  set
    quantity = p_quantity,
    priority = v_priority,
    notes = v_notes,
    sort_order = p_sort_order,
    updated_at = now(),
    updated_by = auth.uid()
  where id = p_line_id
    and kitchen_id = p_kitchen_id;
end;
$hk_update_daily_order_line$;

create or replace function public.hk_delete_daily_order_line(
  p_kitchen_id uuid,
  p_line_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $hk_delete_daily_order_line$
declare
  v_order_status text;
begin
  perform public.fc3_assert_role(
    p_kitchen_id,
    array['chef', 'cook']::text[]
  );

  select o.status
  into v_order_status
  from public.hk_daily_order_lines l
  join public.hk_daily_orders o
    on o.id = l.daily_order_id
   and o.kitchen_id = l.kitchen_id
  where l.id = p_line_id
    and l.kitchen_id = p_kitchen_id
  for update of l, o;

  if not found then
    raise exception 'Daily order line not found'
      using errcode = 'P0002';
  end if;

  if v_order_status <> 'draft' then
    raise exception 'Daily order is not draft'
      using errcode = '55000';
  end if;

  delete from public.hk_daily_order_lines
  where id = p_line_id
    and kitchen_id = p_kitchen_id;
end;
$hk_delete_daily_order_line$;

create or replace function public.hk_submit_daily_order(
  p_kitchen_id uuid,
  p_daily_order_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $hk_submit_daily_order$
declare
  v_order_status text;
begin
  perform public.fc3_assert_role(
    p_kitchen_id,
    array['chef', 'cook']::text[]
  );

  select o.status
  into v_order_status
  from public.hk_daily_orders o
  where o.id = p_daily_order_id
    and o.kitchen_id = p_kitchen_id
  for update;

  if not found then
    raise exception 'Daily order not found'
      using errcode = 'P0002';
  end if;

  if v_order_status <> 'draft' then
    raise exception 'Daily order is not draft'
      using errcode = '55000';
  end if;

  if not exists (
    select 1
    from public.hk_daily_order_lines l
    where l.daily_order_id = p_daily_order_id
      and l.kitchen_id = p_kitchen_id
      and l.status <> 'cancelled'
  ) then
    raise exception 'Daily order has no lines'
      using errcode = '55000';
  end if;

  update public.hk_daily_orders
  set
    status = 'submitted',
    submitted_at = now(),
    submitted_by = auth.uid(),
    updated_at = now(),
    updated_by = auth.uid()
  where id = p_daily_order_id
    and kitchen_id = p_kitchen_id;
end;
$hk_submit_daily_order$;

create or replace function public.hk_set_daily_order_line_status(
  p_kitchen_id uuid,
  p_line_id uuid,
  p_status text
)
returns void
language plpgsql
security definer
set search_path = ''
as $hk_set_daily_order_line_status$
declare
  v_order_id uuid;
  v_order_status text;
  v_status text;
  v_total integer;
  v_open integer;
  v_progress integer;
  v_terminal integer;
  v_new_order_status text;
begin
  perform public.fc3_assert_role(
    p_kitchen_id,
    array['chef', 'purchasing']::text[]
  );

  v_status := lower(btrim(coalesce(p_status, '')));
  if v_status not in (
    'pending',
    'ordered',
    'received',
    'unavailable'
  ) then
    raise exception 'Invalid line status'
      using errcode = '22023';
  end if;

  select l.daily_order_id, o.status
  into v_order_id, v_order_status
  from public.hk_daily_order_lines l
  join public.hk_daily_orders o
    on o.id = l.daily_order_id
   and o.kitchen_id = l.kitchen_id
  where l.id = p_line_id
    and l.kitchen_id = p_kitchen_id
  for update of l, o;

  if not found then
    raise exception 'Daily order line not found'
      using errcode = 'P0002';
  end if;

  if v_order_status not in ('submitted', 'ordered') then
    raise exception 'Daily order is not submitted'
      using errcode = '55000';
  end if;

  update public.hk_daily_order_lines
  set
    status = v_status,
    updated_at = now(),
    updated_by = auth.uid()
  where id = p_line_id
    and kitchen_id = p_kitchen_id;

  select
    count(*)::integer,
    count(*) filter (
      where status in ('pending', 'ordered')
    )::integer,
    count(*) filter (
      where status in ('ordered', 'received', 'unavailable')
    )::integer,
    count(*) filter (
      where status in ('received', 'unavailable')
    )::integer
  into v_total, v_open, v_progress, v_terminal
  from public.hk_daily_order_lines
  where daily_order_id = v_order_id
    and kitchen_id = p_kitchen_id
    and status <> 'cancelled';

  if v_total > 0 and v_open = 0 and v_terminal = v_total then
    v_new_order_status := 'completed';
  elsif v_progress > 0 then
    v_new_order_status := 'ordered';
  else
    v_new_order_status := 'submitted';
  end if;

  update public.hk_daily_orders
  set
    status = v_new_order_status,
    updated_at = now(),
    updated_by = auth.uid()
  where id = v_order_id
    and kitchen_id = p_kitchen_id;
end;
$hk_set_daily_order_line_status$;

create or replace function public.hk_reopen_daily_order(
  p_kitchen_id uuid,
  p_daily_order_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $hk_reopen_daily_order$
declare
  v_order_status text;
begin
  perform public.fc3_assert_role(
    p_kitchen_id,
    array['chef']::text[]
  );

  select o.status
  into v_order_status
  from public.hk_daily_orders o
  where o.id = p_daily_order_id
    and o.kitchen_id = p_kitchen_id
  for update;

  if not found then
    raise exception 'Daily order not found'
      using errcode = 'P0002';
  end if;

  if v_order_status <> 'submitted'
     or exists (
       select 1
       from public.hk_daily_order_lines l
       where l.daily_order_id = p_daily_order_id
         and l.kitchen_id = p_kitchen_id
         and l.status in ('ordered', 'received', 'unavailable')
     ) then
    raise exception 'Daily order cannot be reopened'
      using errcode = '55000';
  end if;

  update public.hk_daily_orders
  set
    status = 'draft',
    submitted_at = null,
    submitted_by = null,
    updated_at = now(),
    updated_by = auth.uid()
  where id = p_daily_order_id
    and kitchen_id = p_kitchen_id;
end;
$hk_reopen_daily_order$;

create or replace function public.hk_cancel_daily_order(
  p_kitchen_id uuid,
  p_daily_order_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $hk_cancel_daily_order$
declare
  v_order_status text;
begin
  perform public.fc3_assert_role(
    p_kitchen_id,
    array['chef']::text[]
  );

  select o.status
  into v_order_status
  from public.hk_daily_orders o
  where o.id = p_daily_order_id
    and o.kitchen_id = p_kitchen_id
  for update;

  if not found then
    raise exception 'Daily order not found'
      using errcode = 'P0002';
  end if;

  if v_order_status in ('completed', 'cancelled') then
    raise exception 'Daily order cannot be cancelled'
      using errcode = '55000';
  end if;

  update public.hk_daily_orders
  set
    status = 'cancelled',
    cancelled_at = now(),
    cancelled_by = auth.uid(),
    updated_at = now(),
    updated_by = auth.uid()
  where id = p_daily_order_id
    and kitchen_id = p_kitchen_id;
end;
$hk_cancel_daily_order$;

revoke all on function public.hk_touch_updated_at()
  from public, anon, authenticated;
revoke all on function public.hk_create_daily_order(uuid, date, text)
  from public, anon;
revoke all on function public.hk_add_daily_order_line(
  uuid, uuid, uuid, uuid, text, text, text,
  numeric, text, text, integer
) from public, anon;
revoke all on function public.hk_update_daily_order_line(
  uuid, uuid, numeric, text, text, integer
) from public, anon;
revoke all on function public.hk_delete_daily_order_line(uuid, uuid)
  from public, anon;
revoke all on function public.hk_submit_daily_order(uuid, uuid)
  from public, anon;
revoke all on function public.hk_set_daily_order_line_status(
  uuid, uuid, text
) from public, anon;
revoke all on function public.hk_reopen_daily_order(uuid, uuid)
  from public, anon;
revoke all on function public.hk_cancel_daily_order(uuid, uuid)
  from public, anon;

grant execute on function public.hk_create_daily_order(
  uuid, date, text
) to authenticated, service_role;
grant execute on function public.hk_add_daily_order_line(
  uuid, uuid, uuid, uuid, text, text, text,
  numeric, text, text, integer
) to authenticated, service_role;
grant execute on function public.hk_update_daily_order_line(
  uuid, uuid, numeric, text, text, integer
) to authenticated, service_role;
grant execute on function public.hk_delete_daily_order_line(uuid, uuid)
  to authenticated, service_role;
grant execute on function public.hk_submit_daily_order(uuid, uuid)
  to authenticated, service_role;
grant execute on function public.hk_set_daily_order_line_status(
  uuid, uuid, text
) to authenticated, service_role;
grant execute on function public.hk_reopen_daily_order(uuid, uuid)
  to authenticated, service_role;
grant execute on function public.hk_cancel_daily_order(uuid, uuid)
  to authenticated, service_role;

commit;
