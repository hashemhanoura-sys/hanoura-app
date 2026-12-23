-- Patch 11 daily orders regression test.
-- Runs after 35_conc_setup.sql and before 40_concurrency.sh.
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

delete from public.hk_daily_orders
where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  and order_date in (date '2026-12-23', date '2026-12-24');

delete from public.fc3_item_units
where id = 'd2000000-0000-0000-0000-00000000000a';

delete from public.fc3_items
where id = 'd1000000-0000-0000-0000-00000000000a';

insert into public.fc3_items (
  id,
  kitchen_id,
  item_code,
  name,
  category,
  base_unit,
  density_g_per_ml,
  yield_pct,
  minimum_stock,
  is_active,
  created_by
) values (
  'd1000000-0000-0000-0000-00000000000a',
  'aaaaaaaa-0000-0000-0000-00000000000a',
  'DAILY-TEST-001',
  'Daily Test Chicken',
  'meats',
  'g',
  null,
  100,
  0,
  true,
  'c1000000-0000-0000-0000-00000000000a'
);

insert into public.fc3_item_units (
  id,
  kitchen_id,
  item_id,
  unit_code,
  unit_name,
  factor_to_base,
  is_purchase_unit,
  is_usage_unit,
  is_default_purchase
) values (
  'd2000000-0000-0000-0000-00000000000a',
  'aaaaaaaa-0000-0000-0000-00000000000a',
  'd1000000-0000-0000-0000-00000000000a',
  'case',
  'Case 10 kg',
  10000,
  true,
  false,
  true
);

-- Catalog and privilege checks.
select test.ok(
  'DAILY tables have RLS enabled',
  (
    select count(*) = 2
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname in ('hk_daily_orders', 'hk_daily_order_lines')
      and c.relrowsecurity
  )
);

select test.ok(
  'DAILY views use security_invoker false',
  (
    select count(*) = 2
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname in (
        'hk_daily_orders_directory',
        'hk_daily_order_lines_directory'
      )
      and c.reloptions @> array['security_invoker=false']
  )
);

select test.ok(
  'DAILY anon has no select on tables or views',
  not has_table_privilege('anon', 'public.hk_daily_orders', 'select')
  and not has_table_privilege(
    'anon', 'public.hk_daily_order_lines', 'select'
  )
  and not has_table_privilege(
    'anon', 'public.hk_daily_orders_directory', 'select'
  )
  and not has_table_privilege(
    'anon', 'public.hk_daily_order_lines_directory', 'select'
  )
);

select test.ok(
  'DAILY authenticated reads views only',
  not has_table_privilege(
    'authenticated', 'public.hk_daily_orders', 'select'
  )
  and not has_table_privilege(
    'authenticated', 'public.hk_daily_order_lines', 'select'
  )
  and has_table_privilege(
    'authenticated', 'public.hk_daily_orders_directory', 'select'
  )
  and has_table_privilege(
    'authenticated',
    'public.hk_daily_order_lines_directory',
    'select'
  )
  and not has_table_privilege(
    'authenticated', 'public.hk_daily_orders_directory', 'insert'
  )
  and not has_table_privilege(
    'authenticated',
    'public.hk_daily_order_lines_directory',
    'update'
  )
);

select test.ok(
  'DAILY views contain no cost or price columns',
  not exists (
    select 1
    from information_schema.columns
    where table_schema = 'public'
      and table_name in (
        'hk_daily_orders_directory',
        'hk_daily_order_lines_directory'
      )
      and (
        column_name like '%cost%'
        or column_name like '%price%'
      )
  )
);

-- Chef creates the daily list. A second active list for the day is blocked.
select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.put(
  'daily_order_id',
  public.hk_create_daily_order(
    'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
    date '2026-12-23',
    'Morning list'
  )::text
);

select test.throws(
  'DAILY duplicate active order date is rejected',
  'select public.hk_create_daily_order(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, date ''2026-12-23'', null)',
  '%duplicate key%'
);

reset role;

-- Cook adds a linked inventory line.
select test.login('c2000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.put(
  'daily_linked_line_id',
  public.hk_add_daily_order_line(
    'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
    test.get('daily_order_id')::uuid,
    'd1000000-0000-0000-0000-00000000000a'::uuid,
    'd2000000-0000-0000-0000-00000000000a'::uuid,
    null,
    null,
    null,
    2,
    'urgent',
    'For lunch',
    1
  )::text
);

select test.throws(
  'DAILY duplicate linked item line is rejected',
  'select public.hk_add_daily_order_line(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, test.get(''daily_order_id'')::uuid, ''d1000000-0000-0000-0000-00000000000a''::uuid, ''d2000000-0000-0000-0000-00000000000a''::uuid, null, null, null, 1, ''normal'', null, 9)',
  '%duplicate key%'
);

