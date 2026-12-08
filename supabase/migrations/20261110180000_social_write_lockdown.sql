-- Lock down direct writes to friendships and crew_invites.
--
-- The live policies (built in the dashboard) checked who you were but not
-- what you wrote:
--   * friendships_insert only required requester_id = you, so anyone could
--     insert status = 'accepted' and become a friend without consent.
--   * friendships_update let the requester accept their own request, and let
--     either side rewrite requester_id / addressee_id.
--   * crew_invites_update had no WITH CHECK, so an inviter could repoint an
--     invite at any crew and themselves, flip it to 'pending', and then join
--     through crew_members_insert. An invitee could also reopen a declined one.
--
-- After this migration:
--   * friendships: insert only as yourself and only as 'pending'. Only the
--     addressee can update, only pending -> accepted, only status/updated_at.
--     Cancelling, declining and unfriending stay as DELETE (unchanged).
--   * crew_invites: insert only as 'pending'. Only the invitee can update,
--     only pending -> declined, only the status column. Accepting stays in
--     accept_crew_invite() (security definer, already requires pending).
-- The restrictive blocked-pair policies are untouched.

-- ── friendships ───────────────────────────────────────────────────────────
drop policy if exists friendships_insert on public.friendships;
create policy friendships_insert on public.friendships
  for insert to authenticated
  with check (requester_id = auth.uid() and status = 'pending');

drop policy if exists friendships_update on public.friendships;
create policy friendships_update on public.friendships
  for update to authenticated
  using (addressee_id = auth.uid() and status = 'pending')
  with check (addressee_id = auth.uid() and status = 'accepted');

revoke update on public.friendships from anon, authenticated;
grant update (status, updated_at) on public.friendships to authenticated;

-- ── crew_invites ──────────────────────────────────────────────────────────
drop policy if exists crew_invites_insert on public.crew_invites;
create policy crew_invites_insert on public.crew_invites
  for insert to authenticated
  with check (
    inviter_id = auth.uid()
    and status = 'pending'
    and private.is_crew_member(crew_id, auth.uid())
  );

drop policy if exists crew_invites_update on public.crew_invites;
create policy crew_invites_update on public.crew_invites
  for update to authenticated
  using (invitee_id = auth.uid() and status = 'pending')
  with check (invitee_id = auth.uid() and status = 'declined');

revoke update on public.crew_invites from anon, authenticated;
grant update (status) on public.crew_invites to authenticated;
