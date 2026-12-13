-- Reuse the existing unique group membership index and simplify resource
-- policies while keeping moderation available to allowlisted moderators.

drop index if exists public.group_members_group_student_key;

drop policy if exists "Moderators can view pending resources" on public.resources;
drop policy if exists "Students can view approved resources" on public.resources;
create policy "Students and moderators can view resources"
on public.resources for select to authenticated
using (
  status = 'approved'
  or uploaded_by = (select auth.uid())
  or (select public.is_moderator())
);

create or replace function public.is_moderator()
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select exists (
    select 1 from public.moderators m where m.user_id = auth.uid()
  );
$$;

drop policy if exists "Moderators can check their own role" on public.moderators;
create policy "Moderators can check their own role"
on public.moderators for select to authenticated
using (user_id = (select auth.uid()));

revoke all on function public.is_moderator() from public, anon;
grant execute on function public.is_moderator() to authenticated;

revoke update on table public.resources from authenticated;
grant update (status) on table public.resources to authenticated;

drop policy if exists "Moderators can moderate pending resources" on public.resources;
create policy "Moderators can moderate pending resources"
on public.resources for update to authenticated
using (
  status = 'pending'
  and (select public.is_moderator())
)
with check (
  status in ('approved', 'rejected')
  and (select public.is_moderator())
);

create or replace function public.moderate_resource(p_resource_id uuid, p_new_status text)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to moderate resources.';
  end if;

  if not public.is_moderator() then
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

revoke all on function public.moderate_resource(uuid, text) from public, anon;
grant execute on function public.moderate_resource(uuid, text) to authenticated;

