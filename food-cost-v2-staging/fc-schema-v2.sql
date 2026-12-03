-- Hanoura Food Cost v2: relational, multi-tenant, NUMERIC money. UNTESTED: run on a STAGING Supabase project first.
-- Additive only: creates fc_* objects; touches no existing table. Requires tables kitchens, members (role in chef/cook/store/none).
begin;
create or replace function fc_role(k uuid) returns text language sql stable security definer set search_path='' as $$
  select m.role from public.members m join public.kitchens c on c.id=m.kitchen_id
  where m.user_id=auth.uid() and m.kitchen_id=k and c.active and m.role<>'none' $$;

create table fc_items(id uuid primary key default gen_random_uuid(), kitchen_id uuid not null references kitchens,
  name text not null, category text, base_unit text not null check (base_unit in ('g','ml','pc')),
  density_g_per_ml numeric(12,6) check (density_g_per_ml is null or density_g_per_ml>0),
  yield_pct numeric(7,4) not null default 100 check (yield_pct>0 and yield_pct<=100),
  on_hand numeric(24,10) not null default 0, avg_cost numeric(24,10) not null default 0 check (avg_cost>=0),
  last_cost numeric(24,10) not null default 0, unique(kitchen_id,name));
create table fc_purchases(id uuid primary key default gen_random_uuid(), kitchen_id uuid not null references kitchens,
  item_id uuid not null references fc_items, supplier text, purchased_on date not null default current_date,
  qty numeric(24,10) not null check (qty>0), unit text not null, price numeric(24,8) not null check (price>=0),
  discount numeric(24,8) not null default 0 check (discount>=0), extra_cost numeric(24,8) not null default 0 check (extra_cost>=0),
  nonrec_tax numeric(24,8) not null default 0 check (nonrec_tax>=0), currency text not null default 'MYR',
  fx_rate numeric(18,8) not null default 1 check (fx_rate>0), net_cost numeric(24,10) not null,
  unit_cost_base numeric(24,10) not null, request_id uuid not null, created_by uuid default auth.uid(),
  created_at timestamptz not null default now(), unique(kitchen_id,request_id));
create table fc_movements(id bigserial primary key, kitchen_id uuid not null references kitchens, item_id uuid not null references fc_items,
  kind text not null check (kind in ('opening','purchase','transfer_in','transfer_out','production','waste','adjustment','return')),
  qty_base numeric(24,10) not null, unit_cost numeric(24,10) not null, value numeric(24,10) not null,
  reason text, note text, request_id uuid not null, period_on date not null default current_date,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(), unique(kitchen_id,request_id,item_id,kind));
create table fc_price_history(id bigserial primary key, kitchen_id uuid not null references kitchens, item_id uuid not null references fc_items,
  avg_cost numeric(24,10) not null, last_cost numeric(24,10) not null, source text, at timestamptz not null default now());
create table fc_recipes(id uuid primary key default gen_random_uuid(), kitchen_id uuid not null references kitchens, name text not null,
  category text, image_url text, portions numeric(12,4) not null default 1 check (portions>0),
  batch_yield_qty numeric(24,10) check (batch_yield_qty is null or batch_yield_qty>0), batch_yield_unit text,
  is_sub boolean not null default false, cooked_yield_pct numeric(7,4) not null default 100 check (cooked_yield_pct>0 and cooked_yield_pct<=100),
  unique(kitchen_id,name));
create table fc_recipe_prices(recipe_id uuid primary key references fc_recipes on delete cascade, kitchen_id uuid not null references kitchens,
  sell_price numeric(24,8) check (sell_price is null or sell_price>0), target_pct numeric(7,4) not null default 30 check (target_pct>0 and target_pct<100));
create table fc_recipe_lines(id uuid primary key default gen_random_uuid(), recipe_id uuid not null references fc_recipes on delete cascade,
  kitchen_id uuid not null references kitchens, item_id uuid references fc_items, sub_recipe_id uuid references fc_recipes,
  qty_base numeric(24,10) not null check (qty_base>0), check ((item_id is null) <> (sub_recipe_id is null)));
create table fc_sales(id bigserial primary key, kitchen_id uuid not null references kitchens, recipe_id uuid not null references fc_recipes,
  sold_on date not null, qty numeric(18,4) not null check (qty>0), net_price numeric(24,8) not null check (net_price>=0), request_id uuid not null,
  unique(kitchen_id,request_id,recipe_id));
create table fc_periods(id uuid primary key default gen_random_uuid(), kitchen_id uuid not null references kitchens, starts_on date not null,
  ends_on date not null check (ends_on>=starts_on), closed_at timestamptz, closed_by uuid, unique(kitchen_id,starts_on));
