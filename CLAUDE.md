# TikCal

React 18 + Vite 5 + Tailwind 3 + Supabase. ESM (`"type": "module"`).

## Commands

- `npm run dev` — Vite dev server on **http://localhost:5173**
- `npm run build` — production build (must pass before any commit)
- `npm test` — `node --test` over `src/**/*.test.js`

## gstack

Use the `/browse` skill from gstack for all web browsing. Never use the `mcp__claude-in-chrome__*` tools.

If gstack isn't installed on this machine, install it (team mode, auto-updates each session):

```bash
git clone --depth 1 https://github.com/garrytan/gstack.git ~/.claude/skills/gstack
cd ~/.claude/skills/gstack && ./setup --team
```

Available gstack skills: `/office-hours`, `/plan-ceo-review`, `/plan-eng-review`, `/plan-design-review`, `/design-consultation`, `/design-shotgun`, `/design-html`, `/review`, `/deslop-shared-libs`, `/ship`, `/land-and-deploy`, `/canary`, `/benchmark`, `/browse`, `/connect-chrome`, `/qa`, `/qa-only`, `/design-review`, `/scrape`, `/setup-browser-cookies`, `/setup-deploy`, `/setup-gbrain`, `/retro`, `/investigate`, `/document-release`, `/document-generate`, `/codex`, `/cso`, `/autoplan`, `/plan-devex-review`, `/devex-review`, `/careful`, `/freeze`, `/guard`, `/unfreeze`, `/gstack-upgrade`, `/learn`.

## Screenshot Workflow

See the `screenshot` skill (`.claude/skills/screenshot/SKILL.md`) for capturing and reviewing app screenshots — the `screenshot.mjs` helper, its flags, and how to analyze the output.

## Design tokens ("Aurora")

Defined in `tailwind.config.js` / `src/index.css`. Rebranded from the old cyan
"Wide Ice" theme in commit `e4301d5` — near-black base + a magenta/violet aurora
signature. **Color is information**: the brand hue is violet chrome; data hues
(crew/RSVP/free) carry meaning and must not be repainted.

- `ink #0b0b11` (bg), `ink2 #060609` (recessed/blocked)
- **Brand/chrome = violet:** `aurora #c04bff`, `violet #8b5cff`, `iris #5b6bff`. Used for wordmark glow, hero, primary CTA (`Btn variant="aurora"`), nav-active, calendar today-marker/selection, links, focus.
- **Data hues (preserve — do NOT rebrand):** `mint #6EE7B7` (shared / "I'm in"), `#ff6b2b` orange (semantic **free/GO** state in Overlap only), the 10 crew colors via `getEventAccent`, RSVP amber/coral.
- `cyan #2FE6E6` / `ice #4cc9f0` are **legacy** — no longer chrome; `ice` survives only as a crew-color option. Don't reintroduce them as UI accents.
- **Backdrop:** aurora light-leak bloom, not a Tron grid. `GridBg` still renders it via the reused `.grid-glow`/`.grid-floor`/`.grid-horizon` classes (repainted).
- **Surfaces:** `HudBox` is a soft rounded panel by default (pass `brackets` for the legacy HUD corner marks). Event cards (`EventCard`, WeekView chips) = dark cards with a colored left **spine** carrying the event's hue.
- Fonts: Barlow 800 italic (logo), Syne (headings), Schibsted Grotesk (body), IBM Plex Mono (labels/data)

See `docs/tikcal-overlap-design.md` for the Overlap feature's cell-state → render contract.

## Database

Linked project: `pirlflebmiylgusmqhhk` (TikCal). Apply migrations with `supabase db push`.

- **Never run `supabase db reset`.** It drops and recreates the database. The remote holds tables built through the dashboard that no local migration reproduces, so a reset destroys unrecoverable data.
- `supabase/migrations/2026061*_dashboard_baseline.sql` and `20260616*` are intentionally **empty**. They stand in for schema changes made through the dashboard before this repo tracked migrations. The CLI refuses to push when remote history contains versions with no local file; these files satisfy that check. They are already recorded as applied and never re-run. Don't delete them, don't put SQL in them.
- Postgres grants `EXECUTE` on new functions to `PUBLIC`. Revoking from `anon`/`authenticated` alone does nothing — they inherit through `PUBLIC`. Always `revoke execute ... from public` first, then grant back explicitly.
- Supabase default privileges may grant DML to `anon` on new public tables. Withholding a `GRANT` is not a control. RLS is: a table with no INSERT/UPDATE/DELETE policy rejects direct writes.
- Verify security changes against the live DB with the anon key (`curl $VITE_SUPABASE_URL/rest/v1/rpc/<fn>`), not by reading the SQL. That's how the `cleanup_expired_overlaps` hole was caught.

## Database Migrations

- Apply migrations with `supabase db push`, but always run `supabase db push --dry-run` first and show me the pending SQL.
- Only push after I say "go" for that specific migration. Never push destructive SQL (drop table, drop column, delete, truncate) without a separate explicit confirmation.
- After a push, verify the effect with a read-only query: check the actual tables, columns, policies, or functions. Do not just check the migrations table, which can show 'applied' when the change didn't take.

## Conventions

- Icons via `@iconify/react`, Phosphor set (`ph:`), through `src/components/icons.jsx`.
- Pure logic goes in `src/lib/**` and gets a colocated `*.test.js` — no I/O in testable functions.
- Supabase writes that need validation go through `SECURITY DEFINER` RPCs, not direct table access. RLS is on for every public table.
- Never put the `service_role` key in client code — only the publishable/anon key.

## Agent skills

### Issue tracker

GitHub Issues in `shaughnn-code/TikCal`, via `gh` CLI. See `docs/agents/issue-tracker.md`.

### Domain docs

Single-context: `CONTEXT.md` + `docs/adr/` at repo root (not yet created). See `docs/agents/domain.md`.
