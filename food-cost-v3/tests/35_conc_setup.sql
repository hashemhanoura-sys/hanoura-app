-- food-cost-v3/tests/35_conc_setup.sql
-- Concurrency setup - IDEMPOTENT
-- مهم: هذا الملف لا يعيد تشغيل 05_fixtures.sql أبداً
-- لأن run_all.sh شغّلها أصلاً قبل 10_functional
-- للاختبارات فقط - لا تشغله على Staging ولا Production
--
-- أدوار members المعتمدة بعد patch-05:
-- chef / cook / purchasing فقط. لا يوجد دور admin.

\set ON_ERROR_STOP on

-- 1. تأكد إن المطبخين موجودين - إذا موجودين ما بيعمل شي
insert into public.kitchens (id, name)
values
  ('aaaaaaaa-0000-0000-0000-00000000000a', 'Kitchen A'),
  ('bbbbbbbb-0000-0000-0000-00000000000b', 'Kitchen B')
on conflict (id) do nothing;

-- 2. تأكد إن الأعضاء موجودين بالأدوار الصحيحة
-- c100 = chef في Kitchen A
-- c200 = cook في Kitchen A
-- c300...b = chef في Kitchen B
-- 1111 = هوية test.admin القديمة، لكن دورها داخل المطبخ chef
-- 2222 = chef
-- 3333 = cook
insert into public.members (kitchen_id, user_id, role)
values
  ('aaaaaaaa-0000-0000-0000-00000000000a',
   'c1000000-0000-0000-0000-00000000000a', 'chef'),
  ('aaaaaaaa-0000-0000-0000-00000000000a',
   'c2000000-0000-0000-0000-00000000000a', 'cook'),
  ('bbbbbbbb-0000-0000-0000-00000000000b',
   'c3000000-0000-0000-0000-00000000000b', 'chef'),
  ('aaaaaaaa-0000-0000-0000-00000000000a',
   '11111111-1111-1111-1111-111111111111', 'chef'),
  ('aaaaaaaa-0000-0000-0000-00000000000a',
   '22222222-2222-2222-2222-222222222222', 'chef'),
  ('aaaaaaaa-0000-0000-0000-00000000000a',
   '33333333-3333-3333-3333-333333333333', 'cook')
on conflict (kitchen_id, user_id) do nothing;

-- 3. نفس الشي إذا كان اسم جدول الأعضاء مختلف في سكيمتك
do $$
begin
  if exists (
    select 1
    from information_schema.tables
    where table_schema = 'public'
      and table_name = 'kitchen_members'
  ) then
    insert into public.kitchen_members (kitchen_id, user_id, role)
    values
      ('aaaaaaaa-0000-0000-0000-00000000000a',
       'c1000000-0000-0000-0000-00000000000a', 'chef'),
      ('aaaaaaaa-0000-0000-0000-00000000000a',
       'c2000000-0000-0000-0000-00000000000a', 'cook'),
      ('bbbbbbbb-0000-0000-0000-00000000000b',
       'c3000000-0000-0000-0000-00000000000b', 'chef')
    on conflict (kitchen_id, user_id) do nothing;
  end if;
end $$;

do $$
begin
  if exists (
    select 1
    from information_schema.tables
    where table_schema = 'public'
      and table_name = 'fc3_kitchen_members'
  ) then
    insert into public.fc3_kitchen_members (kitchen_id, user_id, role)
    values
      ('aaaaaaaa-0000-0000-0000-00000000000a',
       'c1000000-0000-0000-0000-00000000000a', 'chef'),
      ('aaaaaaaa-0000-0000-0000-00000000000a',
       'c2000000-0000-0000-0000-00000000000a', 'cook'),
      ('bbbbbbbb-0000-0000-0000-00000000000b',
       'c3000000-0000-0000-0000-00000000000b', 'chef')
    on conflict (kitchen_id, user_id) do nothing;
  end if;
end $$;

-- 4. مخزون اختبار التزامن إذا كان الجدول موجود
-- لا نمسح المخزون هنا؛ وجود المطبخ والأعضاء هو المطلوب في هذه المرحلة
do $$
begin
  if exists (
    select 1
    from information_schema.tables
    where table_schema = 'public'
      and table_name = 'fc3_stock'
  ) then
    null;
  end if;
end $$;

-- 5. علامة إن الـ setup خلص - للتشخيص في اللوج
do $$
begin
  if exists (
    select 1
    from information_schema.tables
    where table_schema = 'test'
      and table_name = 'results'
  ) then
    insert into test.results (key, value)
    values ('conc_setup', 'done')
    on conflict (key) do update
      set value = 'done',
          created_at = now();
  end if;
end $$;

-- 6. تنبيه للتأكيد في اللوج
do $$
begin
  raise notice '35_conc_setup done - fixtures NOT re-run';
end $$;
