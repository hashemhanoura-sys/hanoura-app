-- Patch 07 operational security regression test.
-- Runs after 31_core_rls.sql and before 35_conc_setup.sql.
\set ON_ERROR_STOP on

reset role;

-- Purchasing fixture for Kitchen A.
insert into auth.users (id, email)
values (
  'c4000000-0000-0000-0000-00000000000a',
  'purchasing-a@test.local'
)
on conflict (id) do nothing;

insert into public.members (kitchen_id, user_id, role)
values (
  'aaaaaaaa-0000-0000-0000-00000000000a',
  'c4000000-0000-0000-0000-00000000000a',
  'purchasing'
)
on conflict (kitchen_id, user_id)
do update set role = excluded.role;

-- Force one Kitchen A item below minimum stock for the alert test.
drop table if exists pg_temp.test32_low_stock_backup;

create temp table test32_low_stock_backup as
select i.id as item_id, i.minimum_stock
from public.fc3_items i
join public.fc3_item_balances b
  on b.kitchen_id = i.kitchen_id
 and b.item_id = i.id
where i.kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  and i.is_active
order by i.id
limit 1;

update public.fc3_items i
set minimum_stock = b.on_hand + 1
from public.fc3_item_balances b
join pg_temp.test32_low_stock_backup x
  on x.item_id = b.item_id
where i.id = x.item_id
  and b.kitchen_id = i.kitchen_id;

-- Catalog checks: policies.
select test.ok(
  'OPS opening balances policy is chef only',
  exists (
    select 1
    from pg_policies
    where schemaname = 'public'
      and tablename = 'fc3_opening_balances'
      and policyname = 'fc3_opening_balances_chef_only'
      and qual like '%chef%'
      and qual not like '%cook%'
      and qual not like '%purchasing%'
  )
);

select test.ok(
  'OPS operations policy is chef and cook only',
  exists (
    select 1
    from pg_policies
    where schemaname = 'public'
      and tablename = 'fc3_operations'
      and policyname = 'fc3_operations_operational_read'
      and qual like '%chef%'
      and qual like '%cook%'
      and qual not like '%purchasing%'
  )
);

select test.ok(
  'OPS items policy includes purchasing',
  exists (
    select 1
    from pg_policies
    where schemaname = 'public'
      and tablename = 'fc3_items'
      and policyname = 'fc3_items_kitchen'
      and qual like '%chef%'
      and qual like '%cook%'
      and qual like '%purchasing%'
  )
);

select test.ok(
  'OPS stock counts policy excludes purchasing',
  exists (
    select 1
    from pg_policies
    where schemaname = 'public'
      and tablename = 'fc3_stock_counts'
      and policyname = 'fc3_stock_counts_operational_read'
      and qual like '%chef%'
      and qual like '%cook%'
      and qual not like '%purchasing%'
  )
);

-- Catalog checks: operational views contain no sensitive columns.
select test.eq(
  'OPS operational views have no sensitive columns',
  0,
  (
    select count(*)::integer
    from information_schema.columns
    where table_schema = 'public'
      and table_name in (
        'fc3_operational_balances',
        'fc3_operational_production_runs',
        'fc3_operational_low_stock'
      )
      and column_name in (
        'opening_unit_cost',
        'opening_value',
        'consumed_value',
        'output_unit_cost',
        'details',
        'unit_cost',
        'unit_price',
        'supplier_name',
        'invoice_number'
      )
  )
);

select test.eq(
  'OPS operational views use security_invoker false',
  3,
  (
    select count(*)::integer
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname in (
        'fc3_operational_balances',
        'fc3_operational_production_runs',
        'fc3_operational_low_stock'
      )
      and c.reloptions @> array['security_invoker=false']
  )
);

select test.ok(
  'OPS anon has no select on operational views',
  not has_table_privilege('anon', 'public.fc3_operational_balances', 'select')
  and not has_table_privilege('anon', 'public.fc3_operational_production_runs', 'select')
  and not has_table_privilege('anon', 'public.fc3_operational_low_stock', 'select')
);

select test.ok(
  'OPS authenticated has no write on operational views',
  not has_table_privilege('authenticated', 'public.fc3_operational_balances', 'insert')
  and not has_table_privilege('authenticated', 'public.fc3_operational_balances', 'update')
  and not has_table_privilege('authenticated', 'public.fc3_operational_balances', 'delete')
  and not has_table_privilege('authenticated', 'public.fc3_operational_production_runs', 'insert')
  and not has_table_privilege('authenticated', 'public.fc3_operational_production_runs', 'update')
  and not has_table_privilege('authenticated', 'public.fc3_operational_production_runs', 'delete')
  and not has_table_privilege('authenticated', 'public.fc3_operational_low_stock', 'insert')
  and not has_table_privilege('authenticated', 'public.fc3_operational_low_stock', 'update')
  and not has_table_privilege('authenticated', 'public.fc3_operational_low_stock', 'delete')
);

-- Cook behavior.
select test.login('c2000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.eq(
  'OPS cook cannot see opening balances',
  0,
  (
    select count(*)::integer
    from public.fc3_opening_balances
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

select test.ok(
  'OPS cook sees operations',
  (
    select count(*)
    from public.fc3_operations
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  ) > 0
);

select test.ok(
  'OPS cook sees operational production runs',
  (
    select count(*)
    from public.fc3_operational_production_runs
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  ) > 0
);

select test.eq(
  'OPS cook cannot see raw production runs',
  0,
  (
    select count(*)::integer
    from public.fc3_production_runs
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

select test.ok(
  'OPS cook can query stock counts',
  (
    select count(*)
    from public.fc3_stock_counts
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  ) >= 0
);

reset role;

-- Purchasing behavior.
select test.login('c4000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.ok(
  'OPS purchasing sees items',
  (
    select count(*)
    from public.fc3_items
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  ) > 0
);

select test.ok(
  'OPS purchasing sees item units',
  (
    select count(*)
    from public.fc3_item_units
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  ) > 0
);

select test.ok(
  'OPS purchasing sees operational balances',
  (
    select count(*)
    from public.fc3_operational_balances
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  ) > 0
);

select test.ok(
  'OPS purchasing sees low stock alert',
  (
    select count(*)
    from public.fc3_operational_low_stock
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  ) > 0
);

select test.eq(
  'OPS purchasing cannot see opening balances',
  0,
  (
    select count(*)::integer
    from public.fc3_opening_balances
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

select test.eq(
  'OPS purchasing cannot see operations',
  0,
  (
    select count(*)::integer
    from public.fc3_operations
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

select test.eq(
  'OPS purchasing cannot see stock counts',
  0,
  (
    select count(*)::integer
    from public.fc3_stock_counts
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

select test.eq(
  'OPS purchasing cannot see production runs',
  0,
  (
    select count(*)::integer
    from public.fc3_operational_production_runs
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

select test.eq(
  'OPS purchasing cannot see recipes',
  0,
  (
    select count(*)::integer
    from public.fc3_recipes
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

reset role;

-- Restore fixture data and remove purchasing fixture.
update public.fc3_items i
set minimum_stock = x.minimum_stock
from pg_temp.test32_low_stock_backup x
where i.id = x.item_id;

drop table if exists pg_temp.test32_low_stock_backup;

delete from public.members
where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  and user_id = 'c4000000-0000-0000-0000-00000000000a';

delete from auth.users
where id = 'c4000000-0000-0000-0000-00000000000a';
