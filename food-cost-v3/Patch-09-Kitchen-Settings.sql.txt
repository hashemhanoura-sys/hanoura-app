-- Patch 09: kitchen settings for Hanoura Kitchen Pro.
-- One settings row per kitchen. Chef writes through RPC only.
-- Chef, cook, and purchasing may read settings. No logo column exists,
-- so a customer cannot replace the locked product logo or watermark.

begin;

create table if not exists public.hk_kitchen_settings (
  kitchen_id uuid primary key
    references public.kitchens(id) on delete cascade,
  currency_code text not null default 'MYR'
    constraint hk_kitchen_settings_currency_check
    check (currency_code ~ '^[A-Z]{3}$'),
  timezone text not null default 'Asia/Kuala_Lumpur'
    constraint hk_kitchen_settings_timezone_check
    check (btrim(timezone) <> ''),
  language_code text not null default 'ar'
    constraint hk_kitchen_settings_language_check
    check (language_code in ('ar', 'en', 'ms')),
  low_stock_alerts_enabled boolean not null default true,
  cost_increase_alerts_enabled boolean not null default true,
  cost_increase_threshold_percent numeric(6,2) not null default 5.00
    constraint hk_kitchen_settings_threshold_check
    check (
      cost_increase_threshold_percent >= 0
      and cost_increase_threshold_percent <= 1000
    ),
  daily_order_cutoff time,
  week_starts_on smallint not null default 1
    constraint hk_kitchen_settings_week_start_check
    check (week_starts_on between 1 and 7),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null
);

alter table public.hk_kitchen_settings enable row level security;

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

drop trigger if exists hk_kitchen_settings_touch_updated_at
  on public.hk_kitchen_settings;

create trigger hk_kitchen_settings_touch_updated_at
before update on public.hk_kitchen_settings
for each row
execute function public.hk_touch_updated_at();

drop policy if exists hk_kitchen_settings_select_member
  on public.hk_kitchen_settings;

create policy hk_kitchen_settings_select_member
  on public.hk_kitchen_settings
  for select
  to authenticated
  using (
    public.fc3_role(kitchen_id) = any (
      array['chef', 'cook', 'purchasing']::text[]
    )
  );

revoke all on table public.hk_kitchen_settings
  from public, anon, authenticated;
grant select on table public.hk_kitchen_settings
  to authenticated;
grant all on table public.hk_kitchen_settings
  to service_role;

insert into public.hk_kitchen_settings (kitchen_id)
select k.id
from public.kitchens k
on conflict (kitchen_id) do nothing;

create or replace function public.hk_get_kitchen_settings(
  p_kitchen_id uuid
)
returns table (
  kitchen_id uuid,
  kitchen_name text,
  currency_code text,
  timezone text,
  language_code text,
  low_stock_alerts_enabled boolean,
  cost_increase_alerts_enabled boolean,
  cost_increase_threshold_percent numeric,
  daily_order_cutoff time,
  week_starts_on smallint,
  updated_at timestamptz,
  updated_by uuid
)
language plpgsql
stable
security definer
set search_path = ''
as $hk_get_kitchen_settings$
begin
  perform public.fc3_assert_role(
    p_kitchen_id,
    array['chef', 'cook', 'purchasing']::text[]
  );

  return query
  select
    k.id,
    k.name,
    coalesce(s.currency_code, 'MYR'),
    coalesce(s.timezone, 'Asia/Kuala_Lumpur'),
    coalesce(s.language_code, 'ar'),
    coalesce(s.low_stock_alerts_enabled, true),
    coalesce(s.cost_increase_alerts_enabled, true),
    coalesce(s.cost_increase_threshold_percent, 5.00::numeric),
    s.daily_order_cutoff,
    coalesce(s.week_starts_on, 1::smallint),
    s.updated_at,
    s.updated_by
  from public.kitchens k
  left join public.hk_kitchen_settings s
    on s.kitchen_id = k.id
  where k.id = p_kitchen_id
    and k.active is true;
