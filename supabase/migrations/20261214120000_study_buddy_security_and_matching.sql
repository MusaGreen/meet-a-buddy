-- Keep private profile data private, make verification server controlled,
-- and expose buddy suggestions through a limited result set.

alter table public.profiles
  add column if not exists availability text[] not null default '{}';

update public.profiles p
set availability = coalesce(
  array(
    select jsonb_array_elements_text(u.raw_user_meta_data -> 'availability')
  ),
  '{}'
)
from auth.users u
where u.id = p.id
  and jsonb_typeof(u.raw_user_meta_data -> 'availability') = 'array';

-- The frontend uses explicit profile columns. Grant only those columns and
-- leave student_number available only to trusted database roles.
revoke select on table public.profiles from anon, authenticated;
grant select (
  id, first_name, last_name, preferred_name, preferred_language, degree,
  faculty, year_of_study, expected_graduation_year, region, bio, avatar_url,
  study_style, meeting_mode, availability, is_verified, is_visible,
  created_at, updated_at
) on table public.profiles to authenticated;

create or replace function public.keep_profile_verification_private()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if auth.uid() is not null then
    if tg_op = 'INSERT' then
      new.is_verified := false;
    else
      new.is_verified := old.is_verified;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists profiles_protect_verification on public.profiles;
create trigger profiles_protect_verification
before insert or update of is_verified on public.profiles
for each row execute function public.keep_profile_verification_private();

-- Move privileged helpers out of the exposed API schema. They remain callable
-- from the narrowly scoped public RPC and RLS policies only.
create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

create or replace function private.find_study_buddies()
returns table (
  id uuid,
  first_name text,
  last_name text,
  preferred_name text,
  degree text,
  faculty text,
  year_of_study text,
  region text,
  bio text,
  study_style text,
  meeting_mode text,
  is_verified boolean,
  shared_modules text[],
  common_availability text[],
  score integer
)
language sql
stable
security definer
set search_path = ''
as $$
  with me as (
    select p.id, p.meeting_mode, p.availability
    from public.profiles p
    where p.id = auth.uid()
  )
  select
    candidate.id,
    candidate.first_name,
    candidate.last_name,
    candidate.preferred_name,
    candidate.degree,
    candidate.faculty,
    candidate.year_of_study,
    candidate.region,
    candidate.bio,
    candidate.study_style,
    candidate.meeting_mode,
    candidate.is_verified,
    array_agg(distinct module.module_code order by module.module_code),
    coalesce(shared_times.times, '{}'::text[]),
    (count(distinct module.id) * 10
      + case when candidate.meeting_mode = me.meeting_mode then 3 else 0 end
      + cardinality(coalesce(shared_times.times, '{}'::text[])))::integer
  from me
  join public.student_modules mine on mine.student_id = me.id
  join public.student_modules theirs on theirs.module_id = mine.module_id
    and theirs.student_id <> me.id
  join public.profiles candidate on candidate.id = theirs.student_id
    and candidate.is_visible = true
  join public.modules module on module.id = mine.module_id
  left join lateral (
    select array_agg(slot order by slot) as times
    from unnest(coalesce(candidate.availability, '{}'::text[])) as slot
    where slot = any(coalesce(me.availability, '{}'::text[]))
  ) shared_times on true
  group by candidate.id, candidate.first_name, candidate.last_name,
    candidate.preferred_name, candidate.degree, candidate.faculty,
    candidate.year_of_study, candidate.region, candidate.bio,
    candidate.study_style, candidate.meeting_mode, candidate.is_verified,
    me.meeting_mode, shared_times.times
  order by count(distinct module.id) desc,
    (candidate.meeting_mode = me.meeting_mode) desc,
    cardinality(coalesce(shared_times.times, '{}'::text[])) desc,
    candidate.preferred_name nulls last, candidate.first_name
  limit 12;
$$;

revoke all on function private.find_study_buddies() from public, anon;
grant execute on function private.find_study_buddies() to authenticated;

create or replace function public.find_study_buddies()
returns table (
  id uuid,
  first_name text,
  last_name text,
  preferred_name text,
  degree text,
  faculty text,
  year_of_study text,
  region text,
  bio text,
  study_style text,
  meeting_mode text,
  is_verified boolean,
  shared_modules text[],
  common_availability text[],
  score integer
)
language sql
stable
security invoker
set search_path = ''
as $$
  select * from private.find_study_buddies();
$$;

revoke all on function public.find_study_buddies() from public, anon;
grant execute on function public.find_study_buddies() to authenticated;

-- Fix the existing self-reference in the group membership read policy and
-- check visibility/capacity while serializing joins on the group row.
create or replace function private.is_group_member(p_group_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.group_members gm
    where gm.group_id = p_group_id and gm.student_id = auth.uid()
  );
$$;

create or replace function private.can_join_group(p_group_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_private boolean;
  target_creator uuid;
  target_capacity integer;
  current_members integer;
begin
  if auth.uid() is null then return false; end if;

  select g.is_private, g.created_by, g.max_members
  into target_private, target_creator, target_capacity
  from public.study_groups g
  where g.id = p_group_id
  for update;

  if not found then return false; end if;
  if target_private and target_creator <> auth.uid() then return false; end if;

  select count(*) into current_members
  from public.group_members gm where gm.group_id = p_group_id;
  return current_members < target_capacity;
end;
$$;

revoke all on function private.is_group_member(uuid) from public, anon;
revoke all on function private.can_join_group(uuid) from public, anon;
grant execute on function private.is_group_member(uuid) to authenticated;
grant execute on function private.can_join_group(uuid) to authenticated;

drop policy if exists "Students can view group memberships" on public.group_members;
create policy "Students can view group memberships"
on public.group_members for select to authenticated
using (student_id = (select auth.uid()) or (select private.is_group_member(group_id)));

drop policy if exists "Students can join groups" on public.group_members;
create policy "Students can join groups"
on public.group_members for insert to authenticated
with check (
  student_id = (select auth.uid())
  and (select private.can_join_group(group_id))
);

create unique index if not exists group_members_group_student_key
on public.group_members (group_id, student_id);

-- Restrict the existing SECURITY DEFINER moderation helpers to signed-in
-- callers and remove the unused event-trigger helper from API roles.
create or replace function public.is_moderator()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.moderators m where m.user_id = auth.uid()
  );
$$;

create or replace function public.moderate_resource(p_resource_id uuid, p_new_status text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to moderate resources.';
  end if;

  if not exists (
    select 1 from public.moderators m where m.user_id = auth.uid()
  ) then
    raise exception 'Moderator permission is required.';
  end if;

  if p_new_status not in ('approved', 'rejected') then
    raise exception 'Status must be approved or rejected.';
  end if;

  update public.resources
     set status = p_new_status
   where id = p_resource_id and status = 'pending';

  if not found then
    raise exception 'Resource was not found or is no longer pending.';
  end if;
end;
$$;

revoke all on function public.is_moderator() from public, anon;
revoke all on function public.moderate_resource(uuid, text) from public, anon;
grant execute on function public.is_moderator() to authenticated;
grant execute on function public.moderate_resource(uuid, text) to authenticated;

revoke all on function public.rls_auto_enable() from public, anon, authenticated;

