-- Patch 09 kitchen settings regression test.
-- Runs after 32_operational_security.sql and before 35_conc_setup.sql.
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

delete from public.hk_kitchen_settings
where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a';

-- Catalog and privilege checks.
select test.ok(
  'SET settings table has RLS enabled',
  exists (
    select 1
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname = 'hk_kitchen_settings'
      and c.relrowsecurity
  )
);

select test.ok(
  'SET settings policy includes chef cook purchasing',
  exists (
    select 1
    from pg_policies
    where schemaname = 'public'
      and tablename = 'hk_kitchen_settings'
      and policyname = 'hk_kitchen_settings_select_member'
      and cmd = 'SELECT'
      and qual like '%chef%'
      and qual like '%cook%'
      and qual like '%purchasing%'
  )
);

select test.eq(
  'SET settings has no logo column',
  0,
  (
    select count(*)::integer
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'hk_kitchen_settings'
      and column_name like '%logo%'
  )
);

select test.ok(
  'SET anon has no select on settings',
  not has_table_privilege(
    'anon', 'public.hk_kitchen_settings', 'select'
  )
);

select test.ok(
  'SET authenticated can select but not write settings directly',
  has_table_privilege(
    'authenticated', 'public.hk_kitchen_settings', 'select'
  )
  and not has_table_privilege(
    'authenticated', 'public.hk_kitchen_settings', 'insert'
  )
  and not has_table_privilege(
    'authenticated', 'public.hk_kitchen_settings', 'update'
  )
  and not has_table_privilege(
    'authenticated', 'public.hk_kitchen_settings', 'delete'
  )
);

-- Chef reads defaults before a settings row exists.
select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.eq(
  'SET chef gets default currency',
  'MYR',
  (
    select currency_code
    from public.hk_get_kitchen_settings(
      'aaaaaaaa-0000-0000-0000-00000000000a'::uuid
    )
  )
);

select test.eq(
  'SET chef gets default timezone',
  'Asia/Kuala_Lumpur',
  (
    select timezone
    from public.hk_get_kitchen_settings(
      'aaaaaaaa-0000-0000-0000-00000000000a'::uuid
    )
  )
);

select test.eq(
  'SET chef gets default language',
  'ar',
  (
    select language_code
    from public.hk_get_kitchen_settings(
      'aaaaaaaa-0000-0000-0000-00000000000a'::uuid
    )
  )
);

-- Chef updates settings through RPC.
select public.hk_update_kitchen_settings(
  'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
  'MYR',
  'Asia/Kuala_Lumpur',
  'ar',
  true,
  true,
  7.50,
  '22:00'::time,
  1
);

select test.eq(
  'SET chef update stores threshold',
  7.50::numeric,
  (
    select cost_increase_threshold_percent
    from public.hk_get_kitchen_settings(
      'aaaaaaaa-0000-0000-0000-00000000000a'::uuid
    )
  )
);

select test.eq(
  'SET chef update stores daily order cutoff',
  '22:00:00',
  (
    select daily_order_cutoff::text
    from public.hk_get_kitchen_settings(
      'aaaaaaaa-0000-0000-0000-00000000000a'::uuid
    )
  )
);

select test.throws(
  'SET chef cannot insert settings directly',
  'insert into public.hk_kitchen_settings (kitchen_id) values (''aaaaaaaa-0000-0000-0000-00000000000a''::uuid)',
  '%permission denied%'
);

reset role;

-- Cook can read but cannot update.
select test.login('c2000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.eq(
  'SET cook reads settings threshold',
  7.50::numeric,
  (
    select cost_increase_threshold_percent
    from public.hk_get_kitchen_settings(
      'aaaaaaaa-0000-0000-0000-00000000000a'::uuid
    )
  )
);

select test.throws(
  'SET cook cannot update settings',
  'select public.hk_update_kitchen_settings(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''MYR'', ''Asia/Kuala_Lumpur'', ''ar'', true, true, 5.00, ''22:00''::time, 1)',
  '%Not authorized%'
);

reset role;

-- Purchasing can read but cannot update.
select test.login('c4000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.eq(
  'SET purchasing reads settings currency',
  'MYR',
  (
    select currency_code
    from public.hk_get_kitchen_settings(
      'aaaaaaaa-0000-0000-0000-00000000000a'::uuid
    )
  )
);

select test.throws(
  'SET purchasing cannot update settings',
  'select public.hk_update_kitchen_settings(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''MYR'', ''Asia/Kuala_Lumpur'', ''ar'', true, true, 5.00, ''22:00''::time, 1)',
  '%Not authorized%'
);

reset role;

-- Chef of another kitchen cannot read Kitchen A settings.
select test.login('c3000000-0000-0000-0000-00000000000b'::uuid);
set role authenticated;

select test.eq(
  'SET other kitchen chef cannot select settings directly',
  0,
  (
    select count(*)::integer
    from public.hk_kitchen_settings
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

select test.throws(
  'SET other kitchen chef cannot get settings by RPC',
  'select * from public.hk_get_kitchen_settings(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid)',
  '%Not authorized%'
);

reset role;

-- Outsider cannot read Kitchen A settings.
select test.login('c4000000-0000-0000-0000-00000000000c'::uuid);
set role authenticated;

select test.eq(
  'SET outsider cannot select settings directly',
  0,
  (
    select count(*)::integer
    from public.hk_kitchen_settings
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

reset role;

-- Anon has no table access.
select test.logout();
set role anon;

select test.throws(
  'SET anon cannot select settings',
  'select count(*) from public.hk_kitchen_settings',
  '%permission denied%'
);

reset role;

-- Validation checks as chef.
select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'SET invalid currency is rejected',
  'select public.hk_update_kitchen_settings(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''MY'', ''Asia/Kuala_Lumpur'', ''ar'', true, true, 5.00, ''22:00''::time, 1)',
  '%Invalid currency code%'
);

select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'SET invalid timezone is rejected',
  'select public.hk_update_kitchen_settings(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''MYR'', ''Mars/Olympus'', ''ar'', true, true, 5.00, ''22:00''::time, 1)',
  '%Invalid timezone%'
);

select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'SET invalid language is rejected',
  'select public.hk_update_kitchen_settings(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''MYR'', ''Asia/Kuala_Lumpur'', ''fr'', true, true, 5.00, ''22:00''::time, 1)',
  '%Invalid language code%'
);

select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'SET invalid threshold is rejected',
  'select public.hk_update_kitchen_settings(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''MYR'', ''Asia/Kuala_Lumpur'', ''ar'', true, true, -1.00, ''22:00''::time, 1)',
  '%Invalid cost increase threshold%'
);

select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'SET invalid week start is rejected',
  'select public.hk_update_kitchen_settings(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''MYR'', ''Asia/Kuala_Lumpur'', ''ar'', true, true, 5.00, ''22:00''::time, 8)',
  '%Invalid week start day%'
);

reset role;

-- Cleanup fixture data.
delete from public.hk_kitchen_settings
where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a';

delete from public.members
where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  and user_id = 'c4000000-0000-0000-0000-00000000000a';

delete from auth.users
where id = 'c4000000-0000-0000-0000-00000000000a';
