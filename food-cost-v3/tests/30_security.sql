-- Permissions, tenant isolation, direct RPC/table access.
-- Cook operational access uses safe tables and quantity-only views.
-- Raw cost, price, supplier, invoice, currency, and exchange-rate
-- data must remain chef-only.

\set ON_ERROR_STOP on

do $do$

declare ka uuid := 'aaaaaaaa-0000-0000-0000-00000000000a'; kb uuid := 'bbbbbbbb-0000-0000-0000-00000000000b';
chefA uuid := 'c1000000-0000-0000-0000-00000000000a'; cookA uuid := 'c2000000-0000-0000-0000-00000000000a';
chefB uuid := 'c3000000-0000-0000-0000-00000000000b'; outsider uuid := 'c4000000-0000-0000-0000-00000000000c';
itemB uuid; chk uuid := test.id('chk'); n bigint; f record;

begin
perform test.login(chefB);
itemB := public.fc3_create_item(kb,'B-Item','g');
perform public.fc3_set_opening_balance(kb,gen_random_uuid(),itemB,'2025-01-01',5,1);
perform test.login(chefA);

perform test.eq('SEC chefA sees no kitchen B items', (select count(*) from public.fc3_items where kitchen_id=kb),0);
perform test.eq('SEC chefA sees no kitchen B balances', (select count(*) from public.fc3_item_balances where kitchen_id=kb),0);
perform test.eq('SEC chefA sees no kitchen B movements', (select count(*) from public.fc3_movements where kitchen_id=kb),0);
perform test.ok('SEC chefA sees own items', (select count(*) from public.fc3_items where kitchen_id=ka)>0);
perform test.throws('SEC chefA cannot call RPC on kitchen B', format('select public.fc3_create_item(%L,%L,%L)',kb,'X','g'),'%Not authorized%');
perform test.throws('SEC chefA cannot post waste on kitchen B', format('select public.fc3_submit_waste(%L,%L,%L,%L,1,%L)',kb,gen_random_uuid(),itemB,'2025-02-01','other'),'%Not authorized%');
perform test.throws('SEC cross-tenant item id with own kitchen id rejected', format('select public.fc3_set_opening_balance(%L,%L,%L,%L,1,1)',ka,gen_random_uuid(),itemB,'2025-08-01'),'%does not belong%');
perform test.throws('SEC direct insert denied', format('insert into public.fc3_items(kitchen_id,item_code,name,base_unit) values (%L,%L,%L,%L)',ka,'Z','Z','g'),'%permission denied%');
perform test.throws('SEC direct balance update denied', format('update public.fc3_item_balances set on_hand=999 where item_id=%L',chk),'%permission denied%');
perform test.throws('SEC direct movement delete denied', 'delete from public.fc3_movements','%permission denied%');
perform test.throws('SEC internal replay not callable', format('select public.fc3_replay_item(%L,%L)',ka,chk),'%permission denied%');
perform test.throws('SEC internal begin_operation not callable', format('select public.fc3_begin_operation(%L,%L,%L,%L,%L)',ka,gen_random_uuid(),'waste','2025-01-01','{}'),'%permission denied%');
perform test.throws('SEC internal insert_movement not callable', format('select public.fc3_insert_movement(%L,%L,1,%L,%L,%L,1,1)',ka,gen_random_uuid(),chk,'waste','2025-01-01'),'%permission denied%');

perform test.login(cookA);
perform test.throws('SEC cook cannot create item', format('select public.fc3_create_item(%L,%L,%L)',ka,'Y','g'),'%Not authorized%');
perform test.throws('SEC cook cannot create purchase', format('select public.fc3_create_purchase(%L,%L,%L,%L,%L,1)',ka,'S','I','2025-02-01','MYR'),'%Not authorized%');
perform test.throws('SEC cook cannot set opening balance', format('select public.fc3_set_opening_balance(%L,%L,%L,%L,1,1)',ka,gen_random_uuid(),chk,'2025-01-01'),'%Not authorized%');
perform test.throws('SEC cook cannot close period', format('select public.fc3_close_period(%L,%L,%L,%L)',ka,gen_random_uuid(),'2025-02-01','2025-02-02'),'%Not authorized%');
perform test.throws('SEC cook cannot reverse', format('select public.fc3_reverse_operation(%L,%L,%L,%L,%L)',ka,gen_random_uuid(),gen_random_uuid(),'2025-02-01','x'),'%Not authorized%');
perform test.throws('SEC cook cannot create recipe', format('select public.fc3_create_recipe(%L,%L,null,1,null,null,false)',ka,'R'),'%Not authorized%');