create table fc_period_inventory(period_id uuid not null references fc_periods, kitchen_id uuid not null, item_id uuid not null,
  qty numeric(24,10) not null, avg_cost numeric(24,10) not null, primary key(period_id,item_id));
create table fc_period_recipes(period_id uuid not null references fc_periods, kitchen_id uuid not null, recipe_id uuid not null,
  recipe_name text not null, cost_per_portion numeric(24,10), sell_price numeric(24,8), primary key(period_id,recipe_id));

-- unit conversion: weight<->volume only with density; count units only for 'pc'
create function fc_base_qty(q numeric, u text, base text, dens numeric) returns numeric language plpgsql immutable as $$
declare w numeric; v numeric;
begin
 if q<=0 then raise exception 'quantity must be positive'; end if;
 w:=case u when 'mg' then 0.001 when 'g' then 1 when 'kg' then 1000 end;
 v:=case u when 'ml' then 1 when 'l' then 1000 end;
 if w is not null then
   if base='g' then return q*w; elsif base='ml' then if dens is null then raise exception 'density required'; end if; return q*w/dens; end if;
 elsif v is not null then
   if base='ml' then return q*v; elsif base='g' then if dens is null then raise exception 'density required'; end if; return q*v*dens; end if;
 elsif u in ('piece','pc','pack','carton','bottle','box') and base='pc' then return q; end if;
 raise exception 'invalid unit conversion % -> %',u,base; end $$;

create function fc_block_closed() returns trigger language plpgsql as $$
begin
 if exists(select 1 from fc_periods p where p.kitchen_id=new.kitchen_id and p.closed_at is not null and new.period_on between p.starts_on and p.ends_on)
 then raise exception 'financial period is closed'; end if; return new; end $$;
create trigger fc_mv_closed before insert on fc_movements for each row execute function fc_block_closed();
create function fc_immutable() returns trigger language plpgsql as $$ begin raise exception 'ledger rows are immutable; post a reversing movement'; end $$;
create trigger fc_mv_immut before update or delete on fc_movements for each row execute function fc_immutable();

create function fc_post_purchase(k uuid, item uuid, q numeric, u text, price numeric, disc numeric, extra numeric, tax numeric,
  supplier text, on_date date, cur text, fx numeric, req uuid) returns uuid language plpgsql security definer set search_path='public' as $$
declare it fc_items; bq numeric; net numeric; ucost numeric; onh numeric; newavg numeric; pid uuid;
begin
 if fc_role(k) not in ('chef','store') then raise exception 'not allowed'; end if;
 select id into pid from fc_purchases where kitchen_id=k and request_id=req; if found then return pid; end if;
 select * into it from fc_items where id=item and kitchen_id=k for update; if not found then raise exception 'item not found'; end if;
 bq:=fc_base_qty(q,u,it.base_unit,it.density_g_per_ml); net:=(price-coalesce(disc,0)+coalesce(extra,0)+coalesce(tax,0))*coalesce(fx,1);
 if net<0 then raise exception 'negative net cost'; end if; ucost:=net/bq; onh:=greatest(it.on_hand,0);
 newavg:=(onh*it.avg_cost+net)/(onh+bq);
 insert into fc_purchases(kitchen_id,item_id,supplier,purchased_on,qty,unit,price,discount,extra_cost,nonrec_tax,currency,fx_rate,net_cost,unit_cost_base,request_id)
  values(k,item,supplier,coalesce(on_date,current_date),q,u,price,coalesce(disc,0),coalesce(extra,0),coalesce(tax,0),coalesce(cur,'MYR'),coalesce(fx,1),net,ucost,req) returning id into pid;
 insert into fc_movements(kitchen_id,item_id,kind,qty_base,unit_cost,value,request_id,period_on) values(k,item,'purchase',bq,ucost,net,req,coalesce(on_date,current_date));
 update fc_items set on_hand=it.on_hand+bq, avg_cost=newavg, last_cost=ucost where id=item;
 insert into fc_price_history(kitchen_id,item_id,avg_cost,last_cost,source) values(k,item,newavg,ucost,'purchase');
 return pid; end $$;

create function fc_recipe_cost(rid uuid, depth int default 0) returns numeric language plpgsql stable security definer set search_path='public' as $$
declare t numeric:=0; l record; s fc_recipes;
begin
 if depth>5 then raise exception 'sub-recipe cycle'; end if;
 for l in select * from fc_recipe_lines where recipe_id=rid loop
  if l.item_id is not null then t:=t+l.qty_base*(select avg_cost/(yield_pct/100) from fc_items where id=l.item_id);
  else select * into s from fc_recipes where id=l.sub_recipe_id;
       t:=t+l.qty_base*(fc_recipe_cost(s.id,depth+1)/s.batch_yield_qty); end if;
 end loop; return t; end $$;

