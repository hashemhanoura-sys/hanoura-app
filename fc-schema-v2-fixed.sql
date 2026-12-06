-- Hanoura Food Cost v2.2 (corrected staging migration)
-- IMPORTANT: Run on a NEW Supabase STAGING project only after the base app schema exists.
-- Additive: creates fc_* objects only. Does not alter existing app tables or existing functions.
-- Requires public.kitchens(id uuid, active boolean) and public.members(user_id uuid, kitchen_id uuid, role text).
-- Review and test this file before any production deployment.

begin;

-- ---------------------------------------------------------------------------
-- Tenant authorization helper
-- ---------------------------------------------------------------------------
create or replace function public.fc_role(p_kitchen_id uuid)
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
    and m.role <> 'none'
  limit 1
$$;

revoke all on function public.fc_role(uuid) from public, anon;
grant execute on function public.fc_role(uuid) to authenticated;

-- Serialize retries for the same kitchen/request across concurrent sessions.
create function public.fc_lock_request(p_kitchen_id uuid, p_request_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_kitchen_id is null or p_request_id is null then
    raise exception 'kitchen_id and request_id are required';
  end if;
  perform pg_advisory_xact_lock(
    hashtextextended(p_kitchen_id::text || ':' || p_request_id::text, 0)
  );
end
$$;

-- ---------------------------------------------------------------------------
-- Core tables. Composite unique keys/FKs prevent cross-kitchen references.
-- ---------------------------------------------------------------------------
create table public.fc_items (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null references public.kitchens(id),
  name text not null,
  category text,
  base_unit text not null check (base_unit in ('g','ml','pc')),
  density_g_per_ml numeric(12,6) check (density_g_per_ml is null or density_g_per_ml > 0),
  yield_pct numeric(7,4) not null default 100 check (yield_pct > 0 and yield_pct <= 100),
  on_hand numeric(24,10) not null default 0 check (on_hand >= 0),
  avg_cost numeric(24,10) not null default 0 check (avg_cost >= 0),
  last_cost numeric(24,10) not null default 0 check (last_cost >= 0),
  unique (kitchen_id, name),
  unique (kitchen_id, id)
);

create table public.fc_recipes (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null references public.kitchens(id),
  name text not null,
  category text,
  image_url text,
  portions numeric(12,4) not null default 1 check (portions > 0),
  batch_yield_qty numeric(24,10) check (batch_yield_qty is null or batch_yield_qty > 0),
  batch_yield_unit text,
  is_sub boolean not null default false,
  cooked_yield_pct numeric(7,4) not null default 100 check (cooked_yield_pct > 0 and cooked_yield_pct <= 100),
  unique (kitchen_id, name),
  unique (kitchen_id, id)
);

create table public.fc_purchases (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null references public.kitchens(id),
  item_id uuid not null,
  supplier text,
  purchased_on date not null default current_date,
  qty numeric(24,10) not null check (qty > 0),
  unit text not null,
  price numeric(24,8) not null check (price >= 0),
  discount numeric(24,8) not null default 0 check (discount >= 0),
  extra_cost numeric(24,8) not null default 0 check (extra_cost >= 0),
  nonrec_tax numeric(24,8) not null default 0 check (nonrec_tax >= 0),
  currency text not null default 'MYR',
  fx_rate numeric(18,8) not null default 1 check (fx_rate > 0),
  net_cost numeric(24,10) not null check (net_cost >= 0),
  unit_cost_base numeric(24,10) not null check (unit_cost_base >= 0),
  request_id uuid not null,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (kitchen_id, request_id),
  foreign key (kitchen_id, item_id) references public.fc_items(kitchen_id, id)
);

create table public.fc_movements (
  id bigserial primary key,
  kitchen_id uuid not null references public.kitchens(id),
  item_id uuid not null,
  kind text not null check (kind in ('opening','purchase','transfer_in','transfer_out','production','waste','adjustment','return')),
  qty_base numeric(24,10) not null,
  unit_cost numeric(24,10) not null check (unit_cost >= 0),
  value numeric(24,10) not null,
  reason text,
  note text,
  request_id uuid not null,
  period_on date not null default current_date,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (kitchen_id, request_id, item_id, kind),
  foreign key (kitchen_id, item_id) references public.fc_items(kitchen_id, id)
);

create table public.fc_price_history (
  id bigserial primary key,
  kitchen_id uuid not null references public.kitchens(id),
  item_id uuid not null,
  avg_cost numeric(24,10) not null check (avg_cost >= 0),
  last_cost numeric(24,10) not null check (last_cost >= 0),
  source text,
  at timestamptz not null default now(),
  foreign key (kitchen_id, item_id) references public.fc_items(kitchen_id, id)
);

create table public.fc_recipe_prices (
  recipe_id uuid primary key,
  kitchen_id uuid not null references public.kitchens(id),
  sell_price numeric(24,8) check (sell_price is null or sell_price > 0),
  target_pct numeric(7,4) not null default 30 check (target_pct > 0 and target_pct < 100),
  foreign key (kitchen_id, recipe_id) references public.fc_recipes(kitchen_id, id) on delete cascade
);

create table public.fc_recipe_lines (
  id uuid primary key default gen_random_uuid(),
  recipe_id uuid not null,
  kitchen_id uuid not null references public.kitchens(id),
  item_id uuid,
  sub_recipe_id uuid,
  qty_base numeric(24,10) not null check (qty_base > 0),
  check ((item_id is null) <> (sub_recipe_id is null)),
  foreign key (kitchen_id, recipe_id) references public.fc_recipes(kitchen_id, id) on delete cascade,
  foreign key (kitchen_id, item_id) references public.fc_items(kitchen_id, id),
  foreign key (kitchen_id, sub_recipe_id) references public.fc_recipes(kitchen_id, id)
);

create table public.fc_sales (
  id bigserial primary key,
  kitchen_id uuid not null references public.kitchens(id),
  recipe_id uuid not null,
  sold_on date not null default current_date,
  qty numeric(18,4) not null check (qty > 0),
  net_price numeric(24,8) not null check (net_price >= 0),
  cost_per_portion numeric(24,10) not null check (cost_per_portion >= 0),
  request_id uuid not null,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (kitchen_id, request_id, recipe_id),
  foreign key (kitchen_id, recipe_id) references public.fc_recipes(kitchen_id, id)
);

create table public.fc_periods (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null references public.kitchens(id),
  starts_on date not null,
  ends_on date not null check (ends_on >= starts_on),
  closed_at timestamptz,
  closed_by uuid,
  unique (kitchen_id, starts_on),
  unique (kitchen_id, id)
);

create table public.fc_period_inventory (
  period_id uuid not null,
  kitchen_id uuid not null,
  item_id uuid not null,
  qty numeric(24,10) not null,
  inventory_value numeric(24,10) not null,
  avg_cost numeric(24,10) not null,
  primary key (period_id, item_id),
  foreign key (kitchen_id, period_id) references public.fc_periods(kitchen_id, id),
  foreign key (kitchen_id, item_id) references public.fc_items(kitchen_id, id)
);

create table public.fc_period_recipes (
  period_id uuid not null,
  kitchen_id uuid not null,
  recipe_id uuid not null,
  recipe_name text not null,
  cost_per_portion numeric(24,10) not null,
  sell_price numeric(24,8),
  primary key (period_id, recipe_id),
  foreign key (kitchen_id, period_id) references public.fc_periods(kitchen_id, id),
  foreign key (kitchen_id, recipe_id) references public.fc_recipes(kitchen_id, id)
);

create index fc_movements_kitchen_date_idx on public.fc_movements(kitchen_id, period_on);
create index fc_sales_kitchen_date_idx on public.fc_sales(kitchen_id, sold_on);
create index fc_recipe_lines_recipe_idx on public.fc_recipe_lines(kitchen_id, recipe_id);

-- ---------------------------------------------------------------------------
-- Validation helpers and immutable ledger / closed-period protection
-- ---------------------------------------------------------------------------
create function public.fc_base_qty(p_qty numeric, p_unit text, p_base text, p_density numeric)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
declare
  w numeric;
  v numeric;
begin
  if p_qty is null or p_qty <= 0 then raise exception 'quantity must be positive'; end if;
  w := case p_unit when 'mg' then 0.001 when 'g' then 1 when 'kg' then 1000 end;
  v := case p_unit when 'ml' then 1 when 'l' then 1000 end;
  if w is not null then
    if p_base = 'g' then return p_qty * w;
    elsif p_base = 'ml' then
      if p_density is null then raise exception 'density required'; end if;
      return p_qty * w / p_density;
    end if;
  elsif v is not null then
    if p_base = 'ml' then return p_qty * v;
    elsif p_base = 'g' then
      if p_density is null then raise exception 'density required'; end if;
      return p_qty * v * p_density;
    end if;
  elsif p_unit in ('piece','pc','pack','carton','bottle','box') and p_base = 'pc' then
    return p_qty;
  end if;
  raise exception 'invalid unit conversion % -> %', p_unit, p_base;
end
$$;

create function public.fc_block_closed()
returns trigger language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from public.fc_periods p
    where p.kitchen_id = new.kitchen_id
      and p.closed_at is not null
      and new.period_on between p.starts_on and p.ends_on
  ) then raise exception 'financial period is closed'; end if;
  return new;
