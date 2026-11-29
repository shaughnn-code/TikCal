import { supabase, supabaseUrl } from '../supabaseClient.js'
import { platform } from './platform.js'
import { withoutBlockedEvents } from './blocking.js'

// Ids of people the signed-in user blocked (RLS returns only their own rows).
async function myBlockedIds() {
  const { data } = await supabase.from('user_blocks').select('blocked_id')
  return new Set((data || []).map((r) => r.blocked_id))
}

// events.owner_id references auth.users, so PostgREST can't embed profiles
// directly. We fetch events (RLS scopes them to owner + friends + crews) and
// hydrate owner display info, shared-crew colors, and RSVP tallies in follow-up
// queries.
export async function fetchVisibleEvents() {
  const { data: events, error } = await supabase
    .from('events')
    .select('*')
    .order('event_date', { ascending: true })
  if (error) throw error
  if (!events.length) return []

  const ids = events.map((e) => e.id)
  const ownerIds = [...new Set(events.map((e) => e.owner_id))]

  const [{ data: profiles }, { data: ec }, { data: rsvps }] = await Promise.all([
    supabase.from('profiles').select('id, name, totem').in('id', ownerIds),
    supabase.from('event_crews').select('event_id, crew_id, crews(name, color)').in('event_id', ids),
    supabase.from('event_rsvps').select('event_id, user_id, status').in('event_id', ids),
  ])

  const owners = Object.fromEntries((profiles || []).map((p) => [p.id, p]))
  const crewsByEvent = groupBy(ec || [], 'event_id', (r) => ({
    crew_id: r.crew_id,
    name: r.crews?.name || null,
    color: r.crews?.color || null,
  }))
  const rsvpsByEvent = groupBy(rsvps || [], 'event_id', (r) => ({ user_id: r.user_id, status: r.status }))

  const { data: { session } } = await supabase.auth.getSession()
  const blocked = await myBlockedIds()
  return withoutBlockedEvents(
    events.map((e) => ({
      ...e,
      owner: owners[e.owner_id] || null,
      crews: crewsByEvent[e.id] || [],
      rsvps: rsvpsByEvent[e.id] || [],
    })),
    blocked,
    session?.user?.id,
  )
}

// Small grouping helper: rows → { [key]: mapped[] }.
function groupBy(rows, key, map) {
  const out = {}
  for (const r of rows) (out[r[key]] = out[r[key]] || []).push(map(r))
  return out
}

export async function fetchEvent(id) {
  const { data: event, error } = await supabase
    .from('events')
    .select('*')
    .eq('id', id)
    .maybeSingle()
  if (error) throw error
  if (!event) return null
  // A show by someone you blocked reads as not found.
  const { data: { session } } = await supabase.auth.getSession()
  const blocked = await myBlockedIds()
  if (event.owner_id !== session?.user?.id && blocked.has(event.owner_id)) return null
  const { data: owner } = await supabase
    .from('profiles')
    .select('id, name, totem')
    .eq('id', event.owner_id)
    .maybeSingle()
  // Crews this event is shared into (only those the viewer can see).
  const { data: ec } = await supabase
    .from('event_crews')
    .select('crew_id, crews(name, color)')
    .eq('event_id', id)
  // RSVPs, hydrated with each attendee's display info.
  const { data: rsvpRows } = await supabase
    .from('event_rsvps')
    .select('user_id, status, updated_at')
    .eq('event_id', id)
  let rsvps = []
  if (rsvpRows?.length) {
    const { data: rp } = await supabase
      .from('profiles')
      .select('id, name, totem')
      .in('id', rsvpRows.map((r) => r.user_id))
    const byId = Object.fromEntries((rp || []).map((p) => [p.id, p]))
    rsvps = rsvpRows
      .filter((r) => !blocked.has(r.user_id))
      .map((r) => ({ ...r, profile: byId[r.user_id] || null }))
  }
  const crews = (ec || []).map((c) => ({ crew_id: c.crew_id, name: c.crews?.name || null, color: c.crews?.color || null }))
  return { ...event, owner: owner || null, crews, rsvps }
}

