-- Patch 10 team roster and shifts regression test.
-- Runs after 33_kitchen_settings.sql and before 35_conc_setup.sql.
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

delete from public.hk_team_members
where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a';

-- Catalog and privilege checks.
select test.ok(
  'TEAM table has RLS enabled',
  exists (
    select 1
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname = 'hk_team_members'
      and c.relrowsecurity
  )
);

select test.ok(
  'TEAM directory uses security_invoker false',
  exists (
    select 1
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname = 'hk_team_directory'
      and c.reloptions @> array['security_invoker=false']
  )
);

select test.ok(
  'TEAM anon has no select on table or directory',
  not has_table_privilege('anon', 'public.hk_team_members', 'select')
  and not has_table_privilege('anon', 'public.hk_team_directory', 'select')
);

select test.ok(
  'TEAM authenticated reads directory only',
  not has_table_privilege(
    'authenticated', 'public.hk_team_members', 'select'
  )
  and has_table_privilege(
    'authenticated', 'public.hk_team_directory', 'select'
  )
  and not has_table_privilege(
    'authenticated', 'public.hk_team_directory', 'insert'
  )
  and not has_table_privilege(
    'authenticated', 'public.hk_team_directory', 'update'
  )
  and not has_table_privilege(
    'authenticated', 'public.hk_team_directory', 'delete'
  )
);

-- Chef creates a linked cook and an unlinked cleaner.
select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.put(
  'team_cook_id',
  public.hk_create_team_member(
    'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
    'Cook A',
    'Cook',
    'morning',
    '08:00'::time,
    '16:00'::time,
    array[1,2,3,4,5,6]::smallint[],
    '+60123456789',
    'Private note',
    'c2000000-0000-0000-0000-00000000000a'::uuid,
    1
  )::text
);

select test.put(
  'team_cleaner_id',
  public.hk_create_team_member(
    'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
    'Cleaner A',
    'Cleaner',
    'evening',
    '16:00'::time,
    '00:00'::time,
    array[1,2,3,4,5]::smallint[],
    null,
    null,
    null,
    2
  )::text
);