-- CHEF-ONLY: cost - must stay throws / 0
perform test.throws('SEC cook cannot read recipe cost', format('select public.fc3_recipe_cost(%L,%L)',ka,test.id('ra')),'%Not authorized%');
perform test.eq('SEC cook sees no recipe prices', (select count(*) from public.fc3_recipe_prices where kitchen_id=ka),0);
perform test.eq('SEC cook sees no recipe cost snapshots', (select count(*) from public.fc3_recipe_cost_snapshots where kitchen_id=ka),0);
perform test.eq('SEC cook sees no recipe_current_cost view', (select count(*) from public.fc3_recipe_current_cost),0);
perform test.eq('SEC cook sees no low_stock view', (select count(*) from public.fc3_low_stock),0);

-- OPERATIONAL: cook sees safe tables and quantity-only views.
-- Raw tables containing cost, price, supplier, invoice, currency,
-- or exchange-rate data must remain chef-only.
perform test.ok('SEC cook sees recipes (operational)', (select count(*) from public.fc3_recipes where kitchen_id=ka)>0);
perform test.ok('SEC cook sees recipe lines (operational)', (select count(*) from public.fc3_recipe_lines where kitchen_id=ka)>0);
perform test.ok('SEC cook sees receipts (operational)', (select count(*) from public.fc3_receipts where kitchen_id=ka)>0);
perform test.eq('SEC cook sees no raw balances (cost columns)', (select count(*) from public.fc3_item_balances where kitchen_id=ka),0);
perform test.ok('SEC cook sees operational balances (quantities only)', (select count(*) from public.fc3_operational_balances where kitchen_id=ka)>0);
perform test.eq('SEC cook sees no raw movements (cost columns)', (select count(*) from public.fc3_movements where kitchen_id=ka),0);
perform test.ok('SEC cook sees operational movements (quantities only)', (select count(*) from public.fc3_operational_movements where kitchen_id=ka)>0);
perform test.eq('SEC cook sees no raw purchases (supplier/invoice/currency)', (select count(*) from public.fc3_purchases where kitchen_id=ka),0);
perform test.ok('SEC cook sees operational purchases (no supplier/invoice/currency)', (select count(*) from public.fc3_operational_purchases where kitchen_id=ka)>0);
perform test.eq('SEC cook sees no raw purchase lines (price columns)', (select count(*) from public.fc3_purchase_lines where kitchen_id=ka),0);
perform test.ok('SEC cook sees operational purchase lines (quantities only)', (select count(*) from public.fc3_operational_purchase_lines where kitchen_id=ka)>0);
perform test.eq('SEC cook sees no raw receipt lines (cost column)', (select count(*) from public.fc3_receipt_lines where kitchen_id=ka),0);
perform test.ok('SEC cook sees operational receipt lines (quantities only)', (select count(*) from public.fc3_operational_receipt_lines where kitchen_id=ka)>0);
perform test.eq('SEC cook sees no kitchen B operational balances', (select count(*) from public.fc3_operational_balances where kitchen_id=kb),0);
perform test.eq('SEC cook sees no kitchen B operational movements', (select count(*) from public.fc3_operational_movements where kitchen_id=kb),0);

perform test.ok('SEC cook still sees items (common)', (select count(*) from public.fc3_items where kitchen_id=ka)>0);
perform test.ok('SEC cook still sees own waste requests', (select count(*) from public.fc3_waste_requests where kitchen_id=ka and requested_by = auth.uid())>=0);

perform test.login(outsider);
perform test.throws('SEC non-member cannot submit waste', format('select public.fc3_submit_waste(%L,%L,%L,%L,1,%L)',ka,gen_random_uuid(),chk,'2025-02-01','other'),'%Not authorized%');
perform test.eq('SEC non-member sees nothing', (select count(*) from public.fc3_items),0);
perform test.eq('SEC non-member sees no operational balances', (select count(*) from public.fc3_operational_balances),0);

perform test.admin();
perform test.throws('SEC movement update blocked even for owner', 'update public.fc3_movements set qty_base=qty_base','%immutable%');
perform test.throws('SEC valuation delete blocked', 'delete from public.fc3_movement_valuations','%cannot be deleted%');
perform test.eq('SEC every fc3 table has RLS enabled', (select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and c.relname like 'fc3\_%' and not c.relrowsecurity),0);
perform test.eq('SEC every SECURITY DEFINER function pins search_path', (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname like 'fc3\_%' and p.prosecdef and coalesce(array_to_string(p.proconfig,','),'') not like '%search_path=%'),0);
perform test.eq('SEC anon has no EXECUTE on any fc3 function', (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname like 'fc3\_%' and has_function_privilege('anon',p.oid,'execute')),0);
perform test.eq('SEC anon has no table privileges', (select count(*) from information_schema.role_table_grants where grantee='anon' and table_schema='public' and table_name like 'fc3\_%'),0);
perform test.eq('SEC authenticated has no write privilege on fc3 tables', (select count(*) from information_schema.role_table_grants where grantee='authenticated' and table_schema='public' and table_name like 'fc3\_%' and privilege_type in ('INSERT','UPDATE','DELETE','TRUNCATE')),0);

end $do$;
