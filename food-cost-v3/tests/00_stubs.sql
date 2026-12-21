-- food-cost-v3/tests/00_stubs.sql - CI stubs - FINAL harness
-- للاختبارات فقط - لا تشغله على Staging ولا Production

-- 1. Roles
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then
    create role service_role nologin;
  end if;
end $$;

-- 2. Extension
create extension if not exists pgcrypto;

-- 3. auth.uid()
create schema if not exists auth;
create or replace function auth.uid() returns uuid language plpgsql volatile as $$
declare v text;
begin
  v := current_setting('test.auth_uid', true);
  if v is null or v = '' then return null; end if;
  return v::uuid;
exception when others then return null;
end $$;

-- 3A. auth.users stub - CI only
-- Required by patch-05 foreign key public.members.user_id -> auth.users(id).
create table if not exists auth.users (
  id uuid primary key,
  email text unique,
  created_at timestamptz not null default now()
);

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'admin@test.local'),
  ('22222222-2222-2222-2222-222222222222', 'chef@test.local'),
  ('33333333-3333-3333-3333-333333333333', 'cook@test.local'),
  ('c1000000-0000-0000-0000-00000000000a', 'chef-a@test.local'),
  ('c2000000-0000-0000-0000-00000000000a', 'cook-a@test.local'),
  ('c3000000-0000-0000-0000-00000000000b', 'chef-b@test.local'),
  ('c4000000-0000-0000-0000-00000000000c', 'outsider@test.local')
on conflict (id) do nothing;

revoke all on table auth.users from public, anon, authenticated;
grant select on table auth.users to service_role;

-- 4. test schema
create schema if not exists test;
grant usage, create on schema test to anon, authenticated, service_role;
grant all on all tables in schema test to anon, authenticated, service_role;
alter default privileges in schema test grant all on tables to anon, authenticated, service_role;
grant usage, select on all sequences in schema test to anon, authenticated, service_role;
alter default privileges in schema test grant usage, select on sequences to anon, authenticated, service_role;

-- 5. login / logout
-- IMPORTANT: login/logout must switch the actual PostgreSQL role,
-- not only auth.uid(). Otherwise RLS and table/function grants are
-- bypassed because the session remains postgres.
-- SET ROLE persists for the session; SET LOCAL ROLE also overrides any
-- previous SET LOCAL ROLE inside an explicit transaction or DO block.
create or replace function test.login(p_user_id uuid) returns void language plpgsql volatile as $$
begin
  execute 'reset role';
  perform set_config('test.auth_uid', p_user_id::text, false);
  execute 'set role authenticated';
  execute 'set local role authenticated';
end $$;
create or replace function test.login(p_user_id text) returns void language plpgsql volatile as $$
begin
  execute 'reset role';
  perform set_config('test.auth_uid', p_user_id, false);
  execute 'set role authenticated';
  execute 'set local role authenticated';
end $$;
create or replace function test.logout() returns void language plpgsql volatile as $$
begin
  execute 'reset role';
  perform set_config('test.auth_uid', '', false);
  execute 'set role anon';
  execute 'set local role anon';
end $$;

-- 6. Harness tables
create table if not exists test.results (
  key text primary key,
  value text,
  created_at timestamptz not null default now()
);
create table if not exists test.checks (
  id bigint generated always as identity primary key,
  name text not null,
  passed boolean not null,
  message text,
  created_at timestamptz not null default now()
);

-- 7. put / get
create or replace function test.put(p_key text, p_value text) returns void language plpgsql volatile as $$
begin
  insert into test.results(key, value) values (p_key, p_value)
  on conflict (key) do update set value = excluded.value, created_at = now();
end $$;
create or replace function test.put(p_key text, p_value integer) returns void language plpgsql volatile as $$
begin perform test.put(p_key, p_value::text); end $$;
create or replace function test.put(p_key text, p_value numeric) returns void language plpgsql volatile as $$
begin perform test.put(p_key, p_value::text); end $$;
create or replace function test.put(p_key text, p_value boolean) returns void language plpgsql volatile as $$
begin perform test.put(p_key, p_value::text); end $$;
create or replace function test.put(p_key text, p_value uuid) returns void language plpgsql volatile as $$
begin perform test.put(p_key, p_value::text); end $$;
create or replace function test.get(p_key text) returns text language sql volatile as $$
  select value from test.results where key = p_key
$$;

-- 8. test.ok
create or replace function test.ok(p_name text, p_passed boolean) returns void language plpgsql volatile as $$
begin insert into test.checks(name, passed) values (p_name, coalesce(p_passed, false)); end $$;
create or replace function test.ok(p_name text, p_passed boolean, p_message text) returns void language plpgsql volatile as $$
begin insert into test.checks(name, passed, message) values (p_name, coalesce(p_passed, false), p_message); end $$;

