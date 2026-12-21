-- Core kitchens/members RLS regression test.
-- Unlike 30_security.sql, this file switches the actual PostgreSQL role.

\set ON_ERROR_STOP on

begin;

-- Chef A
select test.login('c1000000-0000-0000-0000-00000000000a'::uuid);
set local role authenticated;

select test.eq(
  'CORE chefA sees Kitchen A',
  1,
  (select count(*)::integer from public.kitchens
   where id = 'aaaaaaaa-0000-0000-0000-00000000000a')
);
select test.eq(
  'CORE chefA cannot see Kitchen B',
  0,
  (select count(*)::integer from public.kitchens
   where id = 'bbbbbbbb-0000-0000-0000-00000000000b')
);
select test.eq(
  'CORE chefA sees Kitchen A members',
  2,
  (select count(*)::integer from public.members
   where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a')
);
select test.eq(
  'CORE chefA cannot see Kitchen B members',
  0,
  (select count(*)::integer from public.members
   where kitchen_id = 'bbbbbbbb-0000-0000-0000-00000000000b')
);
select test.ok(
  'CORE hk_is_member true for Kitchen A',
  public.hk_is_member('aaaaaaaa-0000-0000-0000-00000000000a')
);
select test.ok(
  'CORE hk_is_member false for Kitchen B',
  not public.hk_is_member('bbbbbbbb-0000-0000-0000-00000000000b')
);
select test.eq(
  'CORE fc3_role returns chef for Kitchen A',
  'chef',
  public.fc3_role('aaaaaaaa-0000-0000-0000-00000000000a')
);
select test.throws(
  'CORE authenticated cannot insert kitchen directly',
  'insert into public.kitchens(name) values (''Direct'')',
  '%permission denied%'
);
select test.throws(
  'CORE authenticated cannot update members directly',
  'update public.members set role = ''chef'' where kitchen_id = ''aaaaaaaa-0000-0000-0000-00000000000a''',
  '%permission denied%'
);
select test.throws(
  'CORE authenticated cannot delete members directly',
  'delete from public.members where kitchen_id = ''aaaaaaaa-0000-0000-0000-00000000000a''',
  '%permission denied%'
);

-- Cook A
select test.login('c2000000-0000-0000-0000-00000000000a'::uuid);

select test.eq(
  'CORE cookA sees Kitchen A',
  1,
  (select count(*)::integer from public.kitchens
   where id = 'aaaaaaaa-0000-0000-0000-00000000000a')
);
select test.eq(
  'CORE cookA cannot see Kitchen B',
  0,
  (select count(*)::integer from public.kitchens
   where id = 'bbbbbbbb-0000-0000-0000-00000000000b')
);
select test.eq(
  'CORE cookA sees Kitchen A members',
  2,
  (select count(*)::integer from public.members
   where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a')
);
select test.eq(
  'CORE fc3_role returns cook for Kitchen A',
  'cook',
  public.fc3_role('aaaaaaaa-0000-0000-0000-00000000000a')
);

-- Outsider: authenticated user, but not a member anywhere
select test.login('c4000000-0000-0000-0000-00000000000c'::uuid);

select test.eq(
  'CORE outsider sees no fixture kitchens',
  0,
  (select count(*)::integer from public.kitchens
   where id in (
     'aaaaaaaa-0000-0000-0000-00000000000a',
     'bbbbbbbb-0000-0000-0000-00000000000b'
   ))
);
select test.eq(
  'CORE outsider sees no fixture members',
  0,
  (select count(*)::integer from public.members
   where kitchen_id in (
     'aaaaaaaa-0000-0000-0000-00000000000a',
     'bbbbbbbb-0000-0000-0000-00000000000b'
   ))
);
select test.ok(
  'CORE hk_is_member false for outsider',
  not public.hk_is_member('aaaaaaaa-0000-0000-0000-00000000000a')
);
select test.ok(
  'CORE fc3_role null for outsider',
  public.fc3_role('aaaaaaaa-0000-0000-0000-00000000000a') is null
);

-- Privileges and schema protections
select test.ok(
  'CORE anon has no SELECT on kitchens or members',
  not has_table_privilege('anon', 'public.kitchens', 'select')
  and not has_table_privilege('anon', 'public.members', 'select')
);
select test.ok(
  'CORE authenticated has SELECT on kitchens and members',
  has_table_privilege('authenticated', 'public.kitchens', 'select')
  and has_table_privilege('authenticated', 'public.members', 'select')
);
select test.ok(
  'CORE authenticated has no write privileges on kitchens or members',
  not has_table_privilege('authenticated', 'public.kitchens', 'insert')
  and not has_table_privilege('authenticated', 'public.kitchens', 'update')
  and not has_table_privilege('authenticated', 'public.kitchens', 'delete')
  and not has_table_privilege('authenticated', 'public.kitchens', 'truncate')
  and not has_table_privilege('authenticated', 'public.members', 'insert')
  and not has_table_privilege('authenticated', 'public.members', 'update')
  and not has_table_privilege('authenticated', 'public.members', 'delete')
  and not has_table_privilege('authenticated', 'public.members', 'truncate')
);
select test.ok(
  'CORE hk_is_member execute only for authenticated',
  has_function_privilege('authenticated', 'public.hk_is_member(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.hk_is_member(uuid)', 'execute')
);
select test.eq(
  'CORE RLS enabled on kitchens and members',
  2,
  (select count(*)::integer
   from pg_catalog.pg_class c
   join pg_catalog.pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public'
     and c.relname in ('kitchens', 'members')
     and c.relrowsecurity)
);
select test.eq(
  'CORE core constraints exist',
  3,
  (select count(*)::integer
   from pg_catalog.pg_constraint
   where conname in (
     'kitchens_name_not_blank',
     'members_role_check',
     'members_user_id_fkey'
   )
   and conrelid in (
     'public.kitchens'::regclass,
     'public.members'::regclass
   ))
);
select test.ok(
  'CORE members role constraint allows purchasing',
  exists (
    select 1
    from pg_catalog.pg_constraint
    where conname = 'members_role_check'
      and conrelid = 'public.members'::regclass
      and pg_catalog.pg_get_constraintdef(oid) like '%purchasing%'
  )
);

-- Actual anon role
set local role anon;

select test.throws(
  'CORE anon cannot read kitchens',
  'select count(*) from public.kitchens',
  '%permission denied%'
);
select test.throws(
  'CORE anon cannot read members',
  'select count(*) from public.members',
  '%permission denied%'
);

commit;
