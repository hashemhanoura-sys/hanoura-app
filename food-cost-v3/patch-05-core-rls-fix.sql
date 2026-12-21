-- Hanoura Kitchen Pro - Food Cost V3
-- Patch 05: core kitchens/members RLS fix
-- Safe to re-run. Run after fc-schema-v3-final-FIXED.sql.

begin;

-- Membership helper used by kitchens/members policies.
-- SECURITY DEFINER avoids recursive RLS evaluation on public.members.
create or replace function public.hk_is_member(p_kitchen_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.members m
    join public.kitchens k on k.id = m.kitchen_id
    where m.kitchen_id = p_kitchen_id
      and m.user_id = auth.uid()
      and k.active is true
      and m.role in ('chef', 'cook', 'purchasing')
  )
$$;

revoke all on function public.hk_is_member(uuid) from public, anon;
grant execute on function public.hk_is_member(uuid) to authenticated;

do $do$
begin
  if exists (select 1 from pg_catalog.pg_roles where rolname = 'service_role') then
    execute 'grant execute on function public.hk_is_member(uuid) to service_role';
  end if;
end
$do$;

alter table public.kitchens enable row level security;
alter table public.members enable row level security;

revoke all on table public.kitchens, public.members from public, anon;
revoke insert, update, delete, truncate, references, trigger
  on table public.kitchens, public.members from authenticated;
grant select on table public.kitchens, public.members to authenticated;

create index if not exists members_user_id_kitchen_id_idx
  on public.members (user_id, kitchen_id);

drop policy if exists kitchens_member_only on public.kitchens;
drop policy if exists kitchens_select_member on public.kitchens;
create policy kitchens_select_member
  on public.kitchens
  for select
  to authenticated
  using (public.hk_is_member(id));

drop policy if exists members_member_only on public.members;
drop policy if exists members_select_member on public.members;
create policy members_select_member
  on public.members
  for select
  to authenticated
  using (public.hk_is_member(kitchen_id));

do $do$
begin
  if not exists (
    select 1
    from pg_catalog.pg_constraint
    where conname = 'kitchens_name_not_blank'
      and conrelid = 'public.kitchens'::regclass
  ) then
    alter table public.kitchens
      add constraint kitchens_name_not_blank
      check (btrim(name) <> '');
  end if;

  if not exists (
    select 1
    from pg_catalog.pg_constraint
    where conname = 'members_role_check'
      and conrelid = 'public.members'::regclass
  ) then
    alter table public.members
      add constraint members_role_check
      check (role in ('chef', 'cook', 'purchasing'));
  end if;

  if not exists (
    select 1
    from pg_catalog.pg_constraint
    where conname = 'members_user_id_fkey'
      and conrelid = 'public.members'::regclass
  ) then
    alter table public.members
      add constraint members_user_id_fkey
      foreign key (user_id) references auth.users (id) on delete cascade;
  end if;
end
$do$;

-- PostgreSQL 17+ adds the MAINTAIN table privilege.
do $do$
begin
  if current_setting('server_version_num')::integer >= 170000 then
    execute 'revoke maintain on table public.kitchens, public.members from anon, authenticated';
  end if;

  if pg_has_role(current_user, 'postgres', 'member') then
    execute 'alter default privileges for role postgres in schema public '
         || 'revoke truncate, references, trigger on tables from anon, authenticated';

    if current_setting('server_version_num')::integer >= 170000 then
      execute 'alter default privileges for role postgres in schema public '
           || 'revoke maintain on tables from anon, authenticated';
    end if;
  end if;
end
$do$;

commit;