reset role;

-- Chef adds a manual line and a temporary line.
select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.put(
  'daily_manual_line_id',
  public.hk_add_daily_order_line(
    'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
    test.get('daily_order_id')::uuid,
    null,
    null,
    'Tomato',
    'vegetables',
    'kg',
    5,
    'normal',
    null,
    2
  )::text
);

select test.put(
  'daily_temp_line_id',
  public.hk_add_daily_order_line(
    'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
    test.get('daily_order_id')::uuid,
    null,
    null,
    'Temporary',
    'vegetables',
    'kg',
    1,
    'low',
    null,
    3
  )::text
);

select test.eq(
  'DAILY linked line snapshots item name',
  'Daily Test Chicken',
  (
    select item_name
    from public.hk_daily_order_lines_directory
    where id = test.get('daily_linked_line_id')::uuid
  )
);

select test.eq(
  'DAILY linked line snapshots category',
  'meats',
  (
    select category
    from public.hk_daily_order_lines_directory
    where id = test.get('daily_linked_line_id')::uuid
  )
);

select test.eq(
  'DAILY linked line snapshots purchase unit',
  'Case 10 kg',
  (
    select unit_name
    from public.hk_daily_order_lines_directory
    where id = test.get('daily_linked_line_id')::uuid
  )
);

reset role;

-- Cook updates quantity and deletes the temporary line while draft.
select test.login('c2000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select public.hk_update_daily_order_line(
  'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
  test.get('daily_manual_line_id')::uuid,
  6,
  'urgent',
  'Updated quantity',
  2
);

select public.hk_delete_daily_order_line(
  'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
  test.get('daily_temp_line_id')::uuid
);

select test.ok(
  'DAILY cook update stores quantity',
  exists (
    select 1
    from public.hk_daily_order_lines_directory
    where id = test.get('daily_manual_line_id')::uuid
      and quantity = 6
      and priority = 'urgent'
  )
);

select test.eq(
  'DAILY order view counts two lines',
  2,
  (
    select line_count::integer
    from public.hk_daily_orders_directory
    where id = test.get('daily_order_id')::uuid
  )
);

reset role;

-- Purchasing can read but cannot prepare or submit the list.
select test.login('c4000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.eq(
  'DAILY purchasing sees two lines',
  2,
  (
    select count(*)::integer
    from public.hk_daily_order_lines_directory
    where daily_order_id = test.get('daily_order_id')::uuid
  )
);

select test.throws(
  'DAILY purchasing cannot add a line',
  'select public.hk_add_daily_order_line(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, test.get(''daily_order_id'')::uuid, null, null, ''Blocked'', ''vegetables'', ''kg'', 1, ''normal'', null, 9)',
  '%Not authorized%'
);

reset role;

select test.login('c4000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'DAILY purchasing cannot submit the order',
  'select public.hk_submit_daily_order(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, test.get(''daily_order_id'')::uuid)',
  '%Not authorized%'
);

reset role;

-- Cook submits. Draft edits are then blocked.
select test.login('c2000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select public.hk_submit_daily_order(
  'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
  test.get('daily_order_id')::uuid
);

select test.eq(
  'DAILY cook submit stores submitted status',
  'submitted',
  (
    select status
    from public.hk_daily_orders_directory
    where id = test.get('daily_order_id')::uuid
  )
);

select test.throws(
  'DAILY cook cannot add after submit',
  'select public.hk_add_daily_order_line(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, test.get(''daily_order_id'')::uuid, null, null, ''Blocked'', ''vegetables'', ''kg'', 1, ''normal'', null, 9)',
  '%Daily order is not draft%'
);

reset role;

-- Purchasing fulfils lines and the order status follows.
select test.login('c4000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select public.hk_set_daily_order_line_status(
  'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
  test.get('daily_linked_line_id')::uuid,
  'ordered'
);

select test.eq(
  'DAILY first fulfilment marks order ordered',
  'ordered',
  (
    select status
    from public.hk_daily_orders_directory
    where id = test.get('daily_order_id')::uuid
  )
);

select public.hk_set_daily_order_line_status(
  'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
  test.get('daily_manual_line_id')::uuid,
  'unavailable'
);

select public.hk_set_daily_order_line_status(
  'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
  test.get('daily_linked_line_id')::uuid,
  'received'
);

select test.eq(
  'DAILY terminal lines complete the order',
  'completed',
  (
    select status
    from public.hk_daily_orders_directory
    where id = test.get('daily_order_id')::uuid
  )
);

reset role;