end
$$;

create trigger fc_mv_closed before insert on public.fc_movements
for each row execute function public.fc_block_closed();

create function public.fc_sales_block_closed()
returns trigger language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from public.fc_periods p
    where p.kitchen_id = new.kitchen_id
      and p.closed_at is not null
      and new.sold_on between p.starts_on and p.ends_on
  ) then raise exception 'financial period is closed'; end if;
  return new;
end
$$;

create trigger fc_sales_closed before insert on public.fc_sales
for each row execute function public.fc_sales_block_closed();

create function public.fc_immutable()
returns trigger language plpgsql
set search_path = ''
as $$
begin
  raise exception 'ledger rows are immutable; post a reversing movement';
end
$$;

create trigger fc_mv_immutable before update or delete on public.fc_movements
for each row execute function public.fc_immutable();

-- ---------------------------------------------------------------------------
-- Recipe costing. Public entry point checks membership; recursive calls detect cycles.
-- ---------------------------------------------------------------------------
create function public.fc_recipe_cost_inner(p_recipe_id uuid, p_kitchen_id uuid, p_path uuid[] default '{}')
returns numeric
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  total_cost numeric := 0;
  ln record;
  sub_recipe public.fc_recipes%rowtype;
  item_cost numeric;
begin
  if p_recipe_id = any(p_path) then raise exception 'sub-recipe cycle detected'; end if;
  if cardinality(p_path) >= 12 then raise exception 'sub-recipe depth limit exceeded'; end if;

  for ln in
    select * from public.fc_recipe_lines
    where kitchen_id = p_kitchen_id and recipe_id = p_recipe_id
  loop
    if ln.item_id is not null then
      select i.avg_cost / (i.yield_pct / 100.0)
      into item_cost
      from public.fc_items i
      where i.kitchen_id = p_kitchen_id and i.id = ln.item_id;
      if item_cost is null then raise exception 'ingredient not found'; end if;
      total_cost := total_cost + ln.qty_base * item_cost;
    else
      select * into sub_recipe
      from public.fc_recipes
      where kitchen_id = p_kitchen_id and id = ln.sub_recipe_id;
      if not found or sub_recipe.batch_yield_qty is null or sub_recipe.batch_yield_qty <= 0 then
        raise exception 'sub-recipe or batch yield not found';
      end if;
      total_cost := total_cost
        + ln.qty_base * (
            public.fc_recipe_cost_inner(sub_recipe.id, p_kitchen_id, p_path || p_recipe_id)
            / sub_recipe.batch_yield_qty
          );
    end if;
  end loop;
  return total_cost;
