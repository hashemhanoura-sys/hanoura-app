-- ============================================================
-- Hanoura Kitchen Pro - Food Cost V3 - PATCH 02: fc3_my_membership()
--
-- STATUS: written for review. NOT EXECUTED anywhere.
-- Run ONLY on the separate staging Supabase project, AFTER
-- fc-schema-v3-final.sql and patch-01 have been applied.
-- NEVER run on the production project.
--
-- Purpose: lets the V3 UI learn the CURRENT user's kitchen and V3 role
-- without depending on RLS policies of public.members.
--
-- Safety properties:
--  * Takes NO parameters, so a caller cannot ask about another user.
--  * Filters on auth.uid() inside the function; the caller cannot influence it.
--  * Returns only V3 roles (chef, cook) of ACTIVE kitchens, the same
--    conditions fc3_role() enforces. 'store' and any other value never appear.
--  * Returns no cost, price or other kitchen's data.
--  * EXECUTE granted to authenticated only; revoked from PUBLIC and anon.
--
-- It does not touch the legacy login flow or the members table itself.
-- Assumes only the columns confirmed so far:
--   public.members(user_id uuid, role text, kitchen_id uuid)
--   public.kitchens(id uuid, name text, active boolean)
-- ============================================================

begin;

do $$
begin
  if to_regclass('public.members') is null or to_regclass('public.kitchens') is null
     or to_regprocedure('public.fc3_role(uuid)') is null then
    raise exception 'Apply fc-schema-v3-final.sql and patch-01 first';
  end if;
end $$;

create or replace function public.fc3_my_membership()
returns table (kitchen_id uuid, role text)
language sql stable security definer set search_path = ''
as $$
  select m.kitchen_id, m.role
  from public.members m
  join public.kitchens k on k.id = m.kitchen_id
  where m.user_id = auth.uid()
    and k.active is true
    and m.role in ('chef','cook')
$$;

revoke all on function public.fc3_my_membership() from public, anon, authenticated;
grant execute on function public.fc3_my_membership() to authenticated;

-- Post-conditions: fail the whole patch if the safety properties do not hold.
do $$
declare p pg_catalog.pg_proc%rowtype;
begin
  select * into p from pg_catalog.pg_proc
  where oid = 'public.fc3_my_membership()'::regprocedure;
  if p.pronargs <> 0 then
    raise exception 'fc3_my_membership must take no parameters';
  end if;
  if not p.prosecdef then
    raise exception 'fc3_my_membership must be SECURITY DEFINER';
  end if;
  if has_function_privilege('anon', 'public.fc3_my_membership()', 'execute') then
    raise exception 'anon can execute fc3_my_membership';
  end if;
  if not has_function_privilege('authenticated', 'public.fc3_my_membership()', 'execute') then
    raise exception 'authenticated cannot execute fc3_my_membership';
  end if;
end $$;

commit;
