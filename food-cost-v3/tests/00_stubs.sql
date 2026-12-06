-- Staging stubs: emulate the parts of Supabase the schema depends on.
-- Run BEFORE fc-schema-v3-final.sql, on an empty throw-away database only.
\set ON_ERROR_STOP on
create schema if not exists auth;
create or replace function auth.uid() returns uuid language sql stable as
$$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;

do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
end $$;
grant usage on schema public, auth to anon, authenticated;
-- Supabase grants EXECUTE on new public functions to anon/authenticated by default;
-- reproduce that so the schema's explicit revokes are really exercised.
alter default privileges in schema public grant execute on functions to anon, authenticated;

create table public.kitchens (id uuid primary key default gen_random_uuid(), name text not null,
                              active boolean not null default true);
create table public.members (kitchen_id uuid not null references public.kitchens(id), user_id uuid not null,
                             role text not null, primary key (kitchen_id, user_id));

create schema test;
create table test.results (id serial primary key, name text not null, ok boolean not null, detail text);
create table test.ctx (k text primary key, v text not null);
grant usage on schema test to anon, authenticated;
grant select, insert on test.results to authenticated;
grant usage on sequence test.results_id_seq to authenticated;
grant select, insert, update on test.ctx to authenticated;

create function test.ok(p_name text, p_cond boolean, p_detail text default null) returns void
language plpgsql as $$ begin
  insert into test.results(name, ok, detail) values (p_name, coalesce(p_cond, false), p_detail); end $$;
create function test.eq(p_name text, p_actual numeric, p_expected numeric) returns void
language plpgsql as $$ begin
  insert into test.results(name, ok, detail)
  values (p_name, p_actual = p_expected, 'actual=' || coalesce(p_actual::text,'null') || ' expected=' || p_expected::text); end $$;
create function test.throws(p_name text, p_sql text, p_like text default '%') returns void
language plpgsql as $$ begin
  begin
    execute p_sql;
    insert into test.results(name, ok, detail) values (p_name, false, 'no error raised');
  exception when others then
    insert into test.results(name, ok, detail) values (p_name, sqlerrm like p_like, sqlerrm);
  end;
end $$;
create function test.put(p_k text, p_v text) returns void language plpgsql as $$ begin
  insert into test.ctx values (p_k, p_v) on conflict (k) do update set v = excluded.v; end $$;
create function test.id(p_k text) returns uuid language sql as $$ select v::uuid from test.ctx where k = p_k $$;
create function test.num(p_sql text) returns numeric language plpgsql as $$
declare v numeric; begin execute p_sql into v; return v; end $$;
create function test.login(p_user uuid) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claim.sub', p_user::text, false);
  execute 'reset role'; execute 'set role authenticated'; end $$;
create function test.admin() returns void language plpgsql as $$ begin
  execute 'reset role'; perform set_config('request.jwt.claim.sub', '', false); end $$;