// Set (or change) the current user's RSVP on an event.
export async function setRsvp(eventId, userId, status) {
  return supabase
    .from('event_rsvps')
    .upsert({ event_id: eventId, user_id: userId, status, updated_at: new Date().toISOString() }, { onConflict: 'event_id,user_id' })
}

// Clear the current user's RSVP entirely.
export async function clearRsvp(eventId, userId) {
  return supabase.from('event_rsvps').delete().eq('event_id', eventId).eq('user_id', userId)
}

// The current user's email-import token (creates one on first read).
export async function getInboxToken(userId) {
  let { data } = await supabase.from('user_inbox').select('token').eq('user_id', userId).maybeSingle()
  if (!data) {
    const ins = await supabase.from('user_inbox').insert({ user_id: userId }).select('token').single()
    data = ins.data
  }
  return data?.token || null
}

// How many events the auto-import pipeline has landed for this user, and
// when the most recent one arrived — proof-of-life for the auto_import card.
export async function getAutoImportStatus(userId) {
  const { data } = await supabase
    .from('events')
    .select('event_date')
    .eq('owner_id', userId)
    .ilike('notes', '%(auto-imported from email)%')
    .order('event_date', { ascending: false })
  const count = data?.length || 0
  return { count, lastDate: count ? data[0].event_date : null }
}

// The current user's .ics feed token (creates one on first read).
export async function getFeedToken(userId) {
  let { data } = await supabase.from('calendar_feeds').select('token').eq('user_id', userId).maybeSingle()
  if (!data) {
    const ins = await supabase.from('calendar_feeds').insert({ user_id: userId }).select('token').single()
    data = ins.data
  }
  return data?.token || null
}

// Rotate the feed token (invalidates any previously shared subscribe URL).
export async function rotateFeedToken(userId) {
  const token = crypto.randomUUID()
  const { error } = await supabase.from('calendar_feeds').upsert({ user_id: userId, token }, { onConflict: 'user_id' })
  if (error) throw error
  return token
}

// Build the subscribe URLs for a feed token. `webcal:` prompts the OS calendar
// to subscribe; `https:` is the raw feed (and a Google "add by URL" target).
export function feedUrls(token) {
  const https = `${supabaseUrl}/functions/v1/ics?token=${token}`
  return { https, webcal: https.replace(/^https?:/, 'webcal:') }
}

// supabase-js reports any non-2xx as a generic "Edge Function returned a
// non-2xx status code" and leaves the function's real answer on the response.
// Our functions reply { error: '…' }, so dig that out for the user.
async function fnError(error) {
  try {
    const body = await error?.context?.json?.()
    if (body?.error) return new Error(body.error)
  } catch {
    /* body wasn't JSON -- fall through to the generic message */
  }
  return error
}

// Kick off Google Calendar OAuth: returns the consent URL to redirect to.
// Platform travels with the state row so the callback (which Google redirects
// to directly, with no JWT or app context) knows whether to hand control back
// via a tikcal:// deep link (native) or a plain https redirect (web).
export async function startGoogleConnect() {
  const { data, error } = await supabase.functions.invoke('google-oauth-start', {
    body: { platform: platform() },
  })
  if (error) throw await fnError(error)
  if (data?.error) throw new Error(data.error)
  return data.url
}

// Read the user's Google busy blocks for a window (empty if not connected).
export async function getGoogleBusy(timeMin, timeMax) {
  try {
    const { data, error } = await supabase.functions.invoke('google-freebusy', { body: { timeMin, timeMax } })
    if (error || !data) return { connected: false, busy: [] }
    return data
  } catch {
    return { connected: false, busy: [] }
  }
}

// Forget the Google connection (clears tokens + the connected indicator).
// Server-side RPC: calendar_connections has no SELECT policy (tokens stay
// unreadable), so a client .delete() matches 0 rows and silently keeps tokens.
// eslint-disable-next-line no-unused-vars
export async function disconnectGoogle(userId) {
  const { error } = await supabase.rpc('disconnect_google')
  if (error) throw error
}

// ─── MUSIC TASTE (Spotify / Apple Music) ────────────────────────────────────

