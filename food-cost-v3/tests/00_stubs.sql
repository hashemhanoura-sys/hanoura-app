-- food-cost-v3/tests/00_stubs.sql - CI stubs for Supabase-only objects
-- FIXED v3: + test.login(uuid) helper + auth.uid() reads from test session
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

-- auth.uid() reads the user set by test.login() - returns NULL if no one logged in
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

-- 6. FIXED: test.login / test.logout helpers used by 10_functional.sql etc.
-- Usage in tests: PERFORM test.login(chef); ... PERFORM test.logout();
create or replace function test.login(p_user_id uuid) returns void language plpgsql volatile as $$
begin
  perform set_config('test.auth_uid', p_user_id::text, false);
end $$;

create or replace function test.logout() returns void language plpgsql volatile as $$
begin
  perform set_config('test.auth_uid', '', false);
end $$;

-- Some test suites also use test.login with text, keep an overload
create or replace function test.login(p_user_id text) returns void language plpgsql volatile as $$
begin
  perform set_config('test.auth_uid', p_user_id, false);
end $$;

grant usage on schema test to anon, authenticated, service_role;
grant execute on function test.login(uuid) to anon, authenticated, service_role;
grant execute on function test.login(text) to anon, authenticated, service_role;
grant execute on function test.logout() to anon, authenticated, service_role;
