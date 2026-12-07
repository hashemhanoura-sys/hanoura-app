-- Functional tests. NOT YET EXECUTED on PostgreSQL (no server available when written).
\set ON_ERROR_STOP on
-- S1 items, units, conversions ------------------------------------------------
do $$
declare ka uuid := 'aaaaaaaa-0000-0000-0000-00000000000a'; chef uuid := 'c1000000-0000-0000-0000-00000000000a';
        v_chk uuid; v_oil uuid; v_egg uuid;
begin
  perform test.login(chef);
  v_chk := public.fc3_create_item(ka,'Chicken','g','meat',null,5000,100);
  v_oil := public.fc3_create_item(ka,'Oil','ml','pantry',0.92,0,100);
  v_egg := public.fc3_create_item(ka,'Egg','pc','dairy',null,0,100);
  perform test.put('chk',v_chk::text); perform test.put('oil',v_oil::text); perform test.put('egg',v_egg::text);
  perform public.fc3_add_item_unit(ka,v_chk,'kg','Kilogram',1000,true,true,false);
  perform public.fc3_add_item_unit(ka,v_egg,'carton','Carton',30,true,false,false);
  perform test.ok('S1 item code auto-generated', (select item_code from public.fc3_items where id=v_chk)='ITM-000001');
  perform test.ok('S1 second item code increments', (select item_code from public.fc3_items where id=v_oil)='ITM-000002');
  perform test.eq('S1 1 l oil -> 1000 ml', public.fc3_convert_to_base(ka,v_oil,1,'l'),1000);
  perform test.eq('S1 920 g oil -> 1000 ml via density', public.fc3_convert_to_base(ka,v_oil,920,'g'),1000);
  perform test.eq('S1 2 cartons eggs -> 60 pc', public.fc3_convert_to_base(ka,v_egg,2,'carton'),60);
  perform test.throws('S1 volume->weight without density rejected', format('select public.fc3_convert_to_base(%L,%L,1,%L)',ka,v_chk,'l'),'%Density required%');
  perform test.throws('S1 undefined unit rejected', format('select public.fc3_convert_to_base(%L,%L,1,%L)',ka,v_egg,'kg'),'%not defined%');
  perform test.throws('S1 negative minimum stock rejected', format('select public.fc3_create_item(%L,%L,%L,null,null,-1,100)',ka,'Bad','g'),'%negative%');
  perform test.admin();
  perform test.throws('S1 item code immutable', format('update public.fc3_items set item_code=%L where id=%L','X',v_chk),'%permanent%');
end $$;

-- S2 opening balance ---------------------------------------------------------
do $$
declare ka uuid := 'aaaaaaaa-0000-0000-0000-00000000000a'; chef uuid := 'c1000000-0000-0000-0000-00000000000a';
        v_chk uuid := test.id('chk'); r1 uuid := gen_random_uuid(); v_op uuid; v_op2 uuid;
begin
  perform test.login(chef);
  v_op := public.fc3_set_opening_balance(ka,r1,v_chk,'2025-01-01',10000,0.01);
  v_op2 := public.fc3_set_opening_balance(ka,r1,v_chk,'2025-01-01',10000,0.01);
  perform test.ok('S2 same request_id+payload returns same operation', v_op=v_op2);
  perform test.throws('S2 same request_id different payload rejected', format('select public.fc3_set_opening_balance(%L,%L,%L,%L,9999,0.01)',ka,r1,v_chk,'2025-01-01'),'%different operation%');
  perform test.throws('S2 duplicate opening for item rejected', format('select public.fc3_set_opening_balance(%L,%L,%L,%L,5,1)',ka,gen_random_uuid(),v_chk,'2025-01-01'),'%already exists%');
  perform test.admin();
  perform test.eq('S2 on_hand 10000', (select on_hand from public.fc3_item_balances where item_id=v_chk),10000);
  perform test.eq('S2 value 100', (select inventory_value from public.fc3_item_balances where item_id=v_chk),100);
  perform test.eq('S2 no orphan opening operations', (select count(*) from public.fc3_operations where kitchen_id=ka and operation_type='opening'),
                  (select count(*) from public.fc3_opening_balances where kitchen_id=ka));
end $$;

-- S3 purchase calculation (FX, discount, extra cost) -------------------------
do $$
declare ka uuid := 'aaaaaaaa-0000-0000-0000-00000000000a'; chef uuid := 'c1000000-0000-0000-0000-00000000000a';
        v_chk uuid := test.id('chk'); p uuid; l uuid;
