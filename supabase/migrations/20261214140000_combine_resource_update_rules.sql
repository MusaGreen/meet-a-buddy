-- Keep student pending-resource edits and moderator status changes in one
-- update policy so both paths remain explicit and efficient.

drop policy if exists "Students can update their own pending resources" on public.resources;
drop policy if exists "Moderators can moderate pending resources" on public.resources;

create policy "Owners and moderators can update resources"
on public.resources for update to authenticated
using (
  (uploaded_by = (select auth.uid()) and status = 'pending')
  or (status = 'pending' and (select public.is_moderator()))
)
with check (
  (uploaded_by = (select auth.uid()) and status = 'pending')
  or (status in ('approved', 'rejected') and (select public.is_moderator()))
);

