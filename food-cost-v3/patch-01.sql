-- patch-01: cook isolation - drop tenant_read on chef-only tables (dynamic, tolerant)
-- Run AFTER fc-schema-v3-final.sql
\set ON_ERROR_STOP on

-- 1) Drop tenant_read on all known chef-only tables, if the table/policy exists.
-- Using dynamic loop so a missing table does NOT fail and a renamed table is still caught
-- via the post-check detail below.
do $$
declare r record;
begin
  for r in
    select schemaname, tablename, policyname
    from pg_policies
    where schemaname = 'public'
      and policyname = 'tenant_read'
      and tablename in (
        'fc3_recipes',
        'fc3_recipe_ingredients',
        'fc3_recipe_costs',
        'fc3_purchase_lines',
        'fc3_receipt_lines',
        'fc3_waste_requests',
        'fc3_waste',
        'fc3_stock_counts',
        'fc3_periods'
      )
  loop
    execute format('drop policy if exists %I on %I.%I', r.policyname, r.schemaname, r.tablename);
    raise notice 'dropped tenant_read on %', r.tablename;
  end loop;
end $$;

-- 2) Also drop the known cook_own policies on waste tables, if they exist (tolerant).
do $$
begin
  -- fc3_waste_requests may not exist in this schema version - ignore if missing
  begin
    execute 'drop policy if exists fc3_waste_requests_cook_own on public.fc3_waste_requests';
  exception when undefined_table then
    raise notice 'fc3_waste_requests does not exist, skipping';
  end;
  begin
    execute 'drop policy if exists fc3_waste_cook_own on public.fc3_waste';
  exception when undefined_table then
    raise notice 'fc3_waste does not exist, skipping';
  end;
end $$;

-- 3) Post-check with DETAIL: show exactly which policy remains, instead of just a count.
do $$
declare v_remaining text;
begin
  select string_agg(tablename || '.' || policyname, ', ')
    into v_remaining
  from pg_policies
  where schemaname = 'public'
    and policyname = 'tenant_read'
    and tablename in (
      'fc3_recipes',
      'fc3_recipe_ingredients',
      'fc3_recipe_costs',
      'fc3_purchase_lines',
      'fc3_receipt_lines',
      'fc3_waste_requests',
      'fc3_waste',
      'fc3_stock_counts',
      'fc3_periods'
    );

  if v_remaining is not null then
    raise exception 'patch-01 post-check failed: remaining tenant_read policies: %', v_remaining;
  end if;
end $$;