-- 9. Aliases
create or replace function test.check(p_name text, p_passed boolean, p_message text default null) returns void language plpgsql volatile as $$
begin perform test.ok(p_name, p_passed, p_message); end $$;
create or replace function test.assert(p_condition boolean, p_message text) returns void language plpgsql volatile as $$
begin perform test.ok(p_message, p_condition); end $$;
create or replace function test.assert(p_name text, p_condition boolean) returns void language plpgsql volatile as $$
begin perform test.ok(p_name, p_condition); end $$;
create or replace function test.eq(p_name text, p_expected text, p_actual text) returns void language plpgsql volatile as $$
begin
  perform test.ok(
    p_name,
    p_expected is not distinct from p_actual,
    'expected=' || coalesce(p_expected,'NULL') || ' actual=' || coalesce(p_actual,'NULL')
  );
end $$;
create or replace function test.eq(p_name text, p_expected integer, p_actual integer) returns void language plpgsql volatile as $$
begin perform test.ok(p_name, p_expected is not distinct from p_actual); end $$;
create or replace function test.eq(p_name text, p_expected numeric, p_actual numeric) returns void language plpgsql volatile as $$
begin perform test.ok(p_name, p_expected is not distinct from p_actual); end $$;
create or replace function test.fail(p_name text, p_message text default null) returns void language plpgsql volatile as $$
begin perform test.ok(p_name, false, p_message); end $$;
create or replace function test.pass(p_name text) returns void language plpgsql volatile as $$
begin perform test.ok(p_name, true); end $$;
create or replace function test.note(p_message text) returns void language plpgsql volatile as $$
begin raise notice '%', p_message; end $$;
create or replace function test.info(p_message text) returns void language plpgsql volatile as $$
begin raise notice '%', p_message; end $$;

-- 10. Summary
create or replace function test.summary() returns text language plpgsql volatile as $$
declare v_total int; v_failed int;
begin
  select count(*), count(*) filter (where not passed) into v_total, v_failed from test.checks;
  raise notice 'total=% failed=%', v_total, v_failed;
  return 'total=' || v_total || ' failed=' || v_failed;
end $$;

-- 11. test.throws
create or replace function test.throws(p_name text, p_sql text, p_pattern text) returns void language plpgsql volatile as $$
declare v_msg text;
begin
  begin
    execute p_sql;
    perform test.ok(p_name, false, 'expected error like ' || coalesce(p_pattern,'') || ' but no error was thrown');
  exception when others then
    v_msg := sqlerrm;
    perform test.ok(p_name, v_msg like coalesce(p_pattern, '%'), 'got: ' || v_msg || ' expected like: ' || coalesce(p_pattern,'%'));
  end;
end $$;
create or replace function test.throws(p_name text, p_sql text) returns void language plpgsql volatile as $$
begin perform test.throws(p_name, p_sql, '%'); end $$;
create or replace function test.not_throws(p_name text, p_sql text) returns void language plpgsql volatile as $$
declare v_msg text;
begin
  begin
    execute p_sql;
    perform test.ok(p_name, true);
  exception when others then
    v_msg := sqlerrm;
    perform test.ok(p_name, false, 'unexpected error: ' || v_msg);
  end;
end $$;
create or replace function test.expect_error(p_name text, p_sql text, p_pattern text) returns void language plpgsql volatile as $$
begin perform test.throws(p_name, p_sql, p_pattern); end $$;
create or replace function test.is_null(p_name text, p_value text) returns void language plpgsql volatile as $$
begin perform test.ok(p_name, p_value is null); end $$;
create or replace function test.not_null(p_name text, p_value text) returns void language plpgsql volatile as $$
begin perform test.ok(p_name, p_value is not null); end $$;
create or replace function test.is_true(p_name text, p_value boolean) returns void language plpgsql volatile as $$
begin perform test.ok(p_name, coalesce(p_value,false)); end $$;
create or replace function test.is_false(p_name text, p_value boolean) returns void language plpgsql volatile as $$
begin perform test.ok(p_name, not coalesce(p_value,true)); end $$;

-- 12. test.admin / chef / cook
-- admin restores the session role (postgres in CI) for setup work.
create or replace function test.admin() returns uuid language plpgsql volatile as $$
declare v uuid := '11111111-1111-1111-1111-111111111111'::uuid;
begin
  execute 'reset role';
  execute 'set local role none';
  perform set_config('test.auth_uid', v::text, false);
  perform test.put('admin', v::text);
  return v;