end;
$hk_get_kitchen_settings$;

create or replace function public.hk_update_kitchen_settings(
  p_kitchen_id uuid,
  p_currency_code text,
  p_timezone text,
  p_language_code text,
  p_low_stock_alerts_enabled boolean,
  p_cost_increase_alerts_enabled boolean,
  p_cost_increase_threshold_percent numeric,
  p_daily_order_cutoff time default null,
  p_week_starts_on integer default 1
)
returns void
language plpgsql
security definer
set search_path = ''
as $hk_update_kitchen_settings$
declare
  v_currency_code text;
  v_timezone text;
  v_language_code text;
begin
  perform public.fc3_assert_role(
    p_kitchen_id,
    array['chef']::text[]
  );

  v_currency_code := upper(btrim(coalesce(p_currency_code, '')));
  if v_currency_code !~ '^[A-Z]{3}$' then
    raise exception 'Invalid currency code'
      using errcode = '22023';
  end if;

  v_timezone := btrim(coalesce(p_timezone, ''));
  if not exists (
    select 1
    from pg_catalog.pg_timezone_names tz
    where tz.name = v_timezone
  ) then
    raise exception 'Invalid timezone'
      using errcode = '22023';
  end if;

  v_language_code := lower(btrim(coalesce(p_language_code, '')));
  if v_language_code not in ('ar', 'en', 'ms') then
    raise exception 'Invalid language code'
      using errcode = '22023';
  end if;

  if p_low_stock_alerts_enabled is null
     or p_cost_increase_alerts_enabled is null then
    raise exception 'Alert settings are required'
      using errcode = '22023';
  end if;

  if p_cost_increase_threshold_percent is null
     or p_cost_increase_threshold_percent < 0
     or p_cost_increase_threshold_percent > 1000 then
    raise exception 'Invalid cost increase threshold'
      using errcode = '22023';
  end if;

  if p_week_starts_on is null
     or p_week_starts_on < 1
     or p_week_starts_on > 7 then
    raise exception 'Invalid week start day'
      using errcode = '22023';
  end if;

  insert into public.hk_kitchen_settings (
    kitchen_id,
    currency_code,
    timezone,
    language_code,
    low_stock_alerts_enabled,
    cost_increase_alerts_enabled,
    cost_increase_threshold_percent,
    daily_order_cutoff,
    week_starts_on,
    updated_at,
    updated_by
  ) values (
    p_kitchen_id,
    v_currency_code,
    v_timezone,
    v_language_code,
    p_low_stock_alerts_enabled,
    p_cost_increase_alerts_enabled,
    p_cost_increase_threshold_percent,
    p_daily_order_cutoff,
    p_week_starts_on::smallint,
    now(),
    auth.uid()
  )
  on conflict (kitchen_id) do update set
    currency_code = excluded.currency_code,
    timezone = excluded.timezone,
    language_code = excluded.language_code,
    low_stock_alerts_enabled = excluded.low_stock_alerts_enabled,
    cost_increase_alerts_enabled = excluded.cost_increase_alerts_enabled,
    cost_increase_threshold_percent =
      excluded.cost_increase_threshold_percent,
    daily_order_cutoff = excluded.daily_order_cutoff,
    week_starts_on = excluded.week_starts_on,
    updated_at = now(),
    updated_by = auth.uid();
end;
$hk_update_kitchen_settings$;

revoke all on function public.hk_touch_updated_at()
  from public, anon, authenticated;
revoke all on function public.hk_get_kitchen_settings(uuid)
  from public, anon;
revoke all on function public.hk_update_kitchen_settings(
  uuid, text, text, text, boolean, boolean, numeric, time, integer
) from public, anon;

grant execute on function public.hk_get_kitchen_settings(uuid)
  to authenticated, service_role;
grant execute on function public.hk_update_kitchen_settings(
  uuid, text, text, text, boolean, boolean, numeric, time, integer
) to authenticated, service_role;

commit;
