-- Recipes, sub-recipes, production, period close. NOT YET EXECUTED on PostgreSQL.
\set ON_ERROR_STOP on
-- S8 recipes -------------------------------------------------------------------
do $$
declare ka uuid := 'aaaaaaaa-0000-0000-0000-00000000000a'; chef uuid := 'c1000000-0000-0000-0000-00000000000a';
        t uuid; g uuid; m uuid; s uuid; c80 uuid; saf uuid; sauce uuid; ra uuid; rb uuid; subx uuid; rchick uuid; rrice uuid;
        snap_before bigint; first_snap bigint;
begin
  perform test.login(chef);
  t := public.fc3_create_item(ka,'Tomato','g',null,null,0,100);  g := public.fc3_create_item(ka,'Garlic','g',null,null,0,100);
  m := public.fc3_create_item(ka,'Meat','g',null,null,0,100);    s := public.fc3_create_item(ka,'Garlic Sauce','pc',null,null,0,100);
  c80 := public.fc3_create_item(ka,'Chicken80','g',null,null,0,80); saf := public.fc3_create_item(ka,'Saffron','g',null,null,0,100);
  perform test.put('tom',t::text); perform test.put('gar',g::text); perform test.put('meat',m::text); perform test.put('sauceitem',s::text);
  perform public.fc3_set_opening_balance(ka,gen_random_uuid(),t,'2025-05-01',5000,0.01);
  perform public.fc3_set_opening_balance(ka,gen_random_uuid(),g,'2025-05-01',5000,0.02);
  perform public.fc3_set_opening_balance(ka,gen_random_uuid(),m,'2025-05-01',5000,0.05);
  perform public.fc3_set_opening_balance(ka,gen_random_uuid(),c80,'2025-05-01',10000,0.012);

  sauce := public.fc3_create_recipe(ka,'Garlic Sauce','sauces',1,3,'pc',true,s);
  perform public.fc3_set_recipe_line(ka,sauce,t,null,1000,'g');
  perform public.fc3_set_recipe_line(ka,sauce,g,null,500,'g');
  ra := public.fc3_create_recipe(ka,'Shawarma A','mains',1,null,null,false,null);
  perform public.fc3_set_recipe_line(ka,ra,null,sauce,1,'pc'); perform public.fc3_set_recipe_line(ka,ra,m,null,200,'g');
  rb := public.fc3_create_recipe(ka,'Shawarma B','mains',1,null,null,false,null);
  perform public.fc3_set_recipe_line(ka,rb,null,sauce,2,'pc'); perform public.fc3_set_recipe_line(ka,rb,m,null,100,'g');
  rchick := public.fc3_create_recipe(ka,'Grilled Chicken','mains',1,null,null,false,null);
  perform public.fc3_set_recipe_line(ka,rchick,c80,null,200,'g');
  rrice := public.fc3_create_recipe(ka,'Rice','mains',1,null,null,false,null);
  perform public.fc3_set_recipe_line(ka,rrice,saf,null,1,'g');
  perform test.put('sauce',sauce::text); perform test.put('ra',ra::text); perform test.put('rb',rb::text);
  perform test.admin();
  perform test.ok('S8 recipe code auto', (select recipe_code from public.fc3_recipes where id=sauce)='RCP-000001');
  perform test.eq('S8 sauce batch cost 20', (select cost_total from public.fc3_recipe_current_cost where recipe_id=sauce),20);
  perform test.eq('S8 sauce per yield unit', (select cost_per_yield_unit from public.fc3_recipe_current_cost where recipe_id=sauce),6.6666666667);
  perform test.eq('S8 Shawarma A = 20/3 + 10', (select cost_total from public.fc3_recipe_current_cost where recipe_id=ra),16.6666666667);
  perform test.eq('S8 Shawarma B = 40/3 + 5', (select cost_total from public.fc3_recipe_current_cost where recipe_id=rb),18.3333333333);
  perform test.eq('S8 edible yield 80%: 200 g * 0.012 / 0.8', (select cost_total from public.fc3_recipe_current_cost where recipe_id=rchick),3);
  perform test.ok('S8 missing ingredient cost flagged, not invented', (select has_missing_cost from public.fc3_recipe_current_cost where recipe_id=rrice));
  perform test.login(chef);
  perform test.throws('S8 recipe cannot contain itself', format('select public.fc3_set_recipe_line(%L,%L,null,%L,1,%L)',ka,sauce,sauce,'pc'),'%itself%');
  perform test.throws('S8 non sub-recipe cannot be used as component', format('select public.fc3_set_recipe_line(%L,%L,null,%L,1,%L)',ka,rb,ra,'pc'),'%not an active sub-recipe%');
  subx := public.fc3_create_recipe(ka,'SubX','sub',1,2,'pc',true,null);
  perform public.fc3_set_recipe_line(ka,subx,null,sauce,1,'pc');
  perform test.throws('S8 indirect cycle sauce->SubX->sauce rejected', format('select public.fc3_set_recipe_line(%L,%L,null,%L,1,%L)',ka,sauce,subx,'pc'),'%Circular%');
  perform test.throws('S8 sub-recipe unit must be its yield unit', format('select public.fc3_set_recipe_line(%L,%L,null,%L,1,%L)',ka,ra,sauce,'g'),'%yield unit%');

  perform test.admin();
  select count(*), max(id) into snap_before, first_snap from public.fc3_recipe_cost_snapshots where recipe_id=sauce;
  perform test.login(chef);
  perform test.buy(ka,t,5000,'g',1,0.03,'2025-05-10');   -- tomato average 0.01 -> 0.02
  perform test.admin();
  perform test.eq('S8 sauce cost follows ingredient: 1000*0.02+10', (select cost_total from public.fc3_recipe_current_cost where recipe_id=sauce),30);
  perform test.eq('S8 sub-recipe change propagates to Shawarma A', (select cost_total from public.fc3_recipe_current_cost where recipe_id=ra),20);
  perform test.ok('S8 new snapshot appended, old kept', (select count(*) from public.fc3_recipe_cost_snapshots where recipe_id=sauce)=snap_before+1);
  perform test.eq('S8 old snapshot unchanged', (select cost_total from public.fc3_recipe_cost_snapshots where id=first_snap),20);
  perform test.ok('S8 alert raised on +50% change', (select alert from public.fc3_recipe_current_cost where recipe_id=sauce));
  perform test.throws('S8 snapshots immutable', format('update public.fc3_recipe_cost_snapshots set cost_total=0 where id=%s',first_snap),'%immutable%');