begin
  perform test.login(chef);
  p := public.fc3_create_purchase(ka,'Sup','FX-1','2025-01-05','usd',4.5);
  l := public.fc3_add_purchase_line(ka,p,v_chk,10,'kg',1000,2,1,3,null);
  perform test.admin();
  perform test.eq('S3 net = (10*2-1+3)*4.5 = 99', (select net_cost_base_currency from public.fc3_purchase_lines where id=l),99);
  perform test.login(chef);
  perform test.throws('S3 wrong conversion factor rejected', format('select public.fc3_add_purchase_line(%L,%L,%L,1,%L,999,1)',ka,p,v_chk,'kg'),'%does not match%');
  perform test.throws('S3 client net mismatch rejected', format('select public.fc3_add_purchase_line(%L,%L,%L,1,%L,1000,1,0,0,5)',ka,p,v_chk,'kg'),'%server calculation%');
  perform test.throws('S3 unregistered unit rejected', format('select public.fc3_add_purchase_line(%L,%L,%L,1,%L,1,1)',ka,p,v_chk,'box'),'%not registered%');
  perform test.throws('S3 discount above line value rejected', format('select public.fc3_add_purchase_line(%L,%L,%L,1,%L,1000,1,5,0)',ka,p,v_chk,'kg'),'%Discount exceeds%');
  perform test.throws('S3 zero exchange rate rejected', format('select public.fc3_create_purchase(%L,%L,%L,%L,%L,0)',ka,'S','I','2025-01-05','MYR'),'%Exchange rate%');
end $$;

-- S4 partial / multiple receipts and WAC -------------------------------------
do $$
declare ka uuid := 'aaaaaaaa-0000-0000-0000-00000000000a'; chef uuid := 'c1000000-0000-0000-0000-00000000000a';
        v_chk uuid := test.id('chk'); p uuid; l uuid; r1 uuid; r2 uuid; r3 uuid; rq1 uuid := gen_random_uuid(); o1 uuid;
begin
  perform test.login(chef);
  p := public.fc3_create_purchase(ka,'Sup','INV-100','2025-01-08','MYR',1);
  l := public.fc3_add_purchase_line(ka,p,v_chk,100,'kg',1000,14);
  perform test.throws('S4 receipt before confirmation rejected', format('select public.fc3_create_receipt(%L,%L,%L,%L)',ka,p,'R0','2025-01-10'),'%Confirmed purchase%');
  perform public.fc3_confirm_purchase(ka,p);
  r1 := public.fc3_create_receipt(ka,p,'R1','2025-01-10');
  perform public.fc3_add_receipt_line(ka,r1,l,60000);
  o1 := public.fc3_post_receipt(ka,rq1,r1);
  perform test.ok('S4 repost same request is idempotent', public.fc3_post_receipt(ka,rq1,r1)=o1);
  perform test.throws('S4 repost with another request rejected', format('select public.fc3_post_receipt(%L,%L,%L)',ka,gen_random_uuid(),r1),'%different request%');
  perform test.admin();
  perform test.eq('S4 ordered 100000 received 60000 remaining 40000', (select remaining_qty_base from public.fc3_purchase_line_receipts where purchase_line_id=l),40000);
  perform test.eq('S4 on_hand after partial', (select on_hand from public.fc3_item_balances where item_id=v_chk),70000);
  perform test.eq('S4 value after partial = 100+840', (select inventory_value from public.fc3_item_balances where item_id=v_chk),940);
  perform test.eq('S4 WAC = 940/70000', (select average_cost from public.fc3_item_balances where item_id=v_chk),0.0134285714);
  perform test.ok('S4 purchase receipt_status partial', (select receipt_status from public.fc3_purchases where id=p)='partial');
  perform test.eq('S4 receipt line cost derived server-side', (select unit_cost_base_currency from public.fc3_receipt_lines where receipt_id=r1),0.014);
  perform test.login(chef);
  r2 := public.fc3_create_receipt(ka,p,'R2','2025-01-20');
  perform test.throws('S4 over-receipt rejected', format('select public.fc3_add_receipt_line(%L,%L,%L,50000)',ka,r2,l),'%exceeds ordered%');
  perform public.fc3_add_receipt_line(ka,r2,l,40000);
  perform public.fc3_post_receipt(ka,gen_random_uuid(),r2);
  r3 := public.fc3_create_receipt(ka,p,'R3','2025-06-01');
  perform test.put('chk_r3',r3::text);
  perform test.throws('S4 receipt beyond ordered total rejected', format('select public.fc3_add_receipt_line(%L,%L,%L,1)',ka,r3,l),'%exceeds ordered%');
  perform test.admin();
  perform test.eq('S4 total value of line equals net 1400', (select sum(m.value) from public.fc3_receipt_lines rl join public.fc3_movements m on m.id=rl.movement_id where rl.purchase_line_id=l),1400);
  perform test.eq('S4 on_hand after complete', (select on_hand from public.fc3_item_balances where item_id=v_chk),110000);
  perform test.eq('S4 WAC after complete = 1500/110000', (select average_cost from public.fc3_item_balances where item_id=v_chk),0.0136363636);
  perform test.ok('S4 purchase receipt_status complete', (select receipt_status from public.fc3_purchases where id=p)='complete');