create function fc_post_production(k uuid, rid uuid, batches numeric, req uuid, allow_negative boolean default false) returns int
language plpgsql security definer set search_path='public' as $$
declare r record; n int:=0; need numeric;
begin
 if fc_role(k) not in ('chef','cook') then raise exception 'not allowed'; end if;
 if batches<=0 then raise exception 'batches must be positive'; end if;
 if exists(select 1 from fc_movements where kitchen_id=k and request_id=req and kind='production') then return 0; end if;
 for r in with recursive ex(item_id,sub_id,qty,depth) as (
    select l.item_id,l.sub_recipe_id,l.qty_base*batches,0 from fc_recipe_lines l where l.recipe_id=rid and l.kitchen_id=k
    union all select l.item_id,l.sub_recipe_id,l.qty_base*(ex.qty/s.batch_yield_qty),ex.depth+1
    from ex join fc_recipes s on s.id=ex.sub_id join fc_recipe_lines l on l.recipe_id=s.id where ex.depth<5)
  select ex.item_id, sum(ex.qty) edible from ex where ex.item_id is not null group by ex.item_id loop
  select r.edible/(yield_pct/100) into need from fc_items where id=r.item_id;
  perform 1 from fc_items where id=r.item_id for update;
  if not allow_negative and (select on_hand from fc_items where id=r.item_id)<need then raise exception 'insufficient stock for item %',r.item_id; end if;
  insert into fc_movements(kitchen_id,item_id,kind,qty_base,unit_cost,value,request_id,reason)
   select k,id,'production',-need,avg_cost,-need*avg_cost,req,'recipe '||rid from fc_items where id=r.item_id;
  update fc_items set on_hand=on_hand-need where id=r.item_id; n:=n+1;
 end loop; return n; end $$;

create function fc_post_waste(k uuid, item uuid, q numeric, u text, reason text, note text, req uuid) returns void
language plpgsql security definer set search_path='public' as $$
declare it fc_items; bq numeric;
begin
 if fc_role(k) is null then raise exception 'not allowed'; end if;
 if reason not in ('Expired','Overproduction','Preparation Waste','Cooking Waste','Spoilage','Staff Meal','Other') then raise exception 'invalid reason'; end if;
 if exists(select 1 from fc_movements where kitchen_id=k and request_id=req and kind='waste') then return; end if;
 select * into it from fc_items where id=item and kitchen_id=k for update; if not found then raise exception 'item not found'; end if;
 bq:=fc_base_qty(q,u,it.base_unit,it.density_g_per_ml);
 insert into fc_movements(kitchen_id,item_id,kind,qty_base,unit_cost,value,reason,note,request_id) values(k,item,'waste',-bq,it.avg_cost,-bq*it.avg_cost,reason,note,req);
 update fc_items set on_hand=on_hand-bq where id=item; end $$;

create function fc_post_count(k uuid, item uuid, counted numeric, unit text, req uuid) returns numeric
language plpgsql security definer set search_path='public' as $$
declare it fc_items; bq numeric; d numeric;
begin
 if fc_role(k) not in ('chef','store') then raise exception 'not allowed'; end if;
 select * into it from fc_items where id=item and kitchen_id=k for update; if not found then raise exception 'item not found'; end if;
 if exists(select 1 from fc_movements where kitchen_id=k and request_id=req and item_id=item and kind='adjustment') then return 0; end if;
 bq:=case when counted=0 then 0 else fc_base_qty(counted,unit,it.base_unit,it.density_g_per_ml) end; d:=bq-it.on_hand;
 if d<>0 then insert into fc_movements(kitchen_id,item_id,kind,qty_base,unit_cost,value,reason,request_id) values(k,item,'adjustment',d,it.avg_cost,d*it.avg_cost,'stocktake',req);
   update fc_items set on_hand=bq where id=item; end if; return d; end $$;

create function fc_close_period(k uuid, s date, e date) returns uuid language plpgsql security definer set search_path='public' as $$
declare pid uuid;
begin
 if fc_role(k)<>'chef' then raise exception 'not allowed'; end if;
 if exists(select 1 from fc_periods where kitchen_id=k and daterange(starts_on,ends_on,'[]') && daterange(s,e,'[]')) then raise exception 'overlapping period'; end if;
 insert into fc_periods(kitchen_id,starts_on,ends_on) values(k,s,e) returning id into pid;
 insert into fc_period_inventory select pid,k,id,on_hand,avg_cost from fc_items where kitchen_id=k;
 insert into fc_period_recipes select pid,k,r.id,r.name,fc_recipe_cost(r.id)/r.portions,p.sell_price from fc_recipes r left join fc_recipe_prices p on p.recipe_id=r.id where r.kitchen_id=k and not r.is_sub;
 update fc_periods set closed_at=now(),closed_by=auth.uid() where id=pid; return pid; end $$;

