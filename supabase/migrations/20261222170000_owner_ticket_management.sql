create schema if not exists private;
revoke create on schema private from public, anon, authenticated;
grant usage on schema private to authenticated;
create table if not exists private.platform_owners (
 user_id uuid primary key references auth.users(id) on delete cascade,
 created_at timestamptz not null default now()
);
alter table private.platform_owners enable row level security;
revoke all on table private.platform_owners from public, anon, authenticated;
insert into private.platform_owners(user_id)
select id from auth.users where lower(email)=lower('musahumfrey@gmail.com')
on conflict(user_id) do nothing;
do $$ begin
 if not exists(select 1 from private.platform_owners po join auth.users u on u.id=po.user_id where lower(u.email)=lower('musahumfrey@gmail.com')) then
  raise exception 'Configured platform owner account was not found.';
 end if;
end $$;
create or replace function private.is_platform_owner()
returns boolean language sql stable security definer set search_path=''
as $$ select exists(select 1 from private.platform_owners where user_id=(select auth.uid())); $$;
revoke all on function private.is_platform_owner() from public, anon;
grant execute on function private.is_platform_owner() to authenticated;

create or replace function public.is_platform_owner()
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select private.is_platform_owner();
$$;
revoke all on function public.is_platform_owner() from public, anon;
grant execute on function public.is_platform_owner() to authenticated;

drop policy if exists "Public can submit partnership enquiries" on public.partnership_inquiries;
create policy "Public can submit partnership enquiries"
on public.partnership_inquiries for insert to anon, authenticated
with check (
  status = 'new'
  and website = ''
  and char_length(btrim(institution_name)) between 2 and 180
  and char_length(btrim(contact_name)) between 2 and 120
  and char_length(contact_email) between 5 and 254
  and char_length(btrim(message)) between 20 and 4000
);

drop policy if exists "Moderators can view partnership enquiries" on public.partnership_inquiries;
drop policy if exists "Moderators can update partnership enquiry status" on public.partnership_inquiries;
drop policy if exists "Platform owner can view partnership inquiries" on public.partnership_inquiries;
drop policy if exists "Platform owner can update partnership inquiries" on public.partnership_inquiries;
create policy "Platform owner can view partnership inquiries" on public.partnership_inquiries for select to authenticated using ((select private.is_platform_owner()));
create policy "Platform owner can update partnership inquiries" on public.partnership_inquiries for update to authenticated using ((select private.is_platform_owner())) with check ((select private.is_platform_owner()) and status=any(array['new','reviewed','contacted','closed']::text[]));
create table if not exists public.student_issues (
 id uuid primary key default gen_random_uuid(),
 reporter_id uuid not null references auth.users(id) on delete cascade,
 category text not null check(category in ('account_access','profile','uploads','groups_messaging','sessions','bug','suggestion','other')),
 title text not null check(char_length(btrim(title)) between 5 and 140),
 description text not null check(char_length(btrim(description)) between 20 and 4000),
 status text not null default 'new' check(status in ('new','in_progress','resolved','closed')),
 owner_notes text,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
alter table public.student_issues enable row level security;
grant select,insert,update on public.student_issues to authenticated;
drop policy if exists "Students can submit their own issues" on public.student_issues;
drop policy if exists "Students can view their own issues and owner can view all" on public.student_issues;
drop policy if exists "Platform owner can update student issues" on public.student_issues;
create policy "Students can submit their own issues" on public.student_issues for insert to authenticated with check(reporter_id=(select auth.uid()) and status='new' and owner_notes is null and char_length(btrim(title)) between 5 and 140 and char_length(btrim(description)) between 20 and 4000);
create policy "Students can view their own issues and owner can view all" on public.student_issues for select to authenticated using(reporter_id=(select auth.uid()) or (select private.is_platform_owner()));
create policy "Platform owner can update student issues" on public.student_issues for update to authenticated using((select private.is_platform_owner())) with check((select private.is_platform_owner()) and status=any(array['new','in_progress','resolved','closed']::text[]));