end
$$;

create function public.fc_recipe_cost(p_recipe_id uuid)
returns numeric
language plpgsql
stable
security definer
set search_path = ''
as $$
declare k uuid;
begin
  select kitchen_id into k from public.fc_recipes where id = p_recipe_id;
  if k is null or public.fc_role(k) not in ('chef','store') then
    raise exception 'not allowed';
  end if;
  return public.fc_recipe_cost_inner(p_recipe_id, k, '{}');
end
$$;

-- ---------------------------------------------------------------------------
-- Purchase posting: WAC, ledger, price history, period date checked by trigger.
-- ---------------------------------------------------------------------------
create function public.fc_post_purchase(
  p_kitchen_id uuid, p_item_id uuid, p_qty numeric, p_unit text, p_price numeric,
  p_discount numeric, p_extra_cost numeric, p_tax numeric, p_supplier text,
  p_on_date date, p_currency text, p_fx numeric, p_request_id uuid
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  it public.fc_items%rowtype;
  base_qty numeric;
  net numeric;
  unit_cost numeric;
  new_avg numeric;
  purchase_id uuid;
begin
  if public.fc_role(p_kitchen_id) not in ('chef','store') then raise exception 'not allowed'; end if;
  perform public.fc_lock_request(p_kitchen_id, p_request_id);
  select id into purchase_id from public.fc_purchases
  where kitchen_id = p_kitchen_id and request_id = p_request_id;
  if found then return purchase_id; end if;

  select * into it from public.fc_items
  where kitchen_id = p_kitchen_id and id = p_item_id for update;
  if not found then raise exception 'item not found'; end if;

  if p_price is null or p_price < 0 or coalesce(p_discount,0) < 0
     or coalesce(p_extra_cost,0) < 0 or coalesce(p_tax,0) < 0
     or coalesce(p_fx,1) <= 0 then raise exception 'invalid purchase values'; end if;

  base_qty := public.fc_base_qty(p_qty, p_unit, it.base_unit, it.density_g_per_ml);
  net := (p_price - coalesce(p_discount,0) + coalesce(p_extra_cost,0) + coalesce(p_tax,0)) * coalesce(p_fx,1);
  if net < 0 then raise exception 'discount exceeds purchase price plus costs'; end if;
  unit_cost := net / base_qty;
  new_avg := case when it.on_hand + base_qty = 0 then 0
    else (it.on_hand * it.avg_cost + net) / (it.on_hand + base_qty) end;

  insert into public.fc_purchases(
    kitchen_id,item_id,supplier,purchased_on,qty,unit,price,discount,extra_cost,
    nonrec_tax,currency,fx_rate,net_cost,unit_cost_base,request_id
  ) values (
    p_kitchen_id,p_item_id,p_supplier,coalesce(p_on_date,current_date),p_qty,p_unit,p_price,
    coalesce(p_discount,0),coalesce(p_extra_cost,0),coalesce(p_tax,0),
    coalesce(p_currency,'MYR'),coalesce(p_fx,1),net,unit_cost,p_request_id
  ) returning id into purchase_id;

  insert into public.fc_movements(
    kitchen_id,item_id,kind,qty_base,unit_cost,value,request_id,period_on
  ) values (
    p_kitchen_id,p_item_id,'purchase',base_qty,unit_cost,net,p_request_id,coalesce(p_on_date,current_date)
  );

  update public.fc_items
  set on_hand = on_hand + base_qty, avg_cost = new_avg, last_cost = unit_cost
  where kitchen_id = p_kitchen_id and id = p_item_id;

  insert into public.fc_price_history(kitchen_id,item_id,avg_cost,last_cost,source)
  values(p_kitchen_id,p_item_id,new_avg,unit_cost,'purchase');
  return purchase_id;
end
$$;

-- ---------------------------------------------------------------------------
-- Production posting. Recipe and every expanded ingredient are tenant-scoped.
-- ---------------------------------------------------------------------------
create function public.fc_post_production(
  p_kitchen_id uuid, p_recipe_id uuid, p_batches numeric,
  p_request_id uuid
) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  ingredient record;
  needed numeric;
  count_rows integer := 0;
  recipe_kitchen uuid;
begin
  if public.fc_role(p_kitchen_id) not in ('chef','cook') then raise exception 'not allowed'; end if;
  if p_batches is null or p_batches <= 0 then raise exception 'batches must be positive'; end if;
  perform public.fc_lock_request(p_kitchen_id, p_request_id);

  select kitchen_id into recipe_kitchen from public.fc_recipes where id = p_recipe_id;
  if recipe_kitchen is distinct from p_kitchen_id then raise exception 'recipe not found'; end if;
  if exists (
    select 1
    from public.fc_recipe_lines l
    join public.fc_recipes sr
      on sr.kitchen_id = p_kitchen_id and sr.id = l.sub_recipe_id
    where l.kitchen_id = p_kitchen_id and l.recipe_id = p_recipe_id
      and l.sub_recipe_id is not null
      and (sr.batch_yield_qty is null or sr.batch_yield_qty <= 0)
  ) then raise exception 'sub-recipe batch yield is required'; end if;

  if exists (
    select 1 from public.fc_movements
    where kitchen_id = p_kitchen_id and request_id = p_request_id and kind = 'production'
  ) then return 0; end if;

  -- Expand nested recipes. A path check rejects cycles rather than silently truncating them.
  if exists (
    with recursive walk(recipe_id, path, depth) as (
      select p_recipe_id, array[p_recipe_id], 0
      union all
      select l.sub_recipe_id, w.path || l.sub_recipe_id, w.depth + 1
      from walk w
      join public.fc_recipe_lines l
        on l.kitchen_id = p_kitchen_id and l.recipe_id = w.recipe_id
      where l.sub_recipe_id is not null and w.depth < 12
        and not l.sub_recipe_id = any(w.path)
    )
    select 1 from walk w
    join public.fc_recipe_lines l
      on l.kitchen_id = p_kitchen_id and l.recipe_id = w.recipe_id
    where l.sub_recipe_id = any(w.path)
  ) then raise exception 'sub-recipe cycle detected'; end if;

  for ingredient in
    with recursive expanded(item_id, sub_recipe_id, qty, path, depth) as (
      select l.item_id, l.sub_recipe_id, l.qty_base * p_batches,
             array[p_recipe_id], 0
      from public.fc_recipe_lines l
      where l.kitchen_id = p_kitchen_id and l.recipe_id = p_recipe_id
      union all
      select l.item_id, l.sub_recipe_id,
             l.qty_base * (e.qty / s.batch_yield_qty),
             e.path || s.id, e.depth + 1
      from expanded e
      join public.fc_recipes s
        on s.kitchen_id = p_kitchen_id and s.id = e.sub_recipe_id
      join public.fc_recipe_lines l
        on l.kitchen_id = p_kitchen_id and l.recipe_id = s.id
      where e.sub_recipe_id is not null and e.depth < 12
        and s.batch_yield_qty is not null and s.batch_yield_qty > 0
        and not s.id = any(e.path)
    )
    select item_id, sum(qty) as qty
    from expanded where item_id is not null
    group by item_id order by item_id
  loop
    select ingredient.qty / (i.yield_pct / 100.0)
    into needed
    from public.fc_items i
    where i.kitchen_id = p_kitchen_id and i.id = ingredient.item_id
    for update;
    if needed is null then raise exception 'ingredient not found'; end if;

    if (select on_hand from public.fc_items
        where kitchen_id = p_kitchen_id and id = ingredient.item_id) < needed
    then raise exception 'insufficient stock for item %', ingredient.item_id; end if;

    insert into public.fc_movements(
      kitchen_id,item_id,kind,qty_base,unit_cost,value,request_id,reason,period_on
    )
    select p_kitchen_id,id,'production',-needed,avg_cost,-needed*avg_cost,
           p_request_id,'recipe ' || p_recipe_id::text,current_date
    from public.fc_items
    where kitchen_id = p_kitchen_id and id = ingredient.item_id;

    update public.fc_items set on_hand = on_hand - needed
    where kitchen_id = p_kitchen_id and id = ingredient.item_id;
    count_rows := count_rows + 1;
  end loop;
  return count_rows;
end
$$;

create function public.fc_post_waste(
  p_kitchen_id uuid, p_item_id uuid, p_qty numeric, p_unit text,
  p_reason text, p_note text, p_request_id uuid
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare it public.fc_items%rowtype; base_qty numeric;
begin
  if public.fc_role(p_kitchen_id) not in ('chef','store','cook') then raise exception 'not allowed'; end if;
  if p_reason not in ('Expired','Overproduction','Preparation Waste','Cooking Waste','Spoilage','Staff Meal','Other') then
    raise exception 'invalid reason';
  end if;
  perform public.fc_lock_request(p_kitchen_id, p_request_id);
  if exists(select 1 from public.fc_movements
    where kitchen_id=p_kitchen_id and request_id=p_request_id and kind='waste') then return; end if;

  select * into it from public.fc_items
  where kitchen_id=p_kitchen_id and id=p_item_id for update;
  if not found then raise exception 'item not found'; end if;
  base_qty := public.fc_base_qty(p_qty,p_unit,it.base_unit,it.density_g_per_ml);
  insert into public.fc_movements(kitchen_id,item_id,kind,qty_base,unit_cost,value,reason,note,request_id,period_on)
  values(p_kitchen_id,p_item_id,'waste',-base_qty,it.avg_cost,-base_qty*it.avg_cost,p_reason,p_note,p_request_id,current_date);
  update public.fc_items set on_hand=on_hand-base_qty
  where kitchen_id=p_kitchen_id and id=p_item_id;
end
$$;

create function public.fc_post_count(
  p_kitchen_id uuid, p_item_id uuid, p_counted numeric, p_unit text, p_request_id uuid
) returns numeric
language plpgsql
security definer
set search_path = ''
as $$
declare it public.fc_items%rowtype; base_qty numeric; delta numeric;
begin
  if public.fc_role(p_kitchen_id) not in ('chef','store') then raise exception 'not allowed'; end if;
  if p_counted is null or p_counted < 0 then raise exception 'counted quantity must be non-negative'; end if;
  perform public.fc_lock_request(p_kitchen_id,p_request_id);
  select * into it from public.fc_items
  where kitchen_id=p_kitchen_id and id=p_item_id for update;
  if not found then raise exception 'item not found'; end if;

  if exists(select 1 from public.fc_movements
    where kitchen_id=p_kitchen_id and request_id=p_request_id and item_id=p_item_id and kind='adjustment') then
    return 0;
  end if;
  base_qty := case when p_counted=0 then 0
    else public.fc_base_qty(p_counted,p_unit,it.base_unit,it.density_g_per_ml) end;
  delta := base_qty-it.on_hand;
  if delta <> 0 then
    insert into public.fc_movements(kitchen_id,item_id,kind,qty_base,unit_cost,value,reason,request_id,period_on)
    values(p_kitchen_id,p_item_id,'adjustment',delta,it.avg_cost,delta*it.avg_cost,'stocktake',p_request_id,current_date);
    update public.fc_items set on_hand=base_qty
    where kitchen_id=p_kitchen_id and id=p_item_id;
  end if;
  return delta;
end
$$;

-- Sales posting stores the recipe cost at sale time, so historical theoretical cost is stable.
create function public.fc_post_sale(
  p_kitchen_id uuid, p_recipe_id uuid, p_sold_on date,
  p_qty numeric, p_net_price numeric, p_request_id uuid
) returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  portions numeric;
  cost_portion numeric;
  sale_id bigint;
begin
  if public.fc_role(p_kitchen_id) not in ('chef','store') then raise exception 'not allowed'; end if;
  if p_qty is null or p_qty <= 0 or p_net_price is null or p_net_price < 0 then
    raise exception 'invalid sale values';
  end if;
  perform public.fc_lock_request(p_kitchen_id,p_request_id);
  select id into sale_id from public.fc_sales
  where kitchen_id=p_kitchen_id and request_id=p_request_id and recipe_id=p_recipe_id;
  if found then return sale_id; end if;

  select r.portions into portions from public.fc_recipes r
  where r.kitchen_id=p_kitchen_id and r.id=p_recipe_id;
  if not found then raise exception 'recipe not found'; end if;
  cost_portion := public.fc_recipe_cost_inner(p_recipe_id,p_kitchen_id,'{}')/portions;
  insert into public.fc_sales(kitchen_id,recipe_id,sold_on,qty,net_price,cost_per_portion,request_id)
  values(p_kitchen_id,p_recipe_id,coalesce(p_sold_on,current_date),p_qty,p_net_price,cost_portion,p_request_id)
  returning id into sale_id;
  return sale_id;
end
$$;

-- Close only non-overlapping periods. Snapshot inventory and recipe costs at close time.
create function public.fc_close_period(p_kitchen_id uuid, p_start date, p_end date)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare period_id uuid; r record;
begin
  if public.fc_role(p_kitchen_id) <> 'chef' then raise exception 'not allowed'; end if;
  if p_start is null or p_end is null or p_end < p_start then raise exception 'invalid period dates'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_kitchen_id::text || ':period-close',0));
  if exists (
    select 1 from public.fc_periods p
    where p.kitchen_id=p_kitchen_id
      and daterange(p.starts_on,p.ends_on,'[]') && daterange(p_start,p_end,'[]')
  ) then raise exception 'overlapping period'; end if;

  insert into public.fc_periods(kitchen_id,starts_on,ends_on)
  values(p_kitchen_id,p_start,p_end) returning id into period_id;

  insert into public.fc_period_inventory(period_id,kitchen_id,item_id,qty,inventory_value,avg_cost)
  select period_id,p_kitchen_id,i.id,
    coalesce(m.qty,0),
    coalesce(m.val,0),
    case when coalesce(m.qty,0)=0 then 0 else coalesce(m.val,0)/m.qty end
  from public.fc_items i
  left join (
    select item_id,sum(qty_base) qty,sum(value) val
    from public.fc_movements
    where kitchen_id=p_kitchen_id and period_on<=p_end
    group by item_id
  ) m on m.item_id=i.id
  where i.kitchen_id=p_kitchen_id;

  for r in
    select id,name,portions from public.fc_recipes
    where kitchen_id=p_kitchen_id and not is_sub
  loop
    insert into public.fc_period_recipes(period_id,kitchen_id,recipe_id,recipe_name,cost_per_portion,sell_price)
    select period_id,p_kitchen_id,r.id,r.name,
      public.fc_recipe_cost_inner(r.id,p_kitchen_id,'{}')/r.portions,
      rp.sell_price
    from (select 1) x
    left join public.fc_recipe_prices rp on rp.kitchen_id=p_kitchen_id and rp.recipe_id=r.id;
  end loop;

  update public.fc_periods set closed_at=now(),closed_by=auth.uid()
  where id=period_id and kitchen_id=p_kitchen_id;
  return period_id;
