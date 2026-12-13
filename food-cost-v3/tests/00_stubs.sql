-- food-cost-v3/tests/00_stubs.sql - CI stubs for Supabase-only objects
-- FIXED v2: creates anon / authenticated / service_role + schema test (needed by 05_fixtures.sql)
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

-- 3. auth schema + auth.uid() stub
create schema if not exists auth;
create or replace function auth.uid() returns uuid language sql stable as $$ select null::uuid $$;
grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;

-- 4. Make sure public schema is usable in CI
grant usage on schema public to anon, authenticated, service_role;

-- 5. FIXED: test schema for fixtures (05_fixtures.sql expects schema "test")
create schema if not exists test;
grant usage, create on schema test to anon, authenticated, service_role;
grant all on all tables in schema test to anon, authenticated, service_role;
alter default privileges in schema test grant all on tables to anon, authenticated, service_role;