-- Completed orders cannot be cancelled.
select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'DAILY completed order cannot be cancelled',
  'select public.hk_cancel_daily_order(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, test.get(''daily_order_id'')::uuid)',
  '%Daily order cannot be cancelled%'
);

reset role;

-- Validation, reopen, cancel, and recreate on a second date.
select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.put(
  'daily_second_order_id',
  public.hk_create_daily_order(
    'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
    date '2026-12-24',
    null
  )::text
);

select test.throws(
  'DAILY zero quantity is rejected',
  'select public.hk_add_daily_order_line(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, test.get(''daily_second_order_id'')::uuid, null, null, ''Blocked'', ''vegetables'', ''kg'', 0, ''normal'', null, 9)',
  '%Invalid quantity%'
);

select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'DAILY blank manual item name is rejected',
  'select public.hk_add_daily_order_line(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, test.get(''daily_second_order_id'')::uuid, null, null, ''   '', ''vegetables'', ''kg'', 1, ''normal'', null, 9)',
  '%Invalid item name%'
);

select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'DAILY invalid priority is rejected',
  'select public.hk_add_daily_order_line(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, test.get(''daily_second_order_id'')::uuid, null, null, ''Blocked'', ''vegetables'', ''kg'', 1, ''critical'', null, 9)',
  '%Invalid priority%'
);

select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'DAILY unknown linked item is rejected',
  'select public.hk_add_daily_order_line(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, test.get(''daily_second_order_id'')::uuid, ''d9000000-0000-0000-0000-00000000000a''::uuid, null, null, null, null, 1, ''normal'', null, 9)',
  '%Item not found in this kitchen%'
);

select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'DAILY item unit without item is rejected',
  'select public.hk_add_daily_order_line(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, test.get(''daily_second_order_id'')::uuid, null, ''d2000000-0000-0000-0000-00000000000a''::uuid, ''Blocked'', ''vegetables'', ''kg'', 1, ''normal'', null, 9)',
  '%Item unit requires an item%'
);

select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select public.hk_add_daily_order_line(
  'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
  test.get('daily_second_order_id')::uuid,
  null,
  null,
  'Cucumber',
  'vegetables',
  'kg',
  3,
  'normal',
  null,
  1
);

select public.hk_submit_daily_order(
  'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
  test.get('daily_second_order_id')::uuid
);

select public.hk_reopen_daily_order(
  'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
  test.get('daily_second_order_id')::uuid
);

select test.eq(
  'DAILY chef can reopen submitted order',
  'draft',
  (
    select status
    from public.hk_daily_orders_directory
    where id = test.get('daily_second_order_id')::uuid
  )
);

select public.hk_cancel_daily_order(
  'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
  test.get('daily_second_order_id')::uuid
);

select test.put(
  'daily_recreated_order_id',
  public.hk_create_daily_order(
    'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
    date '2026-12-24',
    'Recreated after cancel'
  )::text
);

select test.eq(
  'DAILY cancelled date can be recreated',
  'draft',
  (
    select status
    from public.hk_daily_orders_directory
    where id = test.get('daily_recreated_order_id')::uuid
  )
);

reset role;

-- Other kitchen chef and outsider isolation.
select test.login('c3000000-0000-0000-0000-00000000000b'::uuid);
set role authenticated;

select test.eq(
  'DAILY other kitchen chef sees no Kitchen A orders',
  0,
  (
    select count(*)::integer
    from public.hk_daily_orders_directory
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

select test.throws(
  'DAILY other kitchen chef cannot create in Kitchen A',
  'select public.hk_create_daily_order(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, date ''2026-12-25'', null)',
  '%Not authorized%'
);

reset role;

select test.login('c4000000-0000-0000-0000-00000000000c'::uuid);
set role authenticated;

select test.eq(
  'DAILY outsider sees no Kitchen A lines',
  0,
  (
    select count(*)::integer
    from public.hk_daily_order_lines_directory
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

reset role;

-- Anon has no view access.
select test.logout();
set role anon;

select test.throws(
  'DAILY anon cannot select order lines view',
  'select count(*) from public.hk_daily_order_lines_directory',
  '%permission denied%'
);

reset role;

-- Cleanup fixture data.
delete from public.hk_daily_orders
where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  and order_date in (date '2026-12-23', date '2026-12-24');

delete from public.fc3_item_units
where id = 'd2000000-0000-0000-0000-00000000000a';

delete from public.fc3_items
where id = 'd1000000-0000-0000-0000-00000000000a';

delete from public.members
where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  and user_id = 'c4000000-0000-0000-0000-00000000000a';

delete from auth.users
where id = 'c4000000-0000-0000-0000-00000000000a';