-- Actual = Opening + Purchases + TransfersIn - TransfersOut - Closing (values from ledger). Theoretical from sales x current recipe cost.
create function fc_actual_vs_theoretical(k uuid, s date, e date) returns table(opening numeric,purchases numeric,transfers_in numeric,transfers_out numeric,closing numeric,actual numeric,theoretical numeric,variance numeric,net_sales numeric)
language plpgsql stable security definer set search_path='public' as $$
begin
 if fc_role(k)<>'chef' then raise exception 'not allowed'; end if;
 return query with m as (select
   coalesce(sum(value) filter (where period_on<s),0) o, coalesce(sum(value) filter (where period_on<=e),0) c,
   coalesce(sum(value) filter (where kind='purchase' and period_on between s and e),0) p,
   coalesce(sum(value) filter (where kind='transfer_in' and period_on between s and e),0) ti,
   coalesce(-sum(value) filter (where kind='transfer_out' and period_on between s and e),0) tx from fc_movements where kitchen_id=k),
  t as (select coalesce(sum(x.qty*(fc_recipe_cost(x.recipe_id)/r.portions)),0) th, coalesce(sum(x.qty*x.net_price),0) ns
        from fc_sales x join fc_recipes r on r.id=x.recipe_id where x.kitchen_id=k and x.sold_on between s and e)
  select m.o,m.p,m.ti,m.tx,m.c,m.o+m.p+m.ti-m.tx-m.c,t.th,(m.o+m.p+m.ti-m.tx-m.c)-t.th,t.ns from m,t;
end $$;

do $$ declare t text; begin
 foreach t in array array['fc_items','fc_purchases','fc_movements','fc_price_history','fc_recipes','fc_recipe_prices','fc_recipe_lines','fc_sales','fc_periods','fc_period_inventory','fc_period_recipes'] loop
  execute format('alter table %I enable row level security',t);
  execute format('revoke all on %I from anon, authenticated',t);
  execute format('grant select on %I to authenticated',t);
 end loop; end $$;
-- reads: recipes/lines visible to every member; costs and ledger to chef/store; prices/periods/sales to chef
create policy r_recipes on fc_recipes for select to authenticated using (fc_role(kitchen_id) is not null);
create policy r_lines on fc_recipe_lines for select to authenticated using (fc_role(kitchen_id) is not null);
create policy r_items on fc_items for select to authenticated using (fc_role(kitchen_id) in ('chef','store'));
create policy r_purch on fc_purchases for select to authenticated using (fc_role(kitchen_id) in ('chef','store'));
create policy r_mov on fc_movements for select to authenticated using (fc_role(kitchen_id) in ('chef','store'));
create policy r_hist on fc_price_history for select to authenticated using (fc_role(kitchen_id)='chef');
create policy r_prices on fc_recipe_prices for select to authenticated using (fc_role(kitchen_id)='chef');
create policy r_sales on fc_sales for select to authenticated using (fc_role(kitchen_id)='chef');
create policy r_per on fc_periods for select to authenticated using (fc_role(kitchen_id)='chef');
create policy r_pinv on fc_period_inventory for select to authenticated using (fc_role(kitchen_id)='chef');
create policy r_prec on fc_period_recipes for select to authenticated using (fc_role(kitchen_id)='chef');
-- chef edits master data directly; stock/cost columns change only through functions
grant insert, delete on fc_items, fc_recipes, fc_recipe_lines, fc_recipe_prices to authenticated;
grant update (name,category,base_unit,density_g_per_ml,yield_pct) on fc_items to authenticated;
grant update on fc_recipes, fc_recipe_lines, fc_recipe_prices to authenticated;
create policy w_items on fc_items for all to authenticated using (fc_role(kitchen_id)='chef') with check (fc_role(kitchen_id)='chef');
create policy w_rec on fc_recipes for all to authenticated using (fc_role(kitchen_id)='chef') with check (fc_role(kitchen_id)='chef');
create policy w_lines on fc_recipe_lines for all to authenticated using (fc_role(kitchen_id)='chef') with check (fc_role(kitchen_id)='chef');
create policy w_prices on fc_recipe_prices for all to authenticated using (fc_role(kitchen_id)='chef') with check (fc_role(kitchen_id)='chef');
revoke execute on all functions in schema public from public, anon;
grant execute on function fc_post_purchase, fc_post_production, fc_post_waste, fc_post_count, fc_close_period, fc_actual_vs_theoretical, fc_recipe_cost to authenticated;
commit;