end $$;

-- S4b rounding remainder: 10 over 3 receipts of 10 pc (carton of 30) ----------
do $$
declare ka uuid := 'aaaaaaaa-0000-0000-0000-00000000000a'; chef uuid := 'c1000000-0000-0000-0000-00000000000a';
        v_egg uuid := test.id('egg'); p uuid; l uuid; r uuid; i int;
begin
  perform test.login(chef);
  p := public.fc3_create_purchase(ka,'Sup','INV-EGG','2025-01-12','MYR',1);
  l := public.fc3_add_purchase_line(ka,p,v_egg,1,'carton',30,10);
  perform public.fc3_confirm_purchase(ka,p);
  for i in 1..3 loop
    r := public.fc3_create_receipt(ka,p,'E'||i,'2025-01-12');
    perform public.fc3_add_receipt_line(ka,r,l,10);
    perform public.fc3_post_receipt(ka,gen_random_uuid(),r);
  end loop;
  perform test.admin();
  perform test.eq('S4b three receipts sum exactly to 10', (select sum(m.value) from public.fc3_receipt_lines rl join public.fc3_movements m on m.id=rl.movement_id where rl.purchase_line_id=l),10);
  perform test.eq('S4b inventory value equals 10', (select inventory_value from public.fc3_item_balances where item_id=v_egg),10);
end $$;

-- S5 waste with approval -----------------------------------------------------
do $$
declare ka uuid := 'aaaaaaaa-0000-0000-0000-00000000000a'; chef uuid := 'c1000000-0000-0000-0000-00000000000a';
        cook uuid := 'c2000000-0000-0000-0000-00000000000a'; v_chk uuid := test.id('chk');
        rq1 uuid := gen_random_uuid(); rq2 uuid := gen_random_uuid(); rq3 uuid := gen_random_uuid();
        w1 uuid; w2 uuid; w3 uuid; d1 uuid := gen_random_uuid(); d2 uuid := gen_random_uuid(); d3 uuid := gen_random_uuid();
begin
  perform test.login(cook);
  w1 := public.fc3_submit_waste(ka,rq1,v_chk,'2025-01-22',1000,'spoilage','bad');
  perform test.ok('S5 duplicate submit returns same request', public.fc3_submit_waste(ka,rq1,v_chk,'2025-01-22',1000,'spoilage','bad')=w1);
  perform test.throws('S5 request_id reuse with other data rejected', format('select public.fc3_submit_waste(%L,%L,%L,%L,999,%L)',ka,rq1,v_chk,'2025-01-22','spoilage'),'%different waste request%');
  perform test.throws('S5 cook cannot decide', format('select public.fc3_decide_waste(%L,%L,%L,true)',ka,gen_random_uuid(),w1),'%Not authorized%');
  perform test.admin();
  perform test.eq('S5 no deduction while pending', (select on_hand from public.fc3_item_balances where item_id=v_chk),110000);
  perform test.login(chef);
  perform public.fc3_decide_waste(ka,d1,w1,false,'no');
  perform test.ok('S5 reject idempotent', public.fc3_decide_waste(ka,d1,w1,false,'no')=w1);
  perform test.throws('S5 approve after reject rejected', format('select public.fc3_decide_waste(%L,%L,%L,true)',ka,gen_random_uuid(),w1),'%already decided%');
  perform test.admin();
  perform test.eq('S5 rejected waste leaves stock', (select on_hand from public.fc3_item_balances where item_id=v_chk),110000);
  perform test.login(cook);
  w2 := public.fc3_submit_waste(ka,rq2,v_chk,'2025-01-25',2000,'expired',null);
  perform test.login(chef);
  perform public.fc3_decide_waste(ka,d2,w2,true,'ok');
  perform test.ok('S5 approve idempotent', public.fc3_decide_waste(ka,d2,w2,true,'ok')=w2);
  perform test.throws('S5 second decision id rejected', format('select public.fc3_decide_waste(%L,%L,%L,true)',ka,gen_random_uuid(),w2),'%already decided%');
  perform test.admin();
  perform test.eq('S5 stock reduced once', (select on_hand from public.fc3_item_balances where item_id=v_chk),108000);
  perform test.eq('S5 exactly one waste movement', (select count(*) from public.fc3_movements where item_id=v_chk and movement_type='waste'),1);
  perform test.eq('S5 waste valued at WAC (2000*1500/110000)', (select applied_value from public.fc3_movement_valuations v join public.fc3_movements m on m.id=v.movement_id where m.movement_type='waste' and m.item_id=v_chk),-27.2727272727);
  perform test.login(cook);
  w3 := public.fc3_submit_waste(ka,rq3,v_chk,'2025-01-26',200000,'other',null);
  perform test.login(chef);
  perform test.throws('S5 approving more than stock rejected', format('select public.fc3_decide_waste(%L,%L,%L,true)',ka,d3,w3),'%Insufficient%');
  perform test.admin();
  perform test.ok('S5 failed approval leaves request pending', (select status from public.fc3_waste_requests where id=w3)='pending');
  perform test.throws('S5 decided waste immutable', format('update public.fc3_waste_requests set qty_base=1 where id=%L',w2),'%immutable%');
  perform test.throws('S5 movements cannot be deleted', 'delete from public.fc3_movements','%immutable%');
  -- cleanup: reject the oversized request so period tests are not blocked
  perform test.login(chef);
  perform public.fc3_decide_waste(ka,gen_random_uuid(),w3,false,'too large');
  perform test.admin();
