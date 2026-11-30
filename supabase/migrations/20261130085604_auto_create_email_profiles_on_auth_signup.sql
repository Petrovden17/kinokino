create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

alter table public.profiles
  add column if not exists email text;

create or replace function private.handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, email, display_name, updated_at)
  values (
    new.id,
    new.email,
    coalesce(
      nullif(new.raw_user_meta_data ->> 'display_name', ''),
      case when new.is_anonymous then 'Гость' else null end
    ),
    now()
  )
  on conflict (id) do update
    set email = excluded.email,
        display_name = coalesce(
          nullif(public.profiles.display_name, ''),
          excluded.display_name
        ),
        updated_at = now();
  return new;
end;
$$;

revoke all on function private.handle_new_auth_user() from public, anon, authenticated;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
after insert on auth.users
for each row execute function private.handle_new_auth_user();

insert into public.profiles (id, email, display_name, updated_at)
select
  u.id,
  u.email,
  coalesce(
    nullif(p.display_name, ''),
    nullif(u.raw_user_meta_data ->> 'display_name', ''),
    case when u.is_anonymous then 'Гость' else null end
  ),
  now()
from auth.users u
left join public.profiles p on p.id = u.id
on conflict (id) do update
set email = excluded.email,
    display_name = coalesce(
      nullif(public.profiles.display_name, ''),
      excluded.display_name
    ),
    updated_at = now();
