-- ============================================================
-- Hanoura Kitchen Pro - Food Cost V3 - STAGING SEED
--
-- STATUS: written for review. NOT EXECUTED anywhere.
-- For the SEPARATE STAGING Supabase project ONLY. NEVER run on production.
--
-- Required order on the staging project:
--  1. Create the legacy tables public.kitchens / public.members (structure only).
--  2. Apply fc-schema-v3-final.sql, then patch-01, then patch-02.
--  3. In the staging Dashboard (Authentication > Users) create these six
--     accounts yourself, with passwords that are NOT used in production, and
--     with email auto-confirm enabled (or confirm them manually):
--        fc3chef@hanoura.example.com      -> chef, kitchen A
--        fc3cook@hanoura.example.com      -> cook, kitchen A
--        fc3chefb@hanoura.example.com     -> chef, kitchen B
--        fc3cookb@hanoura.example.com     -> cook, kitchen B
--        fc3chefc@hanoura.example.com     -> chef, kitchen C (INACTIVE)
--        fc3nomember@hanoura.example.com  -> NO members row at all
--  4. Run this file.
--
-- Facts used (confirmed by you): kitchens(id uuid, name text, active boolean),
-- members(user_id uuid, role text, kitchen_id uuid). Nothing else about these
-- tables is assumed: if they have other NOT NULL columns without defaults, or
-- constraints I have not seen, an insert will fail loudly rather than be
-- worked around. Re-running is safe (rows are inserted only when absent).
--
-- Only V3 roles are seeded: chef and cook. No store, no empty or NULL role.
-- The "no membership" case is an Auth account with NO row in members.
-- Kitchen ids below are synthetic and unrelated to any real kitchen.
-- No V3 business data is inserted here; items, recipes, purchases and so on
-- are created by the role tests through the secured RPCs.
--
-- Expected fc3_my_membership() results, once logged in as each account:
--   fc3chef      -> (A, chef)         fc3cook      -> (A, cook)
--   fc3chefb     -> (B, chef)         fc3cookb     -> (B, cook)
--   fc3chefc     -> no rows (kitchen C is inactive)
--   fc3nomember  -> no rows
-- ============================================================

begin;

-- ------------------------------------------------------------
-- 0. Guards: refuse to run anywhere that is not the empty staging project.
-- ------------------------------------------------------------
do $$
declare v_other text; v_missing text; v_unconfirmed text;
begin
  if to_regclass('public.kitchens') is null or to_regclass('public.members') is null then
    raise exception 'public.kitchens and public.members must exist first';
  end if;

  select string_agg(k.id::text, ', ') into v_other
  from public.kitchens k
  where k.id not in ('00000000-0000-4000-8000-0000000000a1'::uuid,
                     '00000000-0000-4000-8000-0000000000b1'::uuid,
                     '00000000-0000-4000-8000-0000000000c1'::uuid);
  if v_other is not null then
    raise exception 'Refusing to run: kitchens contains rows that are not staging test kitchens (%). This seed is for an empty staging project only.', v_other;
  end if;

  select string_agg(distinct m.kitchen_id::text, ', ') into v_other
  from public.members m
  where m.kitchen_id not in ('00000000-0000-4000-8000-0000000000a1'::uuid,
                             '00000000-0000-4000-8000-0000000000b1'::uuid,
                             '00000000-0000-4000-8000-0000000000c1'::uuid);
  if v_other is not null then
    raise exception 'Refusing to run: members references kitchens that are not staging test kitchens (%).', v_other;
  end if;

  select string_agg(e, ', ') into v_missing
  from unnest(array[
    'fc3chef@hanoura.example.com','fc3cook@hanoura.example.com',
    'fc3chefb@hanoura.example.com','fc3cookb@hanoura.example.com',
    'fc3chefc@hanoura.example.com','fc3nomember@hanoura.example.com']) as e
  where not exists (select 1 from auth.users u where u.email = e);
  if v_missing is not null then
    raise exception 'Create these Auth users first (Dashboard > Authentication > Users): %', v_missing;
  end if;

  select string_agg(u.email, ', ') into v_unconfirmed
  from auth.users u
  where u.email like 'fc3%@hanoura.example.com' and u.email_confirmed_at is null;
  if v_unconfirmed is not null then
    raise warning 'These test accounts are not email-confirmed and may be unable to sign in: %', v_unconfirmed;
  end if;
