-- Data for the concurrency tests (run after 10/20/30). NOT YET EXECUTED on PostgreSQL.
\set ON_ERROR_STOP on
do $$
declare ka uuid := 'aaaaaaaa-0000-0000-0000-00000000000a'; chef uuid := 'c1000000-0000-0000-0000-00000000000a';
        cook uuid := 'c2000000-0000-0000-0000-00000000000a';
        v uuid; vx uuid; vy uuid; p uuid; l uuid; l2 uuid; r1 uuid; r2 uuid; w1 uuid; w2 uuid;
begin
  perform test.login(chef);
  -- leftovers of the functional tests that would block closing Feb..Jul
  perform public.fc3_decide_waste(ka, gen_random_uuid(), test.id('late_waste'), false, 'cleanup');
  perform public.fc3_cancel_receipt(ka, test.id('chk_r3'));

  v := public.fc3_create_item(ka,'Conc1','g');
  p := public.fc3_create_purchase(ka,'S','C1','2025-08-01','MYR',1);
  l := public.fc3_add_purchase_line(ka,p,v,100,'g',1,1);
  perform public.fc3_confirm_purchase(ka,p);
  r1 := public.fc3_create_receipt(ka,p,'C1a','2025-08-01'); r2 := public.fc3_create_receipt(ka,p,'C1b','2025-08-01');
  perform test.put('c1_item',v::text); perform test.put('c1_line',l::text); perform test.put('c1_r1',r1::text); perform test.put('c1_r2',r2::text);

  v := public.fc3_create_item(ka,'Conc2','g');
  perform public.fc3_set_opening_balance(ka,gen_random_uuid(),v,'2025-08-01',10,1);
  perform test.login(cook);
  w1 := public.fc3_submit_waste(ka,gen_random_uuid(),v,'2025-08-02',6,'spoilage');
  w2 := public.fc3_submit_waste(ka,gen_random_uuid(),v,'2025-08-02',6,'spoilage');
  perform test.put('c2_item',v::text); perform test.put('c2_w1',w1::text); perform test.put('c2_w2',w2::text);

  perform test.login(chef);
  v := public.fc3_create_item(ka,'Conc3','g');
  perform public.fc3_set_opening_balance(ka,gen_random_uuid(),v,'2025-08-01',100,1);
  p := public.fc3_create_purchase(ka,'S','C3','2025-08-05','MYR',1);
  l := public.fc3_add_purchase_line(ka,p,v,50,'g',1,1);
  perform public.fc3_confirm_purchase(ka,p);
  r1 := public.fc3_create_receipt(ka,p,'C3','2025-08-05');
  perform public.fc3_add_receipt_line(ka,r1,l,50);
  perform test.put('c3_item',v::text); perform test.put('c3_receipt',r1::text);

  v := public.fc3_create_item(ka,'Conc4','g');
  perform public.fc3_set_opening_balance(ka,gen_random_uuid(),v,'2025-07-01',10,1);
  perform test.login(cook);
  w1 := public.fc3_submit_waste(ka,gen_random_uuid(),v,'2025-07-20',3,'spoilage');
  perform test.put('c4_item',v::text); perform test.put('c4_w',w1::text);

  perform test.login(chef);
  vx := public.fc3_create_item(ka,'ConcX','g'); vy := public.fc3_create_item(ka,'ConcY','g');
  p := public.fc3_create_purchase(ka,'S','C5a','2025-08-10','MYR',1);
  l := public.fc3_add_purchase_line(ka,p,vx,10,'g',1,1); l2 := public.fc3_add_purchase_line(ka,p,vy,10,'g',1,1);
  perform public.fc3_confirm_purchase(ka,p);
  r1 := public.fc3_create_receipt(ka,p,'C5a','2025-08-10');
  perform public.fc3_add_receipt_line(ka,r1,l,10); perform public.fc3_add_receipt_line(ka,r1,l2,10);
  perform test.put('c5_r1',r1::text);
  p := public.fc3_create_purchase(ka,'S','C5b','2025-08-10','MYR',1);
  l := public.fc3_add_purchase_line(ka,p,vy,10,'g',1,1); l2 := public.fc3_add_purchase_line(ka,p,vx,10,'g',1,1);
  perform public.fc3_confirm_purchase(ka,p);
  r2 := public.fc3_create_receipt(ka,p,'C5b','2025-08-10');
  perform public.fc3_add_receipt_line(ka,r2,l,10); perform public.fc3_add_receipt_line(ka,r2,l2,10);
  perform test.put('c5_r2',r2::text);
  perform test.admin();
end $$;
