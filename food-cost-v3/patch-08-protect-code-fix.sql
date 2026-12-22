-- Hanoura Kitchen Pro - Food Cost V3
-- Patch 08: fix shared code-protection trigger.
-- Safe to re-run. Run after patch-07.

begin;

create or replace function public.fc3_protect_code()
returns trigger
language plpgsql
set search_path = ''
as $protect_code$
declare
  old_code text;
  new_code text;
begin
  if tg_table_name = 'fc3_items' then
    old_code := to_jsonb(old) ->> 'item_code';
    new_code := to_jsonb(new) ->> 'item_code';

    if new_code is distinct from old_code then
      raise exception 'Item code is permanent';
    end if;

  elsif tg_table_name = 'fc3_recipes' then
    old_code := to_jsonb(old) ->> 'recipe_code';
    new_code := to_jsonb(new) ->> 'recipe_code';

    if new_code is distinct from old_code then
      raise exception 'Recipe code is permanent';
    end if;
  end if;

  if to_jsonb(new) ->> 'kitchen_id'
       is distinct from to_jsonb(old) ->> 'kitchen_id' then
    raise exception 'kitchen_id cannot be changed';
  end if;

  return new;
end;
$protect_code$;

drop trigger if exists fc3_items_code_guard
  on public.fc3_items;

create trigger fc3_items_code_guard
before update on public.fc3_items
for each row
execute function public.fc3_protect_code();

drop trigger if exists fc3_recipes_code_guard
  on public.fc3_recipes;

create trigger fc3_recipes_code_guard
before update on public.fc3_recipes
for each row
execute function public.fc3_protect_code();

commit;