end
$$;

create function public.fc_actual_vs_theoretical(
  p_kitchen_id uuid, p_start date, p_end date
) returns table(
  opening numeric,purchases numeric,transfers_in numeric,transfers_out numeric,
  closing numeric,actual numeric,theoretical numeric,variance numeric,net_sales numeric
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if public.fc_role(p_kitchen_id) <> 'chef' then raise exception 'not allowed'; end if;
  if p_end < p_start then raise exception 'invalid period dates'; end if;

  return query
  with movement_totals as (
    select
      coalesce(sum(value) filter(where period_on < p_start),0) as opening_value,
      coalesce(sum(value) filter(where period_on <= p_end),0) as closing_value,
      coalesce(sum(value) filter(where kind='purchase' and period_on between p_start and p_end),0) as purchase_value,
      coalesce(sum(value) filter(where kind='transfer_in' and period_on between p_start and p_end),0) as transfer_in_value,
      coalesce(-sum(value) filter(where kind='transfer_out' and period_on between p_start and p_end),0) as transfer_out_value
    from public.fc_movements where kitchen_id=p_kitchen_id
  ),
  sales_totals as (
    select coalesce(sum(s.qty*s.cost_per_portion),0) as theoretical_cost,
           coalesce(sum(s.qty*s.net_price),0) as sales_value
    from public.fc_sales s
    where s.kitchen_id=p_kitchen_id and s.sold_on between p_start and p_end
  )
  select m.opening_value,m.purchase_value,m.transfer_in_value,m.transfer_out_value,
         m.closing_value,
         m.opening_value+m.purchase_value+m.transfer_in_value-m.transfer_out_value-m.closing_value,
         s.theoretical_cost,
         (m.opening_value+m.purchase_value+m.transfer_in_value-m.transfer_out_value-m.closing_value)-s.theoretical_cost,
         s.sales_value
  from movement_totals m cross join sales_totals s;
end
$$;

-- ---------------------------------------------------------------------------
-- RLS and least-privilege grants. Never revoke privileges on unrelated functions.
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array[
    'fc_items','fc_purchases','fc_movements','fc_price_history','fc_recipes',
    'fc_recipe_prices','fc_recipe_lines','fc_sales','fc_periods',
    'fc_period_inventory','fc_period_recipes'
  ] loop
    execute format('alter table public.%I enable row level security',t);
    execute format('revoke all on table public.%I from anon, authenticated',t);
    execute format('grant select on table public.%I to authenticated',t);
  end loop;
end
$$;

create policy fc_read_recipes on public.fc_recipes for select to authenticated
using (public.fc_role(kitchen_id) is not null);
create policy fc_read_lines on public.fc_recipe_lines for select to authenticated
using (public.fc_role(kitchen_id) is not null);
create policy fc_read_items on public.fc_items for select to authenticated
using (public.fc_role(kitchen_id) in ('chef','store'));
create policy fc_read_purchases on public.fc_purchases for select to authenticated
using (public.fc_role(kitchen_id) in ('chef','store'));
create policy fc_read_movements on public.fc_movements for select to authenticated
using (public.fc_role(kitchen_id) in ('chef','store'));
create policy fc_read_history on public.fc_price_history for select to authenticated
using (public.fc_role(kitchen_id)='chef');
create policy fc_read_prices on public.fc_recipe_prices for select to authenticated
using (public.fc_role(kitchen_id)='chef');
create policy fc_read_sales on public.fc_sales for select to authenticated
using (public.fc_role(kitchen_id)='chef');
create policy fc_read_periods on public.fc_periods for select to authenticated
using (public.fc_role(kitchen_id)='chef');
create policy fc_read_period_inventory on public.fc_period_inventory for select to authenticated
using (public.fc_role(kitchen_id)='chef');
create policy fc_read_period_recipes on public.fc_period_recipes for select to authenticated
using (public.fc_role(kitchen_id)='chef');

-- Item master data only: stock and cost columns are deliberately not insertable/updatable directly.
grant insert (kitchen_id,name,category,base_unit,density_g_per_ml,yield_pct)
  on public.fc_items to authenticated;
grant update (name,category,base_unit,density_g_per_ml,yield_pct)
  on public.fc_items to authenticated;
grant delete on public.fc_items to authenticated;
create policy fc_write_items on public.fc_items for all to authenticated
using (public.fc_role(kitchen_id)='chef')
with check (public.fc_role(kitchen_id)='chef');

grant insert (kitchen_id,name,category,image_url,portions,batch_yield_qty,batch_yield_unit,is_sub,cooked_yield_pct)
  on public.fc_recipes to authenticated;
grant update on public.fc_recipes to authenticated;
grant delete on public.fc_recipes to authenticated;
create policy fc_write_recipes on public.fc_recipes for all to authenticated
using (public.fc_role(kitchen_id)='chef')
with check (public.fc_role(kitchen_id)='chef');

grant insert (kitchen_id,recipe_id,item_id,sub_recipe_id,qty_base)
  on public.fc_recipe_lines to authenticated;
grant update,delete on public.fc_recipe_lines to authenticated;
create policy fc_write_lines on public.fc_recipe_lines for all to authenticated
using (public.fc_role(kitchen_id)='chef')
with check (public.fc_role(kitchen_id)='chef');

grant insert (kitchen_id,recipe_id,sell_price,target_pct)
  on public.fc_recipe_prices to authenticated;
grant update,delete on public.fc_recipe_prices to authenticated;
create policy fc_write_prices on public.fc_recipe_prices for all to authenticated
using (public.fc_role(kitchen_id)='chef')
with check (public.fc_role(kitchen_id)='chef');

-- RPCs only. Tables for purchases, sales, movements, history and periods are not directly writable.
revoke all on function public.fc_lock_request(uuid,uuid) from public, anon, authenticated;
revoke all on function public.fc_base_qty(numeric,text,text,numeric) from public, anon, authenticated;
revoke all on function public.fc_block_closed() from public, anon, authenticated;
revoke all on function public.fc_sales_block_closed() from public, anon, authenticated;
revoke all on function public.fc_immutable() from public, anon, authenticated;
revoke all on function public.fc_recipe_cost_inner(uuid,uuid,uuid[]) from public, anon, authenticated;

revoke all on function public.fc_post_purchase(uuid,uuid,numeric,text,numeric,numeric,numeric,numeric,text,date,text,numeric,uuid) from public, anon;
revoke all on function public.fc_post_production(uuid,uuid,numeric,uuid) from public, anon;
revoke all on function public.fc_post_waste(uuid,uuid,numeric,text,text,text,uuid) from public, anon;
revoke all on function public.fc_post_count(uuid,uuid,numeric,text,uuid) from public, anon;
revoke all on function public.fc_post_sale(uuid,uuid,date,numeric,numeric,uuid) from public, anon;
revoke all on function public.fc_close_period(uuid,date,date) from public, anon;
revoke all on function public.fc_actual_vs_theoretical(uuid,date,date) from public, anon;
revoke all on function public.fc_recipe_cost(uuid) from public, anon;

grant execute on function public.fc_post_purchase(uuid,uuid,numeric,text,numeric,numeric,numeric,numeric,text,date,text,numeric,uuid) to authenticated;
grant execute on function public.fc_post_production(uuid,uuid,numeric,uuid) to authenticated;
grant execute on function public.fc_post_waste(uuid,uuid,numeric,text,text,text,uuid) to authenticated;
grant execute on function public.fc_post_count(uuid,uuid,numeric,text,uuid) to authenticated;
grant execute on function public.fc_post_sale(uuid,uuid,date,numeric,numeric,uuid) to authenticated;
grant execute on function public.fc_close_period(uuid,date,date) to authenticated;
grant execute on function public.fc_actual_vs_theoretical(uuid,date,date) to authenticated;
grant execute on function public.fc_recipe_cost(uuid) to authenticated;

-- Sequence access for read-only serial identifiers is not required by clients:
-- all writes to serial-backed tables happen inside SECURITY DEFINER RPCs.

commit;

-- STAGING acceptance tests still required:
-- 1) Two kitchens: user A cannot read/write kitchen B rows or call B RPCs.
-- 2) Purchase WAC: 10kg @ RM100 then 10kg @ RM140 => RM12/kg (RM0.012/g).
-- 3) Duplicate request_id submitted concurrently posts one operation only.
-- 4) Production, waste and stock count update stock and ledger exactly once.
-- 5) Closed-period purchase/production/waste/count/sale dated inside period is rejected.
-- 6) Recipe cross-kitchen foreign keys are rejected.
-- 7) Sales theoretical cost remains unchanged after later recipe/item price changes.
-- 8) Confirm existing app tables, functions, policies and privileges are unchanged.
