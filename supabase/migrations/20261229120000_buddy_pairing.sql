-- Buddy invitations and automatic pairing after recipient acceptance.
-- Direct writes are intentionally unavailable to client roles; narrowly scoped
-- private SECURITY DEFINER functions validate the authenticated user and action.

create table if not exists public.buddy_requests (
  id uuid primary key default gen_random_uuid(),
  requester_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'pending'
    check (status in ('pending','accepted','declined','cancelled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  accepted_at timestamptz,
  constraint buddy_requests_distinct_students check (requester_id <> recipient_id),
  constraint buddy_requests_acceptance_timestamp check (
    (status = 'accepted' and accepted_at is not null)
    or (status <> 'accepted' and accepted_at is null)
  )
);

create unique index if not exists buddy_requests_one_active_pair
  on public.buddy_requests (
    least(requester_id, recipient_id),
    greatest(requester_id, recipient_id)
  )
  where status in ('pending','accepted');
create index if not exists buddy_requests_recipient_status_created
  on public.buddy_requests (recipient_id, status, created_at desc);
create index if not exists buddy_requests_requester_status_created
  on public.buddy_requests (requester_id, status, created_at desc);

alter table public.buddy_requests enable row level security;
revoke all on table public.buddy_requests from public, anon, authenticated;
grant select on table public.buddy_requests to authenticated;
drop policy if exists "Students can view their own buddy requests" on public.buddy_requests;
create policy "Students can view their own buddy requests"
  on public.buddy_requests for select to authenticated
  using ((select auth.uid()) = requester_id or (select auth.uid()) = recipient_id);

create or replace function private.send_buddy_request(p_recipient_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_request_id uuid;
  v_existing_status text;
  v_existing_requester uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_recipient_id is null or p_recipient_id = auth.uid() then
    raise exception 'Choose another student to invite' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.profiles p
    where p.id = p_recipient_id and p.is_visible is true
  ) then
    raise exception 'This student is not currently available in buddy suggestions' using errcode = '42501';
  end if;
  if not exists (
    select 1
    from public.student_modules mine
    join public.student_modules theirs on theirs.module_id = mine.module_id
    where mine.student_id = auth.uid()
      and theirs.student_id = p_recipient_id
  ) then
    raise exception 'Buddy invitations require at least one shared module' using errcode = '22023';
  end if;

  select br.status, br.requester_id
    into v_existing_status, v_existing_requester
  from public.buddy_requests br
  where br.status in ('pending','accepted')
    and ((br.requester_id = auth.uid() and br.recipient_id = p_recipient_id)
      or (br.requester_id = p_recipient_id and br.recipient_id = auth.uid()))
  limit 1;

  if found then
    if v_existing_status = 'accepted' then
      raise exception 'You are already paired with this student' using errcode = '23505';
    elsif v_existing_requester = auth.uid() then
      raise exception 'You have already sent this student an invitation' using errcode = '23505';
    else
      raise exception 'This student has already invited you. Check invitations received.' using errcode = '23505';
    end if;
  end if;

  insert into public.buddy_requests (requester_id, recipient_id)
  values (auth.uid(), p_recipient_id)
  returning id into v_request_id;
  return v_request_id;
exception
  when unique_violation then
    raise exception 'An active invitation or pairing already exists for these students' using errcode = '23505';
end;
$$;

create or replace function private.respond_buddy_request(p_request_id uuid, p_action text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_status text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_action not in ('accepted','declined') then
    raise exception 'Invalid invitation response' using errcode = '22023';
  end if;
  update public.buddy_requests
    set status = p_action,
        accepted_at = case when p_action = 'accepted' then now() else null end,
        updated_at = now()
  where id = p_request_id
    and recipient_id = auth.uid()
    and status = 'pending'
  returning status into v_status;
  if v_status is null then
    raise exception 'Invitation not found or no longer pending' using errcode = 'P0002';
  end if;
  return v_status;
end;
$$;

create or replace function private.cancel_buddy_request(p_request_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  update public.buddy_requests
    set status = 'cancelled', updated_at = now()
  where id = p_request_id
    and requester_id = auth.uid()
    and status = 'pending'
  returning id into v_id;
  if v_id is null then
    raise exception 'Invitation not found or no longer pending' using errcode = 'P0002';
  end if;
  return true;
end;
$$;

create or replace function private.get_buddy_matches()
returns table (
  student_id uuid,
  display_name text,
  degree text,
  faculty text,
  year_of_study text,
  region text,
  bio text,
  study_style text,
  meeting_mode text,
  shared_module_codes text[],
  shared_module_count integer
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  return query
  with my_modules as (
    select sm.module_id from public.student_modules sm
    where sm.student_id = auth.uid()
  ),
  candidate_matches as (
    select
      p.id as candidate_id,
      coalesce(nullif(btrim(p.preferred_name),''), nullif(btrim(p.first_name),''), 'Student') as match_name,
      p.degree, p.faculty, p.year_of_study, p.region, p.bio, p.study_style, p.meeting_mode,
      array_agg(distinct m.module_code order by m.module_code) as shared_module_codes
    from public.student_modules candidate_sm
    join my_modules on my_modules.module_id = candidate_sm.module_id
    join public.modules m on m.id = candidate_sm.module_id
    join public.profiles p on p.id = candidate_sm.student_id
    where p.id <> auth.uid()
      and p.is_visible is true
      and not exists (
        select 1 from public.buddy_requests br
        where br.status in ('pending','accepted')
          and ((br.requester_id = auth.uid() and br.recipient_id = p.id)
            or (br.requester_id = p.id and br.recipient_id = auth.uid()))
      )
    group by p.id, p.preferred_name, p.first_name, p.degree, p.faculty,
      p.year_of_study, p.region, p.bio, p.study_style, p.meeting_mode
  )
  select cm.candidate_id, cm.match_name, cm.degree, cm.faculty, cm.year_of_study,
    cm.region, cm.bio, cm.study_style, cm.meeting_mode, cm.shared_module_codes,
    cardinality(cm.shared_module_codes)::integer
  from candidate_matches cm
  order by cardinality(cm.shared_module_codes) desc, cm.match_name asc
  limit 50;
end;
$$;

create or replace function private.get_buddy_activity()
returns table (
  request_id uuid,
  buddy_id uuid,
  display_name text,
  degree text,
  faculty text,
  year_of_study text,
  region text,
  bio text,
  study_style text,
  meeting_mode text,
  shared_module_codes text[],
  status text,
  direction text,
  request_created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  return query
  select
    br.id,
    p.id,
    coalesce(nullif(btrim(p.preferred_name),''), nullif(btrim(p.first_name),''), 'Student'),
    p.degree, p.faculty, p.year_of_study, p.region, p.bio, p.study_style, p.meeting_mode,
    coalesce(shared.module_codes, array[]::text[]),
    br.status,
    case when br.status = 'accepted' then 'paired'
         when br.recipient_id = auth.uid() then 'incoming'
         else 'outgoing' end,
    br.created_at
  from public.buddy_requests br
  join public.profiles p
    on p.id = case when br.requester_id = auth.uid() then br.recipient_id else br.requester_id end
  left join lateral (
    select array_agg(distinct m.module_code order by m.module_code) as module_codes
    from public.student_modules mine
    join public.student_modules theirs on theirs.module_id = mine.module_id
    join public.modules m on m.id = mine.module_id
    where mine.student_id = auth.uid()
      and theirs.student_id = p.id
  ) shared on true
  where (br.requester_id = auth.uid() or br.recipient_id = auth.uid())
    and br.status in ('pending','accepted')
  order by br.created_at desc;
end;
$$;

drop function if exists public.get_buddy_matches();
create or replace function public.get_buddy_matches()
returns table (
  student_id uuid,
  display_name text,
  degree text,
  faculty text,
  year_of_study text,
  region text,
  bio text,
  study_style text,
  meeting_mode text,
  shared_module_codes text[],
  shared_module_count integer
)
language sql
stable
security invoker
set search_path = ''
as $$
  select * from private.get_buddy_matches();
$$;

create or replace function public.get_buddy_activity()
returns table (
  request_id uuid,
  buddy_id uuid,
  display_name text,
  degree text,
  faculty text,
  year_of_study text,
  region text,
  bio text,
  study_style text,
  meeting_mode text,
  shared_module_codes text[],
  status text,
  direction text,
  request_created_at timestamptz
)
language sql
stable
security invoker
set search_path = ''
as $$
  select * from private.get_buddy_activity();
$$;

create or replace function public.send_buddy_request(p_recipient_id uuid)
returns uuid
language sql
security invoker
set search_path = ''
as $$
  select private.send_buddy_request(p_recipient_id);
$$;

create or replace function public.respond_buddy_request(p_request_id uuid, p_action text)
returns text
language sql
security invoker
set search_path = ''
as $$
  select private.respond_buddy_request(p_request_id, p_action);
$$;

create or replace function public.cancel_buddy_request(p_request_id uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$
  select private.cancel_buddy_request(p_request_id);
$$;

revoke all on function private.send_buddy_request(uuid) from public, anon;
revoke all on function private.respond_buddy_request(uuid,text) from public, anon;
revoke all on function private.cancel_buddy_request(uuid) from public, anon;
revoke all on function private.get_buddy_matches() from public, anon;
revoke all on function private.get_buddy_activity() from public, anon;
grant execute on function private.send_buddy_request(uuid) to authenticated;
grant execute on function private.respond_buddy_request(uuid,text) to authenticated;
grant execute on function private.cancel_buddy_request(uuid) to authenticated;
grant execute on function private.get_buddy_matches() to authenticated;
grant execute on function private.get_buddy_activity() to authenticated;

revoke all on function public.get_buddy_matches() from public, anon;
revoke all on function public.get_buddy_activity() from public, anon;
revoke all on function public.send_buddy_request(uuid) from public, anon;
revoke all on function public.respond_buddy_request(uuid,text) from public, anon;
revoke all on function public.cancel_buddy_request(uuid) from public, anon;
grant execute on function public.get_buddy_matches() to authenticated;
grant execute on function public.get_buddy_activity() to authenticated;
grant execute on function public.send_buddy_request(uuid) to authenticated;
grant execute on function public.respond_buddy_request(uuid,text) to authenticated;
grant execute on function public.cancel_buddy_request(uuid) to authenticated;