end $$;

-- S9 production ----------------------------------------------------------------
do $$
declare ka uuid := 'aaaaaaaa-0000-0000-0000-00000000000a'; chef uuid := 'c1000000-0000-0000-0000-00000000000a';
        cook uuid := 'c2000000-0000-0000-0000-00000000000a'; sauce uuid := test.id('sauce'); t uuid := test.id('tom');
        g uuid := test.id('gar'); s uuid := test.id('sauceitem'); rq uuid := gen_random_uuid(); op uuid; n_before bigint;
begin
  perform test.login(cook);
  perform test.throws('S9 cook cannot post production', format('select public.fc3_post_production(%L,%L,%L,%L,6)',ka,gen_random_uuid(),sauce,'2025-05-20'),'%Not authorized%');
  perform test.login(chef);
  perform test.throws('S9 production before latest ingredient movement rejected', format('select public.fc3_post_production(%L,%L,%L,%L,6)',ka,gen_random_uuid(),sauce,'2025-05-05'),'%cannot be dated before%');
  op := public.fc3_post_production(ka,rq,sauce,'2025-05-20',6);
  perform test.ok('S9 resubmitting same request is idempotent', public.fc3_post_production(ka,rq,sauce,'2025-05-20',6)=op);
  perform test.admin();
  perform test.eq('S9 tomato consumed 2000', (select on_hand from public.fc3_item_balances where item_id=t),8000);
  perform test.eq('S9 garlic consumed 1000', (select on_hand from public.fc3_item_balances where item_id=g),4000);
  perform test.eq('S9 sauce produced 6', (select on_hand from public.fc3_item_balances where item_id=s),6);
  perform test.eq('S9 sauce unit cost = (2000*0.02+1000*0.02)/6', (select average_cost from public.fc3_item_balances where item_id=s),10);
  perform test.eq('S9 exactly one production run', (select count(*) from public.fc3_production_runs where operation_id=op),1);
  select count(*) into n_before from public.fc3_movements;
  perform test.login(chef);
  perform test.throws('S9 insufficient ingredients rejected', format('select public.fc3_post_production(%L,%L,%L,%L,30000)',ka,gen_random_uuid(),sauce,'2025-05-21'),'%Insufficient stock%');
  perform test.admin();
  perform test.eq('S9 failed production left no partial movements', (select count(*) from public.fc3_movements),n_before);
