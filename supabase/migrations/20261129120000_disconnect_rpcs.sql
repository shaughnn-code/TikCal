-- Disconnect RPCs for Spotify and Google Calendar.
--
-- Bug: music_connections and calendar_connections have a DELETE policy but
-- (deliberately) no SELECT policy, so tokens can't be read from the client.
-- Postgres only deletes rows the caller can SELECT, so the client-side
-- `.delete()` matched 0 rows and silently left OAuth tokens behind after
-- "unlink". These SECURITY DEFINER functions do the delete server-side,
-- scoped to auth.uid().

create or replace function public.disconnect_spotify()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  uid uuid := auth.uid();
begin
  if uid is null then
    raise exception 'not authenticated';
  end if;
  delete from public.music_connections where user_id = uid and provider = 'spotify';
  delete from public.music_artists where user_id = uid and provider = 'spotify';
  update public.profiles set spotify_name = null where id = uid;
end;
$$;

create or replace function public.disconnect_google()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  uid uuid := auth.uid();
begin
  if uid is null then
    raise exception 'not authenticated';
  end if;
  delete from public.calendar_connections where user_id = uid;
  update public.profiles set google_calendar_email = null where id = uid;
end;
$$;

-- EXECUTE is granted to PUBLIC by default; revoke there first, then grant back.
revoke execute on function public.disconnect_spotify() from public, anon;
revoke execute on function public.disconnect_google() from public, anon;
grant execute on function public.disconnect_spotify() to authenticated;
grant execute on function public.disconnect_google() to authenticated;