end $$;
create or replace function test.chef() returns uuid language plpgsql volatile as $$
declare v uuid := '22222222-2222-2222-2222-222222222222'::uuid;
begin perform set_config('test.auth_uid', v::text, false); perform test.put('chef', v::text); return v; end $$;
create or replace function test.cook() returns uuid language plpgsql volatile as $$
declare v uuid := '33333333-3333-3333-3333-333333333333'::uuid;
begin perform set_config('test.auth_uid', v::text, false); perform test.put('cook', v::text); return v; end $$;
create or replace function test.admin_id() returns uuid language sql volatile as $$
  select '11111111-1111-1111-1111-111111111111'::uuid
$$;
create or replace function test.chef_id() returns uuid language sql volatile as $$
  select '22222222-2222-2222-2222-222222222222'::uuid
$$;
create or replace function test.cook_id() returns uuid language sql volatile as $$
  select '33333333-3333-3333-3333-333333333333'::uuid
$$;
create or replace function test.as_admin() returns uuid language plpgsql volatile as $$
begin return test.admin(); end $$;
create or replace function test.as_chef() returns uuid language plpgsql volatile as $$
begin return test.chef(); end $$;
create or replace function test.as_cook() returns uuid language plpgsql volatile as $$
begin return test.cook(); end $$;
create or replace function test.user(p_role text) returns uuid language plpgsql volatile as $$
begin
  if lower(p_role) = 'admin' then return test.admin(); end if;
  if lower(p_role) = 'cook' then return test.cook(); end if;
  return test.chef();
end $$;

-- 13. test.id
create or replace function test.id(p_key text) returns uuid language plpgsql volatile as $$
declare v text; v_uuid uuid;
begin
  select value into v from test.results where key = p_key;
  if v is not null and v <> '' then
    begin return v::uuid; exception when others then null; end;
  end if;
  v_uuid := gen_random_uuid();
  perform test.put(p_key, v_uuid::text);
  return v_uuid;
end $$;
create or replace function test.id(p_key text, p_value uuid) returns uuid language plpgsql volatile as $$
begin perform test.put(p_key, p_value::text); return p_value; end $$;
create or replace function test.uuid(p_key text) returns uuid language plpgsql volatile as $$
begin return test.id(p_key); end $$;
create or replace function test.get_id(p_key text) returns uuid language plpgsql volatile as $$
begin return test.id(p_key); end $$;
create or replace function test.get_uuid(p_key text) returns uuid language plpgsql volatile as $$
begin return test.id(p_key); end $$;
create or replace function test.get_uuid(p_key text, p_default uuid) returns uuid language plpgsql volatile as $$
declare v text;
begin
  select value into v from test.results where key = p_key;
  if v is not null and v <> '' then return v::uuid; end if;
  return p_default;
end $$;

-- 14. AUTO-FIX for old 05_fixtures double-run: dedupe kitchens + members
create or replace function test.kitchens_dedupe_fn() returns trigger language plpgsql as $$
begin
  if exists (select 1 from kitchens where id = NEW.id) then return null; end if;
  return NEW;
end $$;
create or replace function test.members_dedupe_fn() returns trigger language plpgsql as $$
begin
  if exists (select 1 from members where kitchen_id = NEW.kitchen_id and user_id = NEW.user_id) then return null; end if;
  return NEW;
end $$;
create or replace function test.kitchen_members_dedupe_fn() returns trigger language plpgsql as $$
begin
  if exists (select 1 from kitchen_members where kitchen_id = NEW.kitchen_id and user_id = NEW.user_id) then return null; end if;
  return NEW;
end $$;
create or replace function test.fc3_kitchen_members_dedupe_fn() returns trigger language plpgsql as $$
begin
  if exists (select 1 from fc3_kitchen_members where kitchen_id = NEW.kitchen_id and user_id = NEW.user_id) then return null; end if;
  return NEW;
end $$;
create or replace function test.evt_dedupe() returns event_trigger language plpgsql as $$
declare r record;
begin
  for r in select * from pg_event_trigger_ddl_commands()
           where command_tag in ('CREATE TABLE', 'CREATE TABLE AS')
  loop
    if r.object_identity = 'public.kitchens' or r.object_identity like '%.kitchens' then
      begin
        execute 'CREATE TRIGGER kitchens_dedupe_trg BEFORE INSERT ON kitchens FOR EACH ROW EXECUTE FUNCTION test.kitchens_dedupe_fn()';
      exception when duplicate_object then null;
      end;
    elsif r.object_identity = 'public.members' or r.object_identity like '%.members' then
      begin
        execute 'CREATE TRIGGER members_dedupe_trg BEFORE INSERT ON members FOR EACH ROW EXECUTE FUNCTION test.members_dedupe_fn()';
      exception when duplicate_object then null;
      end;
    elsif r.object_identity = 'public.kitchen_members' then
      begin
        execute 'CREATE TRIGGER kitchen_members_dedupe_trg BEFORE INSERT ON kitchen_members FOR EACH ROW EXECUTE FUNCTION test.kitchen_members_dedupe_fn()';
      exception when duplicate_object then null;
      end;
    elsif r.object_identity = 'public.fc3_kitchen_members' then
      begin
        execute 'CREATE TRIGGER fc3_kitchen_members_dedupe_trg BEFORE INSERT ON fc3_kitchen_members FOR EACH ROW EXECUTE FUNCTION test.fc3_kitchen_members_dedupe_fn()';
      exception when duplicate_object then null;
      end;
    end if;
  end loop;