end $$;

-- S10 reversal in open period after close, period rules ---------------------------
do $$
declare ka uuid := 'aaaaaaaa-0000-0000-0000-00000000000a'; chef uuid := 'c1000000-0000-0000-0000-00000000000a';
        cook uuid := 'c2000000-0000-0000-0000-00000000000a'; v_chk uuid := test.id('chk'); rq uuid := gen_random_uuid();
        pid uuid; w_op uuid;
begin
  perform test.login(chef);
  pid := public.fc3_close_period(ka,rq,'2025-01-01','2025-01-31','January');
  perform test.ok('S10 close period idempotent', public.fc3_close_period(ka,rq,'2025-01-01','2025-01-31','January')=pid);
  perform test.admin();
  perform test.eq('S10 closing qty of chicken captured', (select closing_qty from public.fc3_period_balances where period_id=pid and item_id=v_chk),108000);
  perform test.eq('S10 closing value of chicken captured', (select closing_value from public.fc3_period_balances where period_id=pid and item_id=v_chk),1472.7272727273);
  perform test.login(cook);
  perform test.throws('S10 new waste inside closed period rejected', format('select public.fc3_submit_waste(%L,%L,%L,%L,5,%L)',ka,gen_random_uuid(),v_chk,'2025-01-15','spoilage'),'%closed period%');
  perform test.login(chef);
  perform test.throws('S10 overlapping period rejected', format('select public.fc3_close_period(%L,%L,%L,%L)',ka,gen_random_uuid(),'2025-01-15','2025-02-15'),'%overlaps%');
  perform test.throws('S10 non-contiguous period rejected', format('select public.fc3_close_period(%L,%L,%L,%L)',ka,gen_random_uuid(),'2025-03-01','2025-03-31'),'%contiguously%');
  perform test.throws('S10 period with pending waste rejected', format('select public.fc3_close_period(%L,%L,%L,%L)',ka,gen_random_uuid(),'2025-02-01','2025-02-28'),'%Pending waste%');
  perform test.throws('S10 future period rejected', format('select public.fc3_close_period(%L,%L,%L,%L)',ka,gen_random_uuid(),'2025-02-01','2999-01-01'),'%future%');
  select o.id into w_op from public.fc3_operations o where o.kitchen_id=ka and o.operation_type='waste' order by o.created_at limit 1;
  perform test.throws('S10 reversal dated inside closed period rejected', format('select public.fc3_reverse_operation(%L,%L,%L,%L,%L)',ka,gen_random_uuid(),w_op,'2025-01-28','fix'),'%closed period%');
  perform public.fc3_reverse_operation(ka,gen_random_uuid(),w_op,'2025-02-10','correction in open period');
  perform test.admin();
  perform test.eq('S10 correction posted in open period: stock +2000', (select on_hand from public.fc3_item_balances where item_id=v_chk),109000);
  perform test.eq('S10 closed period balance not rewritten', (select closing_qty from public.fc3_period_balances where period_id=pid and item_id=v_chk),108000);
  perform test.throws('S10 closed periods are immutable', format('update public.fc3_periods set note=%L where id=%L','x',pid),'%immutable%');
end $$;
