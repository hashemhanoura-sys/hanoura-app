-- Patch 10: kitchen team roster and shifts for Hanoura Kitchen Pro.
-- Chef manages the roster through RPCs only.
-- Chef, cook, and purchasing can read the directory view, but phone
-- numbers and private notes are visible to chef only.

begin;

create table if not exists public.hk_team_members (
  id uuid primary key default gen_random_uuid(),
  kitchen_id uuid not null
    references public.kitchens(id) on delete cascade,
  user_id uuid references auth.users(id) on delete set null,
  display_name text not null
    constraint hk_team_members_display_name_check
    check (btrim(display_name) <> '' and length(display_name) <= 120),
  job_title text
    constraint hk_team_members_job_title_check
    check (
      job_title is null
      or (btrim(job_title) <> '' and length(job_title) <= 120)
    ),
  shift text not null default 'morning'
    constraint hk_team_members_shift_check
    check (shift in ('morning', 'evening', 'night', 'split', 'off')),
  work_start time,
  work_end time,
  work_days smallint[] not null
    default array[1,2,3,4,5,6]::smallint[]
    constraint hk_team_members_work_days_check
    check (
      cardinality(work_days) > 0
      and work_days <@ array[1,2,3,4,5,6,7]::smallint[]
    ),
  phone text
    constraint hk_team_members_phone_check
    check (
      phone is null
      or (btrim(phone) <> '' and length(phone) <= 32)
    ),
  notes text
    constraint hk_team_members_notes_check
    check (
      notes is null
      or (btrim(notes) <> '' and length(notes) <= 1000)
    ),
  is_active boolean not null default true,
  sort_order integer not null default 0
    constraint hk_team_members_sort_order_check
    check (sort_order between -10000 and 10000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  constraint hk_team_members_work_time_pair_check
    check ((work_start is null) = (work_end is null))
);

create unique index if not exists hk_team_members_kitchen_user_uidx
  on public.hk_team_members (kitchen_id, user_id)
  where user_id is not null;

create index if not exists hk_team_members_directory_idx
  on public.hk_team_members (kitchen_id, is_active, shift, sort_order);

alter table public.hk_team_members enable row level security;

revoke all on table public.hk_team_members
  from public, anon, authenticated;
grant all on table public.hk_team_members
  to service_role;

create or replace function public.hk_touch_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $hk_touch_updated_at$
begin
  new.updated_at := now();
  return new;
end;
$hk_touch_updated_at$;

drop trigger if exists hk_team_members_touch_updated_at
  on public.hk_team_members;

create trigger hk_team_members_touch_updated_at
before update on public.hk_team_members
for each row
execute function public.hk_touch_updated_at();

create or replace view public.hk_team_directory
with (security_invoker = false) as
select
  t.id,
  t.kitchen_id,
  t.user_id,
  t.display_name,
  t.job_title,
  t.shift,
  t.work_start,
  t.work_end,
  t.work_days,
  t.is_active,
  t.sort_order,
  m.role as access_role,
  case
    when public.fc3_role(t.kitchen_id) = 'chef' then t.phone
    else null
  end as phone,
  case
    when public.fc3_role(t.kitchen_id) = 'chef' then t.notes
    else null
  end as notes,
  t.created_at,
  t.updated_at
from public.hk_team_members t
left join public.members m
  on m.kitchen_id = t.kitchen_id
 and m.user_id = t.user_id
where public.fc3_role(t.kitchen_id) = any (
  array['chef', 'cook', 'purchasing']::text[]
);

revoke all on table public.hk_team_directory
  from public, anon, authenticated;
grant select on table public.hk_team_directory
  to authenticated;
grant select on table public.hk_team_directory
  to service_role;

create or replace function public.hk_normalize_work_days(
  p_work_days smallint[]
)
returns smallint[]
language plpgsql
immutable
set search_path = ''
as $hk_normalize_work_days$
declare
  v_work_days smallint[];
begin
  select array_agg(d order by d)
  into v_work_days
  from (
    select distinct unnest(
      coalesce(p_work_days, array[]::smallint[])
    ) as d
  ) days;

  if v_work_days is null
     or cardinality(v_work_days) = 0
     or exists (
       select 1
       from unnest(v_work_days) as d
       where d < 1 or d > 7
     ) then
    raise exception 'Invalid work days'
      using errcode = '22023';
  end if;

  return v_work_days;
end;
$hk_normalize_work_days$;

create or replace function public.hk_create_team_member(
  p_kitchen_id uuid,
  p_display_name text,
  p_job_title text default null,
  p_shift text default 'morning',
  p_work_start time default null,
  p_work_end time default null,
  p_work_days smallint[] default array[1,2,3,4,5,6]::smallint[],
  p_phone text default null,
  p_notes text default null,
  p_user_id uuid default null,
  p_sort_order integer default 0
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $hk_create_team_member$
declare
  v_id uuid;
  v_display_name text;
  v_job_title text;
  v_shift text;
  v_work_days smallint[];
  v_phone text;
  v_notes text;
begin
  perform public.fc3_assert_role(
    p_kitchen_id,
    array['chef']::text[]
  );

  v_display_name := btrim(coalesce(p_display_name, ''));
  if v_display_name = '' or length(v_display_name) > 120 then
    raise exception 'Invalid display name'
      using errcode = '22023';
  end if;

  v_job_title := nullif(btrim(coalesce(p_job_title, '')), '');
  if v_job_title is not null and length(v_job_title) > 120 then
    raise exception 'Invalid job title'
      using errcode = '22023';
  end if;

  v_shift := lower(btrim(coalesce(p_shift, '')));
  if v_shift not in ('morning', 'evening', 'night', 'split', 'off') then
    raise exception 'Invalid shift'
      using errcode = '22023';
  end if;

  if (p_work_start is null) <> (p_work_end is null) then
    raise exception 'Work start and end must be provided together'
      using errcode = '22023';
  end if;

  v_work_days := public.hk_normalize_work_days(p_work_days);

  v_phone := nullif(btrim(coalesce(p_phone, '')), '');
  if v_phone is not null and length(v_phone) > 32 then
    raise exception 'Invalid phone'
      using errcode = '22023';
  end if;

  v_notes := nullif(btrim(coalesce(p_notes, '')), '');
  if v_notes is not null and length(v_notes) > 1000 then
    raise exception 'Invalid notes'
      using errcode = '22023';
  end if;

  if p_sort_order is null
     or p_sort_order < -10000
     or p_sort_order > 10000 then
    raise exception 'Invalid sort order'
      using errcode = '22023';
  end if;

  if p_user_id is not null and not exists (
    select 1
    from public.members m
    where m.kitchen_id = p_kitchen_id
      and m.user_id = p_user_id
  ) then
    raise exception 'Linked user is not a member of this kitchen'
      using errcode = '22023';
  end if;

  insert into public.hk_team_members (
    kitchen_id,
    user_id,
    display_name,
    job_title,
    shift,
    work_start,
    work_end,
    work_days,
    phone,
    notes,
    sort_order,
    created_by,
    updated_by
  ) values (
    p_kitchen_id,
    p_user_id,
    v_display_name,
    v_job_title,
    v_shift,
    p_work_start,
    p_work_end,
    v_work_days,
    v_phone,
    v_notes,
    p_sort_order,
    auth.uid(),
    auth.uid()
  )
  returning id into v_id;

  return v_id;
end;
$hk_create_team_member$;

create or replace function public.hk_update_team_member(
  p_kitchen_id uuid,
  p_team_member_id uuid,
  p_display_name text,
  p_job_title text,
  p_shift text,
  p_work_start time,
  p_work_end time,
  p_work_days smallint[],
  p_phone text,
  p_notes text,
  p_user_id uuid,
  p_is_active boolean,
  p_sort_order integer
)
returns void
language plpgsql
security definer
set search_path = ''
as $hk_update_team_member$
declare
  v_display_name text;
  v_job_title text;
  v_shift text;
  v_work_days smallint[];
  v_phone text;
  v_notes text;
begin
  perform public.fc3_assert_role(
    p_kitchen_id,
    array['chef']::text[]
  );

  v_display_name := btrim(coalesce(p_display_name, ''));
  if v_display_name = '' or length(v_display_name) > 120 then
    raise exception 'Invalid display name'
      using errcode = '22023';
  end if;

  v_job_title := nullif(btrim(coalesce(p_job_title, '')), '');
  if v_job_title is not null and length(v_job_title) > 120 then
    raise exception 'Invalid job title'
      using errcode = '22023';
  end if;

  v_shift := lower(btrim(coalesce(p_shift, '')));
  if v_shift not in ('morning', 'evening', 'night', 'split', 'off') then
    raise exception 'Invalid shift'
      using errcode = '22023';
  end if;

  if (p_work_start is null) <> (p_work_end is null) then
    raise exception 'Work start and end must be provided together'
      using errcode = '22023';
  end if;

  v_work_days := public.hk_normalize_work_days(p_work_days);

  v_phone := nullif(btrim(coalesce(p_phone, '')), '');
  if v_phone is not null and length(v_phone) > 32 then
    raise exception 'Invalid phone'
      using errcode = '22023';
  end if;

  v_notes := nullif(btrim(coalesce(p_notes, '')), '');
  if v_notes is not null and length(v_notes) > 1000 then
    raise exception 'Invalid notes'
      using errcode = '22023';
  end if;

  if p_is_active is null then
    raise exception 'Active status is required'
      using errcode = '22023';
  end if;

  if p_sort_order is null
     or p_sort_order < -10000
     or p_sort_order > 10000 then
    raise exception 'Invalid sort order'
      using errcode = '22023';
  end if;

  if p_user_id is not null and not exists (
    select 1
    from public.members m
    where m.kitchen_id = p_kitchen_id
      and m.user_id = p_user_id
  ) then
    raise exception 'Linked user is not a member of this kitchen'
      using errcode = '22023';
  end if;

  update public.hk_team_members
  set
    user_id = p_user_id,
    display_name = v_display_name,
    job_title = v_job_title,
    shift = v_shift,
    work_start = p_work_start,
    work_end = p_work_end,
    work_days = v_work_days,
    phone = v_phone,
    notes = v_notes,
    is_active = p_is_active,
    sort_order = p_sort_order,
    updated_at = now(),
    updated_by = auth.uid()
  where id = p_team_member_id
    and kitchen_id = p_kitchen_id;

  if not found then
    raise exception 'Team member not found'
      using errcode = 'P0002';
  end if;
end;
$hk_update_team_member$;

create or replace function public.hk_set_team_member_active(
  p_kitchen_id uuid,
  p_team_member_id uuid,
  p_is_active boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $hk_set_team_member_active$
begin
  perform public.fc3_assert_role(
    p_kitchen_id,
    array['chef']::text[]
  );

  if p_is_active is null then
    raise exception 'Active status is required'
      using errcode = '22023';
  end if;

  update public.hk_team_members
  set
    is_active = p_is_active,
    updated_at = now(),
    updated_by = auth.uid()
  where id = p_team_member_id
    and kitchen_id = p_kitchen_id;

  if not found then
    raise exception 'Team member not found'
      using errcode = 'P0002';
  end if;
end;
$hk_set_team_member_active$;

revoke all on function public.hk_touch_updated_at()
  from public, anon, authenticated;
revoke all on function public.hk_normalize_work_days(smallint[])
  from public, anon, authenticated;
revoke all on function public.hk_create_team_member(
  uuid, text, text, text, time, time, smallint[], text, text, uuid, integer
) from public, anon;
revoke all on function public.hk_update_team_member(
  uuid, uuid, text, text, text, time, time, smallint[],
  text, text, uuid, boolean, integer
) from public, anon;
revoke all on function public.hk_set_team_member_active(
  uuid, uuid, boolean
) from public, anon;

grant execute on function public.hk_create_team_member(
  uuid, text, text, text, time, time, smallint[], text, text, uuid, integer
) to authenticated, service_role;
grant execute on function public.hk_update_team_member(
  uuid, uuid, text, text, text, time, time, smallint[],
  text, text, uuid, boolean, integer
) to authenticated, service_role;
grant execute on function public.hk_set_team_member_active(
  uuid, uuid, boolean
) to authenticated, service_role;

commit;