end $$;
drop event trigger if exists test_dedupe_evt;
create event trigger test_dedupe_evt on ddl_command_end
  when tag in ('CREATE TABLE', 'CREATE TABLE AS')
  execute function test.evt_dedupe();

-- Grants
grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
grant usage on schema public to anon, authenticated, service_role;
grant usage on schema test to anon, authenticated, service_role;
grant select, insert, update, delete on table test.results to anon, authenticated, service_role;
grant select, insert, update, delete on table test.checks to anon, authenticated, service_role;
grant usage, select on all sequences in schema test to anon, authenticated, service_role;
grant execute on function test.login(uuid) to anon, authenticated, service_role;
grant execute on function test.login(text) to anon, authenticated, service_role;
grant execute on function test.logout() to anon, authenticated, service_role;
grant execute on function test.put(text, text) to anon, authenticated, service_role;
grant execute on function test.put(text, integer) to anon, authenticated, service_role;
grant execute on function test.put(text, numeric) to anon, authenticated, service_role;
grant execute on function test.put(text, boolean) to anon, authenticated, service_role;
grant execute on function test.put(text, uuid) to anon, authenticated, service_role;
grant execute on function test.get(text) to anon, authenticated, service_role;
grant execute on function test.ok(text, boolean) to anon, authenticated, service_role;
grant execute on function test.ok(text, boolean, text) to anon, authenticated, service_role;
grant execute on function test.check(text, boolean, text) to anon, authenticated, service_role;
grant execute on function test.assert(boolean, text) to anon, authenticated, service_role;
grant execute on function test.assert(text, boolean) to anon, authenticated, service_role;
grant execute on function test.eq(text, text, text) to anon, authenticated, service_role;
grant execute on function test.eq(text, integer, integer) to anon, authenticated, service_role;
grant execute on function test.eq(text, numeric, numeric) to anon, authenticated, service_role;
grant execute on function test.fail(text, text) to anon, authenticated, service_role;
grant execute on function test.pass(text) to anon, authenticated, service_role;
grant execute on function test.note(text) to anon, authenticated, service_role;
grant execute on function test.info(text) to anon, authenticated, service_role;
grant execute on function test.summary() to anon, authenticated, service_role;
grant execute on function test.throws(text, text, text) to anon, authenticated, service_role;
grant execute on function test.throws(text, text) to anon, authenticated, service_role;
grant execute on function test.not_throws(text, text) to anon, authenticated, service_role;
grant execute on function test.expect_error(text, text, text) to anon, authenticated, service_role;
grant execute on function test.is_null(text, text) to anon, authenticated, service_role;
grant execute on function test.not_null(text, text) to anon, authenticated, service_role;
grant execute on function test.is_true(text, boolean) to anon, authenticated, service_role;
grant execute on function test.is_false(text, boolean) to anon, authenticated, service_role;
grant execute on function test.admin() to anon, authenticated, service_role;
grant execute on function test.chef() to anon, authenticated, service_role;
grant execute on function test.cook() to anon, authenticated, service_role;
grant execute on function test.admin_id() to anon, authenticated, service_role;
grant execute on function test.chef_id() to anon, authenticated, service_role;
grant execute on function test.cook_id() to anon, authenticated, service_role;
grant execute on function test.as_admin() to anon, authenticated, service_role;
grant execute on function test.as_chef() to anon, authenticated, service_role;
grant execute on function test.as_cook() to anon, authenticated, service_role;
grant execute on function test.user(text) to anon, authenticated, service_role;
grant execute on function test.id(text) to anon, authenticated, service_role;
grant execute on function test.id(text, uuid) to anon, authenticated, service_role;
grant execute on function test.uuid(text) to anon, authenticated, service_role;
grant execute on function test.get_id(text) to anon, authenticated, service_role;
grant execute on function test.get_uuid(text) to anon, authenticated, service_role;
grant execute on function test.get_uuid(text, uuid) to anon, authenticated, service_role;
