-- Hanoura Kitchen Pro - Food Cost V3
-- Security hotfix: recipe cost must be chef-only.
-- Apply ONLY to the dedicated V3 STAGING Supabase project after review.
-- Do NOT run against production.
--
-- This replaces the existing function body without changing its return shape.
-- The only permission change is: chef only (cook is denied).

begin;

create or replace function public.fc3_recipe_cost(
  p_kitchen_id uuid,
  p_recipe_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rec public.fc3_recipes%rowtype;
  v_calc jsonb;
  v_total numeric;
begin
  perform public.fc3_assert_role(p_kitchen_id, array['chef']::text[]);

  select *
    into v_rec
    from public.fc3_recipes r
   where r.kitchen_id = p_kitchen_id
     and r.id = p_recipe_id;

  if not found then
    raise exception 'Recipe not found';
  end if;

  v_calc := public.fc3_calc_recipe_cost(p_kitchen_id, p_recipe_id);
  v_total := (v_calc->>'total')::numeric;

  return jsonb_build_object(
    'total', v_total,
    'per_portion', v_total / v_rec.portions,
    'per_yield_unit',
      case
        when v_rec.batch_yield_qty is null then null
        else v_total / v_rec.batch_yield_qty
      end,
    'missing_items', v_calc->'missing'
  );
end;
$$;

-- Keep the existing authenticated RPC access; authorization is enforced
-- inside the function by fc3_assert_role(..., ARRAY['chef']).
revoke all on function public.fc3_recipe_cost(uuid, uuid)
  from public, anon;
grant execute on function public.fc3_recipe_cost(uuid, uuid)
  to authenticated;

commit;