end $$;

-- ------------------------------------------------------------
-- 1. Test kitchens (synthetic ids; C is inactive on purpose).
-- ------------------------------------------------------------
insert into public.kitchens (id, name, active)
select v.id, v.name, v.active
from (values
  ('00000000-0000-4000-8000-0000000000a1'::uuid, 'FC3 Test Kitchen A', true),
  ('00000000-0000-4000-8000-0000000000b1'::uuid, 'FC3 Test Kitchen B', true),
  ('00000000-0000-4000-8000-0000000000c1'::uuid, 'FC3 Test Kitchen C (inactive)', false)
) as v(id, name, active)
where not exists (select 1 from public.kitchens k where k.id = v.id);

-- ------------------------------------------------------------
-- 2. Memberships (chef / cook only). The nomember account gets none.
-- A user who already has any members row is left untouched; the
-- verification below then fails if that row differs from the plan.
-- ------------------------------------------------------------
create temporary table fc3_seed_members (
  email text not null, kitchen_id uuid not null, role text not null
) on commit drop;

insert into fc3_seed_members (email, kitchen_id, role) values
  ('fc3chef@hanoura.example.com',  '00000000-0000-4000-8000-0000000000a1', 'chef'),
  ('fc3cook@hanoura.example.com',  '00000000-0000-4000-8000-0000000000a1', 'cook'),
  ('fc3chefb@hanoura.example.com', '00000000-0000-4000-8000-0000000000b1', 'chef'),
  ('fc3cookb@hanoura.example.com', '00000000-0000-4000-8000-0000000000b1', 'cook'),
  ('fc3chefc@hanoura.example.com', '00000000-0000-4000-8000-0000000000c1', 'chef');

insert into public.members (user_id, role, kitchen_id)
select u.id, s.role, s.kitchen_id
from fc3_seed_members s
join auth.users u on u.email = s.email
where not exists (select 1 from public.members m where m.user_id = u.id);

-- ------------------------------------------------------------
-- 3. Verification: abort (and roll back) if the result differs from the plan.
-- ------------------------------------------------------------
do $$
declare v_bad text;
begin
  -- Kitchens exist exactly as planned.
  select string_agg(v.id::text, ', ') into v_bad
  from (values
    ('00000000-0000-4000-8000-0000000000a1'::uuid, true),
    ('00000000-0000-4000-8000-0000000000b1'::uuid, true),
    ('00000000-0000-4000-8000-0000000000c1'::uuid, false)) as v(id, active)
  where not exists (select 1 from public.kitchens k where k.id = v.id and k.active is v.active);
  if v_bad is not null then
    raise exception 'Test kitchens differ from the plan: %', v_bad;
  end if;

  -- Every planned membership exists exactly once with the planned role.
  select string_agg(s.email, ', ') into v_bad
  from fc3_seed_members s
  where (select count(*) from public.members m join auth.users u on u.id = m.user_id
         where u.email = s.email and m.kitchen_id = s.kitchen_id and m.role = s.role) <> 1
     or (select count(*) from public.members m join auth.users u on u.id = m.user_id
         where u.email = s.email) <> 1;
  if v_bad is not null then
    raise exception 'Membership differs from the plan (missing, duplicated or different) for: %', v_bad;
  end if;

  -- The no-membership account must have no members row.
  if exists (select 1 from public.members m join auth.users u on u.id = m.user_id
             where u.email = 'fc3nomember@hanoura.example.com') then
    raise exception 'fc3nomember must have no members row; remove it manually';
  end if;

  -- No seeded role other than chef / cook.
  if exists (select 1 from public.members m join auth.users u on u.id = m.user_id
             where u.email like 'fc3%@hanoura.example.com'
               and m.role is distinct from 'chef' and m.role is distinct from 'cook') then
    raise exception 'A test account has a role other than chef or cook';
  end if;
end $$;

commit;