end $$;

-- S6 stock count --------------------------------------------------------------
do $$
declare ka uuid := 'aaaaaaaa-0000-0000-0000-00000000000a'; chef uuid := 'c1000000-0000-0000-0000-00000000000a';
        cook uuid := 'c2000000-0000-0000-0000-00000000000a'; v_chk uuid := test.id('chk'); r1 uuid := gen_random_uuid();
        o1 uuid; o2 uuid; r2 uuid := gen_random_uuid(); w uuid;
begin
  perform test.login(chef);
  perform test.throws('S6 difference without reason rejected', format('select public.fc3_post_stock_count(%L,%L,%L,%L,100000)',ka,gen_random_uuid(),v_chk,'2025-02-01'),'%reason is required%');
  o1 := public.fc3_post_stock_count(ka,r1,v_chk,'2025-02-01',107000,'loss','shrink');
  perform test.ok('S6 retry returns same operation', public.fc3_post_stock_count(ka,r1,v_chk,'2025-02-01',107000,'loss','shrink')=o1);
  perform test.admin();
  perform test.eq('S6 count adjusts to counted qty', (select on_hand from public.fc3_item_balances where item_id=v_chk),107000);
  perform test.eq('S6 one adjustment movement', (select count(*) from public.fc3_movements where item_id=v_chk and movement_type='stock_count'),1);
  perform test.eq('S6 book/delta stored', (select delta_qty from public.fc3_stock_counts where operation_id=o1),-1000);
  perform test.login(chef);
  o2 := public.fc3_post_stock_count(ka,r2,v_chk,'2025-02-02',107000);
  perform test.ok('S6 no-difference count idempotent', public.fc3_post_stock_count(ka,r2,v_chk,'2025-02-02',107000)=o2);
  perform test.admin();
  perform test.eq('S6 no-difference count creates no movement', (select count(*) from public.fc3_movements where operation_id=o2),0);
  perform test.eq('S6 no-difference count recorded', (select delta_qty from public.fc3_stock_counts where operation_id=o2),0);
  perform test.login(cook);
  perform test.throws('S6 cook cannot count', format('select public.fc3_post_stock_count(%L,%L,%L,%L,1,%L)',ka,gen_random_uuid(),v_chk,'2025-02-03','loss'),'%Not authorized%');
  w := public.fc3_submit_waste(ka,gen_random_uuid(),v_chk,'2025-02-01',10,'spoilage',null);
  perform test.put('late_waste',w::text);
  perform test.login(chef);
  perform test.throws('S6 movement on/before count date rejected', format('select public.fc3_decide_waste(%L,%L,%L,true)',ka,gen_random_uuid(),w),'%after the latest stock count%');
  perform test.admin();
end $$;

-- S7 retroactive purchase, versioned history, reversal ------------------------
do $$
declare ka uuid := 'aaaaaaaa-0000-0000-0000-00000000000a'; chef uuid := 'c1000000-0000-0000-0000-00000000000a';
        v_f uuid; op_a uuid; op_b uuid; rr uuid := gen_random_uuid(); rv uuid; n_hist_before bigint; v_p uuid;
