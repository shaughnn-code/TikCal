-- Free/busy upgrade: per-show visibility, close friends, busy blocks, and the
-- Plan availability RPC. Enforced in the database, not just the UI.
--
-- 1. events.visibility  who can see a show:
--      friends        all accepted friends (+ any crews it is shared into)
--      close_friends  only people on the owner's close-friends list (+ crews)
--      crews          only members of the crews it is shared into
--      private        only the owner ("Only me")
--      busy_only      only the owner sees it; friends see "busy that night"
--                     through plan_availability(), with no title or venue
--    Existing shows keep what they had: share_friends = true -> 'friends',
--    otherwise 'crews' (shared crews still see it; no crews = only the owner,
--    exactly as before).
--    share_friends stays as a mirror (share_friends = visibility = 'friends')
--    so app builds already installed keep working: when they insert or flip
--    share_friends, a trigger derives visibility from it.
--
-- 2. close_friends      (owner_id, friend_id). Only the owner reads or edits
--    their list; nobody can tell they are on someone's list. Rows only for
--    accepted friends who are not in a blocked pair; unfriending removes them.
--
-- 3. busy_blocks        a private "Busy" entry: date, optional time range,
--    and a label that only the owner can read. Not a show: never in events,
--    so never in Find, the .ics feed, or anyone's calendar. Others learn only
--    "busy" through plan_availability() / session_event_busy().
--
-- 4. plan_availability(p_start, p_end) -> (user_id, day, status) for you and
--    your friends, status 'busy' | 'maybe' (no row = free). Counts owned shows
--    (not 'private' ones, except your own), RSVPs ('in' = busy, 'maybe' =
--    maybe), and busy blocks that touch the night (5pm-midnight).
--
-- 5. Every place that re-implemented "who can see this show" now uses one
--    rule, private.can_view_event(): the events SELECT policy, report_content,
--    nudge_event and crew_show_stats. Blocks are enforced in it too, so a show
--    from someone in a blocked pair is hidden by the database, not only the
--    client. The .ics edge function mirrors the same rule (see
--    supabase/functions/_shared/feedVisibility.js).
--
-- 6. session_event_busy() (Sync's TikCal fill) also counts RSVP'd-in shows and
--    busy blocks, and skips 'private' shows. Same signature and row shape plus
--    a 'kind' field; the Sync guest-token RPCs from 20261110130000 are untouched.
--
-- 7. cleanup_expired_overlaps() now returns how many sessions it deleted.
--    Scheduling it is a manual step (pg_cron), see the bottom of this file.
--
-- Postgres grants EXECUTE on new functions to PUBLIC, so every function here
-- is revoked from public first, then granted explicitly (see CLAUDE.md).
-- New tables get no default grants (Data API rule since 2026-10-30), so every
-- table grant is explicit too. Re-runnable; one transaction.

begin;
-- ── 1. events.visibility ────────────────────────────────────────────────────
alter table public.events add column if not exists visibility text;
update public.events
   set visibility = case when share_friends then 'friends' else 'crews' end
 where visibility is null;
do $$
begin
  if not exists (select 1 from pg_constraint
                  where conrelid = 'public.events'::regclass and conname = 'events_visibility_check') then
    alter table public.events add constraint events_visibility_check
      check (visibility in ('friends', 'close_friends', 'crews', 'private', 'busy_only'));
  end if;
end $$;
alter table public.events alter column visibility set not null;
-- Keeps visibility and share_friends consistent for old and new clients.
--   insert without visibility          -> from share_friends
--   update that changes visibility     -> visibility wins
--   update that only flips share_friends (old builds' "Share with friends")
--                                      -> true = 'friends'; false turns a
--                                         'friends' show into 'crews'
-- share_friends is then always (visibility = 'friends').
create or replace function private.events_sync_visibility()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if new.visibility is null then
      new.visibility := case when coalesce(new.share_friends, false) then 'friends' else 'crews' end;
    end if;
  elsif new.visibility is not distinct from old.visibility
        and new.share_friends is distinct from old.share_friends then
    new.visibility := case
      when new.share_friends then 'friends'
      when old.visibility = 'friends' then 'crews'
      else old.visibility
    end;
  end if;
  new.share_friends := (new.visibility = 'friends');
  return new;
end;
$$;
revoke execute on function private.events_sync_visibility() from public, anon, authenticated;
drop trigger if exists events_sync_visibility on public.events;
create trigger events_sync_visibility
  before insert or update on public.events
  for each row execute function private.events_sync_visibility();
create index if not exists events_owner_date_idx on public.events (owner_id, event_date);
create index if not exists event_rsvps_user_idx on public.event_rsvps (user_id);
-- ── 2. close_friends ────────────────────────────────────────────────────────
create table if not exists public.close_friends (
  owner_id   uuid not null references auth.users(id) on delete cascade,
  friend_id  uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (owner_id, friend_id),
  check (owner_id <> friend_id)
);
alter table public.close_friends enable row level security;
drop policy if exists "read own close friends" on public.close_friends;
create policy "read own close friends" on public.close_friends
  for select to authenticated using (owner_id = (select auth.uid()));
drop policy if exists "add close friend" on public.close_friends;
create policy "add close friend" on public.close_friends
  for insert to authenticated
  with check (owner_id = (select auth.uid())
              and private.are_friends(owner_id, friend_id)
              and not private.is_blocked_pair(owner_id, friend_id));
drop policy if exists "remove close friend" on public.close_friends;
create policy "remove close friend" on public.close_friends
  for delete to authenticated using (owner_id = (select auth.uid()));
-- No UPDATE policy: rows are added or removed, never edited.
revoke all on public.close_friends from public, anon, authenticated;
grant select, insert, delete on public.close_friends to authenticated;
-- The .ics edge function (service role) needs it to rebuild visibility.
grant select on public.close_friends to service_role;
-- True when viewer is on owner's close-friends list and they are still friends.
create or replace function private.is_close_friend(p_owner uuid, p_viewer uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.close_friends cf
     where cf.owner_id = p_owner and cf.friend_id = p_viewer
  ) and private.are_friends(p_owner, p_viewer);
$$;
revoke execute on function private.is_close_friend(uuid, uuid) from public, anon, authenticated;
-- Unfriending (or block_user, which deletes the friendship) drops the pair
-- from both close-friends lists, so a later re-friend starts clean.
create or replace function private.close_friends_on_unfriend()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.close_friends
   where (owner_id = old.requester_id and friend_id = old.addressee_id)
      or (owner_id = old.addressee_id and friend_id = old.requester_id);
  return old;
end;
$$;
revoke execute on function private.close_friends_on_unfriend() from public, anon, authenticated;
drop trigger if exists close_friends_on_unfriend on public.friendships;
create trigger close_friends_on_unfriend
  after delete on public.friendships
  for each row execute function private.close_friends_on_unfriend();
-- ── 5. One visibility rule ──────────────────────────────────────────────────
-- Can p_viewer see the details (title, venue, ...) of this show?
-- busy_only and private shows are never visible to anyone but the owner.
create or replace function private.can_view_event(
  p_event      uuid,
  p_owner      uuid,
  p_visibility text,
  p_viewer     uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_viewer is not null and (
    p_owner = p_viewer
    or (
      not private.is_blocked_pair(p_owner, p_viewer)
      and case p_visibility
        when 'friends'       then private.are_friends(p_owner, p_viewer)
                                  or private.event_visible_via_crew(p_event, p_viewer)
        when 'close_friends' then private.is_close_friend(p_owner, p_viewer)
                                  or private.event_visible_via_crew(p_event, p_viewer)
        when 'crews'         then private.event_visible_via_crew(p_event, p_viewer)
        else false
      end
    )
  );
$$;
revoke execute on function private.can_view_event(uuid, uuid, text, uuid) from public, anon;
-- Called from the events SELECT policy, which runs as the caller.
grant execute on function private.can_view_event(uuid, uuid, text, uuid) to authenticated;
drop policy if exists events_select on public.events;
create policy events_select on public.events
  for select to authenticated
  using (owner_id = (select auth.uid())
         or private.can_view_event(id, owner_id, visibility, (select auth.uid())));
-- report_content: same as 20261109120000, with the visibility check swapped
-- for can_view_event().
create or replace function public.report_content(
  p_user    uuid default null,
  p_event   uuid default null,
  p_reason  text default 'other',
  p_details text default ''
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  me      uuid := auth.uid();
  target  uuid := p_user;
  new_id  uuid;
begin
  if me is null then
    raise exception 'Not signed in.';
  end if;
  if p_user is null and p_event is null then
    raise exception 'Say who or what you are reporting.';
  end if;

  if p_event is not null then
    -- Same visibility rule as the events SELECT policy, so a report can't be
    -- used to probe for shows you can't see. Missing and hidden read the same.
    select e.owner_id into target
    from public.events e
    where e.id = p_event
      and private.can_view_event(e.id, e.owner_id, e.visibility, me);
    if not found then
      raise exception 'That show no longer exists.';
    end if;
  end if;

  if target = me then
    raise exception 'You can''t report yourself.';
  end if;

  if (select count(*) from public.user_reports
      where reporter_id = me and created_at > now() - interval '1 day') >= 20 then
    raise exception 'You''ve sent a lot of reports today. We''re reviewing them.';
  end if;

  insert into public.user_reports (reporter_id, reported_user_id, event_id, reason, details)
  values (me, target, p_event, coalesce(p_reason, 'other'), left(coalesce(p_details, ''), 1000))
  returning id into new_id;

  return new_id;
end;
$$;
revoke execute on function public.report_content(uuid, uuid, text, text) from public, anon;
grant execute on function public.report_content(uuid, uuid, text, text) to authenticated;
-- nudge_event: only people who can actually open the show get a nudge.
create or replace function public.nudge_event(
  p_event uuid,
  p_users uuid[] default '{}',
  p_crews uuid[] default '{}'
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  me       uuid := auth.uid();
  ev       public.events%rowtype;
  has_crew boolean;
  n        integer;
begin
  if me is null then
    raise exception 'Not signed in.';
  end if;

  select * into ev from public.events where id = p_event and owner_id = me;
  if not found then
    raise exception 'You can only nudge people about your own shows.';
  end if;

  select exists (select 1 from public.event_crews where event_id = p_event) into has_crew;
  if ev.visibility in ('private', 'busy_only') or (ev.visibility = 'crews' and not has_crew) then
    raise exception 'Share this show with friends or a crew before nudging.';
  end if;

  with picked as (
    select unnest(coalesce(p_users, '{}')) as uid
    union
    select cm.user_id
    from public.crew_members cm
    join public.event_crews ec on ec.crew_id = cm.crew_id and ec.event_id = p_event
    where cm.crew_id = any (coalesce(p_crews, '{}'))
  ),
  allowed as (
    select p.uid
    from picked p
    where p.uid is not null
      and p.uid <> me
      and private.can_view_event(p_event, me, ev.visibility, p.uid)
  ),
  ins as (
    insert into public.event_nudges (event_id, sender_id, recipient_id)
    select p_event, me, a.uid from allowed a
    on conflict (event_id, sender_id, recipient_id) do nothing
    returning 1
  )
  select count(*) into n from ins;

  return n;
end;
$$;
revoke execute on function public.nudge_event(uuid, uuid[], uuid[]) from public, anon;
grant execute on function public.nudge_event(uuid, uuid[], uuid[]) to authenticated;
-- crew_show_stats: a show switched to private / busy-only stops counting for
-- the crew even if its event_crews rows are still there.
create or replace function public.crew_show_stats(p_crew uuid)
returns table (
  user_id uuid,
  name text,
  totem text,
  shows_count bigint,
  venues_count bigint
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    e.owner_id as user_id,
    p.name,
    p.totem,
    count(distinct e.id) as shows_count,
    count(distinct e.venue) filter (where e.venue is not null and e.venue <> '') as venues_count
  from public.event_crews ec
  join public.events e on e.id = ec.event_id
  join public.profiles p on p.id = e.owner_id
  where ec.crew_id = p_crew
    and e.event_date < current_date
    and e.visibility in ('friends', 'close_friends', 'crews')
    and private.is_crew_member(p_crew, auth.uid())
  group by e.owner_id, p.name, p.totem
  order by shows_count desc, venues_count desc;
$$;
revoke execute on function public.crew_show_stats(uuid) from public, anon;
grant execute on function public.crew_show_stats(uuid) to authenticated;
-- ── 3. busy_blocks ──────────────────────────────────────────────────────────
create table if not exists public.busy_blocks (
  id         uuid primary key default gen_random_uuid(),
  owner_id   uuid not null default auth.uid() references auth.users(id) on delete cascade,
  block_date date not null,
  start_time time,
  end_time   time,          -- end <= start means it runs past midnight
  label      text not null default '' check (char_length(label) <= 80),
  created_at timestamptz not null default now(),
  check ((start_time is null) = (end_time is null))
);
create index if not exists busy_blocks_owner_date_idx on public.busy_blocks (owner_id, block_date);
alter table public.busy_blocks enable row level security;
-- Owner only, for every command. Others never read a row (not even the date);
-- they learn "busy" only through the definer RPCs below.
drop policy if exists "own busy blocks select" on public.busy_blocks;
create policy "own busy blocks select" on public.busy_blocks
  for select to authenticated using (owner_id = (select auth.uid()));
drop policy if exists "own busy blocks insert" on public.busy_blocks;
create policy "own busy blocks insert" on public.busy_blocks
  for insert to authenticated with check (owner_id = (select auth.uid()));
drop policy if exists "own busy blocks update" on public.busy_blocks;
create policy "own busy blocks update" on public.busy_blocks
  for update to authenticated
  using (owner_id = (select auth.uid()))
  with check (owner_id = (select auth.uid()));
drop policy if exists "own busy blocks delete" on public.busy_blocks;
create policy "own busy blocks delete" on public.busy_blocks
  for delete to authenticated using (owner_id = (select auth.uid()));
revoke all on public.busy_blocks from public, anon, authenticated;
grant select, insert, update, delete on public.busy_blocks to authenticated;
-- Does a block touch the night (5pm-midnight)? All-day blocks always do.
-- Mirrors blockTouchesNight() in src/lib/plan/availability.js.
create or replace function private.busy_block_touches_night(p_start time, p_end time)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select p_start is null or p_end is null or p_end <= p_start or p_end > time '17:00';
$$;
revoke execute on function private.busy_block_touches_night(time, time) from public, anon, authenticated;
-- ── 4. plan_availability ────────────────────────────────────────────────────
-- Free/busy/maybe for you + your friends over a date range. Returns only
-- (user_id, day, status); no titles, venues, labels or event ids. Missing
-- (user, day) = free.
create or replace function public.plan_availability(p_start date, p_end date)
returns table (user_id uuid, day date, status text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := auth.uid();
begin
  if me is null then
    raise exception 'Not signed in.';
  end if;
  if p_start is null or p_end is null or p_end < p_start or p_end - p_start > 120 then
    raise exception 'Pick a range of up to 120 days.';
  end if;

  return query
  with people as (
    select me as uid
    union
    select case when f.requester_id = me then f.addressee_id else f.requester_id end
      from public.friendships f
     where f.status = 'accepted' and (f.requester_id = me or f.addressee_id = me)
  ),
  ok as (
    select pp.uid from people pp
     where pp.uid = me or not private.is_blocked_pair(me, pp.uid)
  ),
  marks as (
    -- Shows they own. Your own private shows count for you only.
    select e.owner_id as uid, e.event_date as d, 2 as lvl
      from public.events e
      join ok on ok.uid = e.owner_id
     where e.event_date between p_start and p_end
       and (e.owner_id = me or e.visibility <> 'private')
    union all
    -- RSVPs: in = busy, maybe = maybe.
    select r.user_id, e.event_date, case when r.status = 'in' then 2 else 1 end
      from public.event_rsvps r
      join ok on ok.uid = r.user_id
      join public.events e on e.id = r.event_id
     where r.status in ('in', 'maybe')
       and e.event_date between p_start and p_end
       and (r.user_id = me or e.visibility <> 'private')
    union all
    -- Busy blocks that touch the night.
    select b.owner_id, b.block_date, 2
      from public.busy_blocks b
      join ok on ok.uid = b.owner_id
     where b.block_date between p_start and p_end
       and private.busy_block_touches_night(b.start_time, b.end_time)
  )
  select m.uid, m.d, case when max(m.lvl) >= 2 then 'busy' else 'maybe' end
    from marks m
   group by m.uid, m.d;
end;
$$;
revoke execute on function public.plan_availability(date, date) from public, anon;
grant execute on function public.plan_availability(date, date) to authenticated;
-- ── 6. Sync TikCal fill ─────────────────────────────────────────────────────
-- Same contract as 20260707000001 (participant_id, event_id, event_date per
-- row, only for participants who opted TikCal in), now also counting shows
-- they RSVP'd "in" to and their busy blocks. 'private' shows are skipped.
-- kind: 'show' | 'rsvp' | 'busy'. Busy rows carry no event_id and no label,
-- only start_time / end_time (null = all day) so the app can pick dayparts.
create or replace function public.session_event_busy(p_session_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_s    public.overlap_sessions;
  v_rows jsonb;
begin
  select * into v_s from public.overlap_sessions where id = p_session_id;
  if not found then return '[]'::jsonb; end if;
  if v_s.expires_at < now() then return '[]'::jsonb; end if;

  with opted as (
    select p.id, p.user_id
      from public.overlap_participants p
     where p.session_id = p_session_id
       and p.user_id is not null
       and coalesce((p.sources->>'tikcal')::boolean, false)
  ),
  rows_ as (
    select pg_catalog.jsonb_build_object(
             'participant_id', o.id, 'event_id', e.id, 'event_date', e.event_date, 'kind', 'show') as r
      from opted o
      join public.events e on e.owner_id = o.user_id
     where e.event_date between v_s.range_start and v_s.range_end
       and e.visibility <> 'private'
    union all
    select pg_catalog.jsonb_build_object(
             'participant_id', o.id, 'event_id', e.id, 'event_date', e.event_date, 'kind', 'rsvp')
      from opted o
      join public.event_rsvps rv on rv.user_id = o.user_id and rv.status = 'in'
      join public.events e on e.id = rv.event_id
     where e.event_date between v_s.range_start and v_s.range_end
       and e.visibility <> 'private'
       and e.owner_id <> o.user_id
    union all
    select pg_catalog.jsonb_build_object(
             'participant_id', o.id, 'event_id', null, 'event_date', b.block_date, 'kind', 'busy',
             'start_time', b.start_time, 'end_time', b.end_time)
      from opted o
      join public.busy_blocks b on b.owner_id = o.user_id
     where b.block_date between v_s.range_start and v_s.range_end
  )
  select coalesce(pg_catalog.jsonb_agg(r), '[]'::jsonb) into v_rows from rows_;

  return v_rows;
end;
$$;
revoke execute on function public.session_event_busy(uuid) from public;
grant execute on function public.session_event_busy(uuid) to anon, authenticated;
-- ── 7. Expired Sync sessions ────────────────────────────────────────────────
-- Deletes expired sessions (participants and guest tokens cascade) and returns
-- how many went. Not callable through the Data API. To run it nightly, enable
-- pg_cron in the dashboard (Database -> Extensions), then in the SQL Editor:
--   select cron.schedule('overlap-cleanup', '0 4 * * *',
--                        $$select public.cleanup_expired_overlaps()$$);
drop function if exists public.cleanup_expired_overlaps();
create function public.cleanup_expired_overlaps()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  n integer;
begin
  delete from public.overlap_sessions where expires_at < now();
  get diagnostics n = row_count;
  return n;
end;
$$;
revoke execute on function public.cleanup_expired_overlaps() from public, anon, authenticated;
commit;