// Kick off Spotify OAuth: returns the authorize URL to redirect to. Same
// platform-in-state-row reasoning as startGoogleConnect above.
export async function startSpotifyConnect() {
  const { data, error } = await supabase.functions.invoke('spotify-oauth-start', {
    body: { platform: platform() },
  })
  if (error) throw await fnError(error)
  if (data?.error) throw new Error(data.error)
  return data.url
}

// Re-pull the user's Spotify artists (refreshes the token server-side).
export async function syncSpotify() {
  const { data, error } = await supabase.functions.invoke('spotify-sync')
  if (error) throw error
  return data
}

// Server-side RPC for the same reason as disconnectGoogle (music_connections
// has no SELECT policy, so a client delete silently leaves the tokens).
// eslint-disable-next-line no-unused-vars
export async function disconnectSpotify(userId) {
  const { error } = await supabase.rpc('disconnect_spotify')
  if (error) throw error
}

// The user's saved artists (across providers), lowest rank = most listened.
export async function fetchMyArtists(userId) {
  const { data } = await supabase
    .from('music_artists')
    .select('provider, artist_name, artist_norm, rank')
    .eq('user_id', userId)
    .order('rank', { ascending: true })
  return data || []
}

// ─── DISCOVERY (Ticketmaster, RA, DICE) ───────────────────────────────────────

// Search upcoming NYC music events. Returns { configured, events }.
export async function fetchTicketmaster(params = {}) {
  try {
    const { data, error } = await supabase.functions.invoke('ticketmaster-events', { body: params })
    if (error || !data) return { configured: false, events: [], error: error?.message || 'no response' }
    return data
  } catch (e) {
    return { configured: false, events: [], error: e?.message || 'request failed' }
  }
}

// Search upcoming NYC events on Resident Advisor (via the parse.bot RA API
// wrapper — unofficial, free tier). Same { configured, events } shape as
// fetchTicketmaster so Discover can merge both sources.
export async function fetchRA(params = {}) {
  try {
    const { data, error } = await supabase.functions.invoke('ra-events', { body: params })
    if (error || !data) return { configured: false, events: [], error: error?.message || 'no response' }
    return data
  } catch (e) {
    return { configured: false, events: [], error: e?.message || 'request failed' }
  }
}

// Search upcoming NYC events on DICE (via the parse.bot DICE Events API
// wrapper — unofficial, free tier). Same { configured, events } shape so
// Discover can merge all three sources.
export async function fetchDice(params = {}) {
  try {
    const { data, error } = await supabase.functions.invoke('dice-events', { body: params })
    if (error || !data) return { configured: false, events: [], error: error?.message || 'no response' }
    return data
  } catch (e) {
    return { configured: false, events: [], error: e?.message || 'request failed' }
  }
}

// EDM subgenre tags for Discover events (Jev via the tag-subgenres edge
// function, cached in event_subgenres). Returns { "<source>:<id>": { subgenre } }.
// Best effort: Discover works without tags, so any failure resolves to {}.
export async function fetchSubgenreTags(events) {
  const slim = events.map((e) => ({
    source: e.source,
    id: e.id,
    title: e.title,
    artist: e.artist,
    venue: e.venue,
    genre: e.genre,
  }))
  try {
    const { data, error } = await supabase.functions.invoke('tag-subgenres', { body: { events: slim } })
    if (error || !data?.tags) return {}
    return data.tags
  } catch {
    return {}
  }
}

// Add a discovered show to the user's own calendar.
export async function addDiscoveredEvent(userId, ev) {
  return supabase.from('events').insert({
    owner_id: userId,
    title: ev.title,
    artist: ev.artist || '',
    event_date: ev.date,
    venue: ev.venue || '',
    notes: ev.url ? `Tickets: ${ev.url}` : '',
    share_friends: false,
  })
}

// Crews the current user belongs to. RLS on crew_members lets a member see
// every membership row for crews they're in (not just their own), so this
// must filter to the caller's own rows explicitly — otherwise a crew with N
// members returns N duplicate rows here.
export async function fetchMyCrews(userId) {
  const { data, error } = await supabase
    .from('crew_members')
    .select('role, crews(id, name, description, owner_id, color)')
    .eq('user_id', userId)
    .order('joined_at', { ascending: true })
  if (error) throw error
  return (data || []).map((r) => ({ ...r.crews, role: r.role }))
}
