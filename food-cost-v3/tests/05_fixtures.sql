-- Fixtures (after fc-schema-v3-final.sql).
\set ON_ERROR_STOP on
insert into public.kitchens(id, name) values
  ('aaaaaaaa-0000-0000-0000-00000000000a', 'Kitchen A'),
  ('bbbbbbbb-0000-0000-0000-00000000000b', 'Kitchen B');
insert into public.members(kitchen_id, user_id, role) values
  ('aaaaaaaa-0000-0000-0000-00000000000a', 'c1000000-0000-0000-0000-00000000000a', 'chef'),
  ('aaaaaaaa-0000-0000-0000-00000000000a', 'c2000000-0000-0000-0000-00000000000a', 'cook'),
  ('bbbbbbbb-0000-0000-0000-00000000000b', 'c3000000-0000-0000-0000-00000000000b', 'chef');
-- c4000000-...-0c is deliberately NOT a member of any kitchen.

-- Posts one full purchase+receipt for an item (caller must be logged in as a chef).
create function test.buy(p_k uuid, p_item uuid, p_qty numeric, p_unit text, p_factor numeric,
                         p_price numeric, p_date date) returns uuid language plpgsql as $$
declare v_p uuid; v_l uuid; v_r uuid;
begin
  v_p := public.fc3_create_purchase(p_k, 'Supplier', 'INV', p_date, 'MYR', 1);
  v_l := public.fc3_add_purchase_line(p_k, v_p, p_item, p_qty, p_unit, p_factor, p_price);
  perform public.fc3_confirm_purchase(p_k, v_p);
  v_r := public.fc3_create_receipt(p_k, v_p, 'R-' || p_date::text, p_date);
  perform public.fc3_add_receipt_line(p_k, v_r, v_l, p_qty * p_factor);
  return public.fc3_post_receipt(p_k, gen_random_uuid(), v_r);
end $$;
grant execute on function test.buy(uuid,uuid,numeric,text,numeric,numeric,date) to authenticated;
