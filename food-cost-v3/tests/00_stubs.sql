-- food-cost-v3/tests/00_stubs.sql - CI stubs for Supabase-only objects
-- FIXED v4: + test.login + test.put/test.get harness + auth.uid() from session
-- للاختبارات فقط - لا تشغله على Staging ولا Production

-- 1. Create Supabase roles if they do not exist
do $$ begin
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

-- 2. Extensions needed by schema (gen_random_uuid)
create extension if not exists pgcrypto;

-- 3. auth schema + auth.uid() that reads test session
create schema if not exists auth;
create or replace function auth.uid() returns uuid language plpgsql volatile as $$
declare v text;
begin
  v := current_setting('test.auth_uid', true);
  if v is null or v = '' then return null; end if;
  return v::uuid;
exception when others then return null;
end $$;
grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;

-- 4. Make sure public schema is usable in CI
grant usage on schema public to anon, authenticated, service_role;

-- 5. test schema for fixtures (05_fixtures.sql expects schema "test")
create schema if not exists test;
grant usage, create on schema test to anon, authenticated, service_role;
grant all on all tables in schema test to anon, authenticated, service_role;
alter default privileges in schema test grant all on tables to anon, authenticated, service_role;

-- 6. test.login / test.logout helpers used by 10_functional.sql etc.
create or replace function test.login(p_user_id uuid) returns void language plpgsql volatile as $$
begin
  perform set_config('test.auth_uid', p_user_id::text, false);
end $$;
create or replace function test.logout() returns void language plpgsql volatile as $$
begin
  perform set_config('test.auth_uid', '', false);
end $$;
create or replace function test.login(p_user_id text) returns void language plpgsql volatile as $$
begin
  perform set_config('test.auth_uid', p_user_id, false);
end $$;
grant execute on function test.login(uuid) to anon, authenticated, service_role;
grant execute on function test.login(text) to anon, authenticated, service_role;
grant execute on function test.logout() to anon, authenticated, service_role;

-- 7. FIXED: test harness - test.put / test.get / test.check used by all test files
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

create or replace function test.put(p_key text, p_value text) returns void language plpgsql volatile as $$
begin
  insert into test.results(key, value) values (p_key, p_value)
  on conflict (key) do update set value = excluded.value, created_at = now();
end $$;

create or replace function test.put(p_key text, p_value integer) returns void language plpgsql volatile as $$
begin
  perform test.put(p_key, p_value::text);
end $$;

create or replace function test.put(p_key text, p_value numeric) returns void language plpgsql volatile as $$
begin
  perform test.put(p_key, p_value::text);
end $$;

create or replace function test.put(p_key text, p_value boolean) returns void language plpgsql volatile as $$
begin
  perform test.put(p_key, p_value::text);
end $$;

create or replace function test.get(p_key text) returns text language sql volatile as $$
  select value from test.results where key = p_key
$$;

create or replace function test.check(p_name text, p_passed boolean, p_message text default null) returns void language plpgsql volatile as $$
begin
  insert into test.checks(name, passed, message) values (p_name, p_passed, p_message);
  if not p_passed then raise exception 'CHECK FAILED: % %', p_name, coalesce(p_message, '');
  end if;
end $$;

create or replace function test.assert(p_condition boolean, p_message text) returns void language plpgsql volatile as $$
begin
  if not coalesce(p_condition, false) then raise exception 'ASSERT FAILED: %', p_message; end if;
end $$;

grant usage on schema test to anon, authenticated, service_role;
grant select, insert, update, delete on table test.results to anon, authenticated, service_role;
grant select, insert, update, delete on table test.checks to anon, authenticated, service_role;
grant execute on function test.put(text, text) to anon, authenticated, service_role;
grant execute on function test.put(text, integer) to anon, authenticated, service_role;
grant execute on function test.put(text, numeric) to anon, authenticated, service_role;
grant execute on function test.put(text, boolean) to anon, authenticated, service_role;
grant execute on function test.get(text) to anon, authenticated, service_role;
grant execute on function test.check(text, boolean, text) to anon, authenticated, service_role;
grant execute on function test.assert(boolean, text) to anon, authenticated, service_role;