select test.eq(
  'TEAM chef sees two directory rows',
  2,
  (
    select count(*)::integer
    from public.hk_team_directory
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

select test.eq(
  'TEAM chef sees linked access role',
  'cook',
  (
    select access_role
    from public.hk_team_directory
    where id = test.get('team_cook_id')::uuid
  )
);

select test.eq(
  'TEAM chef sees phone',
  '+60123456789',
  (
    select phone
    from public.hk_team_directory
    where id = test.get('team_cook_id')::uuid
  )
);

select test.eq(
  'TEAM chef sees private notes',
  'Private note',
  (
    select notes
    from public.hk_team_directory
    where id = test.get('team_cook_id')::uuid
  )
);

reset role;

-- Cook reads directory with phone and notes masked.
select test.login('c2000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.eq(
  'TEAM cook sees two directory rows',
  2,
  (
    select count(*)::integer
    from public.hk_team_directory
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

select test.ok(
  'TEAM cook cannot see phone or notes',
  exists (
    select 1
    from public.hk_team_directory
    where id = test.get('team_cook_id')::uuid
      and phone is null
      and notes is null
  )
);

select test.throws(
  'TEAM cook cannot create team member',
  'select public.hk_create_team_member(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''Blocked'', ''Cook'', ''morning'', ''08:00''::time, ''16:00''::time, array[1,2,3]::smallint[], null, null, null, 9)',
  '%Not authorized%'
);

reset role;

-- Purchasing reads directory with phone and notes masked.
select test.login('c4000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.eq(
  'TEAM purchasing sees two directory rows',
  2,
  (
    select count(*)::integer
    from public.hk_team_directory
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

select test.ok(
  'TEAM purchasing cannot see phone or notes',
  exists (
    select 1
    from public.hk_team_directory
    where id = test.get('team_cook_id')::uuid
      and phone is null
      and notes is null
  )
);

select test.throws(
  'TEAM purchasing cannot create team member',
  'select public.hk_create_team_member(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''Blocked'', ''Cook'', ''morning'', ''08:00''::time, ''16:00''::time, array[1,2,3]::smallint[], null, null, null, 9)',
  '%Not authorized%'
);

reset role;

-- Chef of another kitchen cannot read or write Kitchen A roster.
select test.login('c3000000-0000-0000-0000-00000000000b'::uuid);
set role authenticated;

select test.eq(
  'TEAM other kitchen chef sees no Kitchen A rows',
  0,
  (
    select count(*)::integer
    from public.hk_team_directory
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

select test.throws(
  'TEAM other kitchen chef cannot create in Kitchen A',
  'select public.hk_create_team_member(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''Blocked'', ''Cook'', ''morning'', ''08:00''::time, ''16:00''::time, array[1,2,3]::smallint[], null, null, null, 9)',
  '%Not authorized%'
);

reset role;

-- Outsider sees no roster rows.
select test.login('c4000000-0000-0000-0000-00000000000c'::uuid);
set role authenticated;

select test.eq(
  'TEAM outsider sees no Kitchen A rows',
  0,
  (
    select count(*)::integer
    from public.hk_team_directory
    where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  )
);

reset role;

-- Anon has no directory access.
select test.logout();
set role anon;

select test.throws(
  'TEAM anon cannot select directory',
  'select count(*) from public.hk_team_directory',
  '%permission denied%'
);

reset role;

-- Chef update and active toggle.
select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select public.hk_update_team_member(
  'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
  test.get('team_cleaner_id')::uuid,
  'Cleaner A',
  'Night cleaner',
  'night',
  '23:00'::time,
  '07:00'::time,
  array[1,2,3,4,5,6,7]::smallint[],
  null,
  null,
  null,
  true,
  2
);

select test.eq(
  'TEAM chef update stores night shift',
  'night',
  (
    select shift
    from public.hk_team_directory
    where id = test.get('team_cleaner_id')::uuid
  )
);

select public.hk_set_team_member_active(
  'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
  test.get('team_cleaner_id')::uuid,
  false
);

select test.ok(
  'TEAM chef can deactivate member',
  exists (
    select 1
    from public.hk_team_directory
    where id = test.get('team_cleaner_id')::uuid
      and is_active = false
  )
);

select public.hk_set_team_member_active(
  'aaaaaaaa-0000-0000-0000-00000000000a'::uuid,
  test.get('team_cleaner_id')::uuid,
  true
);

-- Validation checks as chef.
select test.throws(
  'TEAM blank display name is rejected',
  'select public.hk_create_team_member(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''   '', ''Cook'', ''morning'', ''08:00''::time, ''16:00''::time, array[1,2,3]::smallint[], null, null, null, 9)',
  '%Invalid display name%'
);

select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'TEAM invalid shift is rejected',
  'select public.hk_create_team_member(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''Blocked'', ''Cook'', ''midnight'', ''08:00''::time, ''16:00''::time, array[1,2,3]::smallint[], null, null, null, 9)',
  '%Invalid shift%'
);

select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'TEAM work start without end is rejected',
  'select public.hk_create_team_member(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''Blocked'', ''Cook'', ''morning'', ''08:00''::time, null, array[1,2,3]::smallint[], null, null, null, 9)',
  '%Work start and end must be provided together%'
);

select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'TEAM invalid work day is rejected',
  'select public.hk_create_team_member(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''Blocked'', ''Cook'', ''morning'', ''08:00''::time, ''16:00''::time, array[1,8]::smallint[], null, null, null, 9)',
  '%Invalid work days%'
);

select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'TEAM linked outsider is rejected',
  'select public.hk_create_team_member(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''Blocked'', ''Cook'', ''morning'', ''08:00''::time, ''16:00''::time, array[1,2,3]::smallint[], null, null, ''c4000000-0000-0000-0000-00000000000c''::uuid, 9)',
  '%Linked user is not a member of this kitchen%'
);

select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set role authenticated;

select test.throws(
  'TEAM duplicate linked user is rejected',
  'select public.hk_create_team_member(''aaaaaaaa-0000-0000-0000-00000000000a''::uuid, ''Cook Again'', ''Cook'', ''evening'', ''16:00''::time, ''00:00''::time, array[1,2,3]::smallint[], null, null, ''c2000000-0000-0000-0000-00000000000a''::uuid, 3)',
  '%duplicate key%'
);

reset role;

-- Cleanup fixture data.
delete from public.hk_team_members
where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a';

delete from public.members
where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a'
  and user_id = 'c4000000-0000-0000-0000-00000000000a';

delete from auth.users
where id = 'c4000000-0000-0000-0000-00000000000a';
