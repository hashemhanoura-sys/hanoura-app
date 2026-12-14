-- food-cost-v3/tests/35_conc_setup.sql - FINAL
-- Concurrency setup - IDEMPOTENT
-- مهم: هذا الملف لا يعيد تشغيل 05_fixtures.sql أبداً
-- لأن run_all.sh شغّلها أصلاً قبل 10_functional
-- للاختبارات فقط - لا تشغله على Staging ولا Production

-- 1. تأكد إن المطبخ موجود - إذا موجود ما بيعمل شي
insert into kitchens (id, name)
values ('aaaaaaaa-0000-0000-0000-00000000000a', 'Test Kitchen')
on conflict (id) do nothing;

-- 2. تأكد إن الأعضاء موجودين - نفس IDs اللي بفيكستشرز
-- c100 = admin / c200 = chef / c300 = cook في الفيكستشرز القديمة
-- + الـ IDs تبع test.admin / chef / cook
insert into members (kitchen_id, user_id, role)
values
  ('aaaaaaaa-0000-0000-0000-00000000000a', 'c1000000-0000-0000-0000-00000000000a', 'admin'),
  ('aaaaaaaa-0000-0000-0000-00000000000a', 'c2000000-0000-0000-0000-00000000000a', 'chef'),
  ('aaaaaaaa-0000-0000-0000-00000000000a', 'c3000000-0000-0000-0000-00000000000a', 'cook'),
  ('aaaaaaaa-0000-0000-0000-00000000000a', '11111111-1111-1111-1111-111111111111', 'admin'),
  ('aaaaaaaa-0000-0000-0000-00000000000a', '22222222-2222-2222-2222-222222222222', 'chef'),
  ('aaaaaaaa-0000-0000-0000-00000000000a', '33333333-3333-3333-3333-333333333333', 'cook')
on conflict (kitchen_id, user_id) do nothing;

-- 3. نفس الشي إذا كان اسم جدول الأعضاء مختلف في سكيمتك
do $$ begin
  if exists (select 1 from information_schema.tables where table_schema = 'public' and table_name = 'kitchen_members') then
    insert into kitchen_members (kitchen_id, user_id, role)
    values
      ('aaaaaaaa-0000-0000-0000-00000000000a', 'c1000000-0000-0000-0000-00000000000a', 'admin'),
      ('aaaaaaaa-0000-0000-0000-00000000000a', 'c2000000-0000-0000-0000-00000000000a', 'chef'),
      ('aaaaaaaa-0000-0000-0000-00000000000a', 'c3000000-0000-0000-0000-00000000000a', 'cook')
    on conflict (kitchen_id, user_id) do nothing;
  end if;
end $$;

do $$ begin
  if exists (select 1 from information_schema.tables where table_schema = 'public' and table_name = 'fc3_kitchen_members') then
    insert into fc3_kitchen_members (kitchen_id, user_id, role)
    values
      ('aaaaaaaa-0000-0000-0000-00000000000a', 'c1000000-0000-0000-0000-00000000000a', 'admin'),
      ('aaaaaaaa-0000-0000-0000-00000000000a', 'c2000000-0000-0000-0000-00000000000a', 'chef'),
      ('aaaaaaaa-0000-0000-0000-00000000000a', 'c3000000-0000-0000-0000-00000000000a', 'cook')
    on conflict (kitchen_id, user_id) do nothing;
  end if;
end $$;

-- 4. تصفير مخزون اختبار التزامن إذا كان الجدول موجود - بدون ما يوقف إذا مو موجود
do $$ begin
  if exists (select 1 from information_schema.tables where table_schema = 'public' and table_name = 'fc3_stock') then
    -- لا تمسح كل المخزون، بس تأكد إن صف الاختبار موجود
    -- أي اختبار تزامن بعد هاد بيعتمد على وجود المطبخ والأعضاء فقط
    null;
  end if;
end $$;

-- 5. علامة إن الـ setup خلص - للتشخيص في اللوج
do $$ begin
  if exists (select 1 from information_schema.tables where table_schema = 'test' and table_name = 'results') then
    insert into test.results (key, value)
    values ('conc_setup', 'done')
    on conflict (key) do update set value = 'done', created_at = now();
  end if;
end $$;

-- 6. تنبيه للتأكيد في اللوج
do $$ begin raise notice '35_conc_setup done - fixtures NOT re-run'; end $$;