begin
  perform test.login(chef);
  v_f := public.fc3_create_item(ka,'Flour','g','dry',null,0,100); perform test.put('flour',v_f::text);
  perform public.fc3_set_opening_balance(ka,gen_random_uuid(),v_f,'2025-03-01',10,10);
  op_a := test.buy(ka,v_f,10,'g',1,20,'2025-03-10');
  perform test.admin();
  perform test.eq('S7 avg after two purchases = 15', (select average_cost from public.fc3_item_balances where item_id=v_f),15);
  select count(*) into n_hist_before from public.fc3_cost_history where item_id=v_f;
  perform test.login(chef);
  op_b := test.buy(ka,v_f,10,'g',1,14,'2025-03-05');
  perform test.admin();
  perform test.eq('S7 backdated: on_hand 30', (select on_hand from public.fc3_item_balances where item_id=v_f),30);
  perform test.eq('S7 backdated: value 440', (select inventory_value from public.fc3_item_balances where item_id=v_f),440);
  perform test.eq('S7 backdated movement avg 12', (select average_cost_after from public.fc3_movement_valuations v join public.fc3_movements m on m.id=v.movement_id where m.operation_id=op_b),12);
  perform test.ok('S7 history preserved: superseded rows exist', (select count(*) from public.fc3_cost_history where item_id=v_f and superseded_at is not null)>0);
  perform test.ok('S7 history never shrinks', (select count(*) from public.fc3_cost_history where item_id=v_f)>n_hist_before);
  perform test.ok('S7 valuation versions archived', (select count(*) from public.fc3_valuation_history where item_id=v_f)>0);
  perform test.throws('S7 cost history cannot be deleted', 'delete from public.fc3_cost_history','%cannot be deleted%');
  perform test.login(chef);
  rv := public.fc3_reverse_operation(ka,rr,op_b,'2025-03-20','entered twice');
  perform test.ok('S7 reversal idempotent', public.fc3_reverse_operation(ka,rr,op_b,'2025-03-20','entered twice')=rv);
  perform test.throws('S7 second reversal rejected', format('select public.fc3_reverse_operation(%L,%L,%L,%L,%L)',ka,gen_random_uuid(),op_b,'2025-03-21','x'),'%already reversed%');
  perform test.throws('S7 reversal before original date rejected', format('select public.fc3_reverse_operation(%L,%L,%L,%L,%L)',ka,gen_random_uuid(),op_a,'2025-03-01','x'),'%precede%');
  perform test.admin();
  perform test.eq('S7 reversed: on_hand 20', (select on_hand from public.fc3_item_balances where item_id=v_f),20);
  perform test.eq('S7 reversed: value 440*20/30', (select inventory_value from public.fc3_item_balances where item_id=v_f),293.3333333333);
  perform test.ok('S7 original operation marked reversed', (select status from public.fc3_operations where id=op_b)='reversed');
  perform test.ok('S7 receipt marked reversed', (select count(*) from public.fc3_receipts where movement_operation_id=op_b and status='reversed')=1);
  select purchase_id into v_p from public.fc3_receipts where movement_operation_id=op_b;
  perform test.ok('S7 purchase receipt_status back to none', (select receipt_status from public.fc3_purchases where id=v_p)='none');
  perform test.throws('S7 operations cannot be deleted', 'delete from public.fc3_operations','%immutable%');
end $$;

-- S7b reversal that would create negative stock is rejected atomically --------
do $$
declare ka uuid := 'aaaaaaaa-0000-0000-0000-00000000000a'; chef uuid := 'c1000000-0000-0000-0000-00000000000a';
        cook uuid := 'c2000000-0000-0000-0000-00000000000a'; v_s uuid; op uuid; w uuid;
begin
  perform test.login(chef);
  v_s := public.fc3_create_item(ka,'Salt','g','dry',null,0,100);
  perform public.fc3_set_opening_balance(ka,gen_random_uuid(),v_s,'2025-04-01',10,1);
  op := test.buy(ka,v_s,10,'g',1,1,'2025-04-05');
  perform test.login(cook); w := public.fc3_submit_waste(ka,gen_random_uuid(),v_s,'2025-04-10',15,'spoilage',null);
  perform test.login(chef); perform public.fc3_decide_waste(ka,gen_random_uuid(),w,true);
  perform test.throws('S7b reversal causing negative stock rejected', format('select public.fc3_reverse_operation(%L,%L,%L,%L,%L)',ka,gen_random_uuid(),op,'2025-04-11','x'),'%Insufficient stock%');
  perform test.admin();
  perform test.ok('S7b failed reversal left operation posted', (select status from public.fc3_operations where id=op)='posted');
  perform test.eq('S7b stock unchanged', (select on_hand from public.fc3_item_balances where item_id=v_s),5);
end $$;
