-- 00_stubs - SUPABASE VERSION (for Staging only)
-- Run BEFORE fc-schema-v3-final.sql, on Staging only.
-- NOTE: Supabase already has auth schema + anon/authenticated roles, so we skip those.

create schema if not exists test;

create table if not exists test.results (id serial primary key, name text not null, ok boolean not null, detail text);
create table if not exists test.ctx (k text primary key, v text not null);

grant usage on schema test to anon, authenticated;
grant select, insert on test.results to authenticated;
grant usage on sequence test.results_id_seq to authenticated;
grant select, insert, update on test.ctx to authenticated;

create or replace function test.ok(p_name text, p_cond boolean, p_detail text default null) returns void
language plpgsql as $$ begin
  insert into test.results(name, ok, detail) values (p_name, coalesce(p_cond, false), p_detail); end $$;

create or replace function test.eq(p_name text, p_actual numeric, p_expected numeric) returns void
language plpgsql as $$ begin
  insert into test.results(name, ok, detail)
  values (p_name, p_actual = p_expected, 'actual=' || coalesce(p_actual::text,'null') || ' expected=' || p_expected::text); end $$;

create or replace function test.throws(p_name text, p_sql text, p_like text default '%') returns void
language plpgsql as $$ begin
  begin
    execute p_sql;
    insert into test.results(name, ok, detail) values (p_name, false, 'no error raised');
  exception when others then
    insert into test.results(name, ok, detail) values (p_name, sqlerrm like p_like, sqlerrm);
  end;
end $$;

create or replace function test.put(p_k text, p_v text) returns void language plpgsql as $$ begin
  insert into test.ctx values (p_k, p_v) on conflict (k) do update set v = excluded.v; end $$;

create or replace function test.id(p_k text) returns uuid language sql as $$ select v::uuid from test.ctx where k = p_k $$;

create or replace function test.num(p_sql text) returns numeric language plpgsql as $$
declare v numeric; begin execute p_sql into v; return v; end $$;

create or replace function test.login(p_user uuid) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claim.sub', p_user::text, false);
  execute 'reset role'; execute 'set role authenticated'; end $$;

create or replace function test.admin() returns void language plpgsql as $$ begin
  execute 'reset role'; perform set_config('request.jwt.claim.sub', '', false); end $$;
