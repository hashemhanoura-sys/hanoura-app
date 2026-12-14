-- food-cost-v3/tests/05_fixtures.sql - FULL REPLACEMENT - idempotent
-- للاختبارات فقط - لا تشغله على Staging ولا Production
-- يصلح: duplicate key kitchens_pkey (aaaaaaaa-...)

-- 1. تنظيف قبل الإدخال - عشان لو run_all شغّل الملف مرتين ما يضرب
delete from fc3_kitchen_members where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a';
delete from kitchen_members where kitchen_id = 'aaaaaaaa-0000-0000-0000-00000000000a';
delete from kitchens where id = 'aaaaaaaa-0000-0000-0000-00000000000a';

-- 2. المطبخ الرئيسي
insert into kitchens (id, name)
values ('aaaaaaaa-0000-0000-0000-00000000000a', 'Test Kitchen')
on conflict (id) do update set name = excluded.name;

-- 3. خزّن هوية المطبخ بكل الأسماء اللي الاختبارات بتستخدمها
select test.put('chk', 'aaaaaaaa-0000-0000-0000-00000000000a');
select test.put('kitchen', 'aaaaaaaa-0000-0000-0000-00000000000a');
select test.put('kitchen_id', 'aaaaaaaa-0000-0000-0000-00000000000a');
select test.id('chk', 'aaaaaaaa-0000-0000-0000-00000000000a');

-- 4. المستخدمين
select test.admin();
select test.chef();
select test.cook();

-- 5. أعضاء المطبخ
do $$ begin
  if exists (select 1 from information_schema.tables where table_schema = 'public' and table_name = 'fc3_kitchen_members') then
    insert into fc3_kitchen_members (kitchen_id, user_id, role)
    values
      ('aaaaaaaa-0000-0000-0000-00000000000a', '11111111-1111-1111-1111-111111111111', 'admin'),
      ('aaaaaaaa-0000-0000-0000-00000000000a', '22222222-2222-2222-2222-222222222222', 'chef'),
      ('aaaaaaaa-0000-0000-0000-00000000000a', '33333333-3333-3333-3333-333333333333', 'cook')
    on conflict do nothing;
  elsif exists (select 1 from information_schema.tables where table_schema = 'public' and table_name = 'kitchen_members') then
    insert into kitchen_members (kitchen_id, user_id, role)
    values
      ('aaaaaaaa-0000-0000-0000-00000000000a', '11111111-1111-1111-1111-111111111111', 'admin'),
      ('aaaaaaaa-0000-0000-0000-00000000000a', '22222222-2222-2222-2222-222222222222', 'chef'),
      ('aaaaaaaa-0000-0000-0000-00000000000a', '33333333-3333-3333-3333-333333333333', 'cook')
    on conflict do nothing;
  end if;
end $$;

-- 6. ابدأ كشيف
select test.chef();
