---
status: SPEC_READY
kind: implementation
open_questions: none
spec_version: 1
spec_id: nearby-activity-widget
areas: [lib, assets, priv]
base_branch: nearby-activity
base_commit: 583f90b3bfbbe07108dc0833d46f50fc0383e9b8
prepared_at: 2026-11-29T06:25:00Z
---

# Objective

Deliver Phase 2 of the Nearby Activity feature (`docs/nearby-activity/SPEC.md`, section 11 "Phase 2: widget"):
a "Nearby activity" map widget that lists every k-space system within N stargate jumps of one system (the
pocket), with sovereignty, NPC kills (last hour, trend, 24 h sparkline), PvP kills and raidable skyhooks per
row, plus the server data it needs: the bundled skyhook planet file, `WandererApp.NearbyActivity.Planets`,
`WandererApp.NearbyActivity.pocket/2` and the `get_nearby_activity_pocket` LiveView event.

# Current behavior

Phase 1 is committed on `nearby-activity` (e5861556, 583f90b3):

- `WandererApp.NearbyActivity` has `enabled?/0`, `children/0`, `summary/3`, `k_space?/1`; fetchers
  `KillsFetcher` (`hours/0`, `npc/2` with `history`/`hours`, `pvp/2`), `SkyhooksFetcher` (`by_system/0`,
  `for_system/3`, `meta/0`), `SovereigntyFetcher` (`holders/0`), `Graph.within/2` (BFS, radius clamped
  to 0..10, unknown id → `[{id, 0}]`).
- `WandererAppWeb.MapNearbyActivityEventHandler` answers only `get_nearby_activity_summary`; every other
  event falls to `{:noreply, socket}`. `map_event_handler.ex` routes only that one name to it.
- Frontend: `nearbyActivity/store.ts` (module store, settings in `localStorage` key
  `nearby-activity:settings`, normalized by `helpers.normalizeSettings`), driver polling the summary, node
  badge. `types/nearbyActivity.ts` already declares `NearbyActivityPocketRequest/Reply/Row/Skyhook`, and
  `OutCommand.getNearbyActivityPocket` already exists.
- No widget, no planet data: skyhooks carry only `planet_id`.

# Required behavior

Static file and generator (SPEC section 7):

- `priv/repo/data/skyhook_planets.json`: one entry per SDE planet with a `reagent` row, keyed by planet id
  (string), value `[solar_system_id, celestial_index, reagent_type_id, amount_per_cycle, unsecured_capacity]`,
  keys sorted numerically, generated from the latest official SDE JSONL export.
- `scripts/generate_skyhook_planets.py` (Python standard library only): input is the extracted SDE directory
  or the zip; reads `planetResources.jsonl` and `mapPlanets.jsonl`; prints the SDE build number from
  `_sde.jsonl` and the row count; exits non-zero naming the planet when a reagent planet is missing from
  `mapPlanets.jsonl`; output is byte-identical on a rerun with the same input.
- `docs/nearby-activity/README.md` documents the regenerate command and the SDE build the committed file
  came from.

Backend:

- `WandererApp.NearbyActivity.Planets` loads the file once into `:persistent_term` (lazily, on first use)
  and exposes `get(planet_id) :: %{solar_system_id, celestial_index, reagent_type_id, amount_per_cycle,
  unsecured_capacity} | nil` and `name(planet_id, system_name) :: String.t() | nil`
  (`"<system_name> <Roman celestial_index>"`, nil for an unknown planet). A missing or unreadable file logs
  one error and an empty table is stored in `:persistent_term` until restart (the file ships with the release,
  so a retry would only repeat the log); it never raises into a caller.
- `WandererApp.NearbyActivity.pocket(solar_system_id, radius)` returns SPEC 6.2's shape:
  `%{enabled: true, meta: <same as summary>, origin: solar_system_id, rows: [...]}`. Rows are the k-space
  systems of `Graph.within(origin, clamp(radius, 0..10))`, origin included at `jumps: 0`, sorted by
  `jumps` then `solar_system_name`. Each row: `solar_system_id`, `solar_system_name`, `region_name`,
  `security` (from `CachedInfo.get_system_static_info/1`), `jumps`, `sovereignty` (holder or nil),
  `npc_kills` (`KillsFetcher.npc/2` result: `last_hour`, `prev_hour`, `history`, `hours`; nil before the
  first fetch), `ship_kills` and `pod_kills` (latest hour, 0 when no hour is stored), `skyhooks` (windows
  with `end` in the future, each with `planet_id`, `planet_name`, `reagent_type_id`, `start`, `end`,
  `value_estimate: nil`).
- `get_nearby_activity_pocket` is routed from `map_event_handler.ex` (the same `@map_nearby_activity_ui_events`
  list) to `MapNearbyActivityEventHandler`, which parses `solar_system_id` and `radius` the same tolerant way
  as the summary (integer or numeric string; missing/invalid radius → 5) and replies
  `{:reply, NearbyActivity.pocket(id, radius), socket}`; `%{enabled: false}` when the feature is off.

Frontend (`components/mapInterface/widgets/WNearbyActivity/`, SPEC 8.4):

- Registered like `WSystemKills`: one export in `widgets/index.ts`; `WidgetsIds.nearbyActivity`, an entry in
  `DEFAULT_WIDGETS` and one in `WIDGETS_CHECKBOXES_PROPS` in `constants.tsx`; not in
  `STORED_VISIBLE_WIDGETS_DEFAULT`.
- Target system by the `target` setting, toggled in the widget header:
  `location` → `location.solar_system_id` of the entry of `characters` (map root state) whose `eve_id` is
  `followingCharacterEveId ?? mainCharacterEveId`; `selected` → `selectedSystems[0]`.
- Requests the pocket when the target system or radius changes and every 60 s while mounted; ignores a reply
  for a target/radius that is no longer current; stops polling after an `enabled: false` reply.
- Deciding "not k-space": the client's static info (`system.system_static_info ?? getSystemStaticInfo(id)`)
  covers only loaded systems, and the character's system may not be on the map. The widget treats a target as
  non-k-space without asking the server only when its class is known and is not 7/8/9. When the class is
  unknown it requests the pocket and treats a reply with empty `rows` as "not k-space" (the server decides,
  as the Phase 1 driver does).
- States: feature disabled; `location` mode with the character in w-space or without a known location
  ("Your character is not in k-space" plus a control that switches to `selected`); `selected` mode with
  nothing selected or a non-k-space system ("Select a k-space system"); loading before the first reply; an
  error message if the request fails; the table otherwise.
- Header: system name, radius, age of the NPC hour (`NPC hour ended HH:MM (N min ago)`, from
  `meta.kills_published_at`), a warning icon when `meta.skyhooks_stale`, the target toggle and a settings
  control.
- Columns: System, J, Owner (`[ticker]`), NPC 1h with trend arrow (same thresholds as the badge), 24h
  sparkline (inline SVG over `history`, no new dependency; tooltip `N of 24 hours` when `hours < 24`),
  Skyhook (planet name's numeral part and `open 47m` / `in 1h20m`, the shown window chosen as on the badge;
  countdowns from the shared store clock), PvP (`ship_kills + pod_kills`).
- Default sort: rows with a future skyhook window or `last_hour >= npcThreshold` first, then `last_hour`
  descending, then `jumps`, then name. Clicking a column header sorts by that column; clicking it again
  reverses.
- `onlyActive` hides rows with `last_hour` 0 (or null `npc_kills`) and no future skyhook window.
- Settings (radius, NPC threshold, node badge on/off, only active) are edited in a popover/dialog and go
  through `nearbyActivityStore.updateSettings`, so they persist in `localStorage` and the node badges' nearby
  counts follow (the driver already re-polls on radius/threshold change).
- Right-click on a row opens a context menu built by the existing `useWaypointMenu`; choosing an item sends
  `OutCommand.setAutopilotWaypoint` with that row's system as destination, exactly as
  `useContextMenuSystemInfoHandlers.onWaypointSet` does. Rows carry no class and are k-space by construction,
  so the widget passes a k-space class constant (`SOLAR_SYSTEM_CLASS_IDS.ns`) as `systemClass`.
- Pocket data lives in the widget (component state), not in the shared store's `systems`, so pocket polls do
  not re-render map nodes.
- The Phase 1 driver (mounted in `MapRootContent`) subscribes only to `radius` and `npcThreshold` (selector
  hooks), not to the whole settings object, so toggling widget-only settings (`target`, `onlyActive`) does not
  re-render `MapRootContent`. Changing `radius`/`npcThreshold` re-renders it once, which is accepted
  (user-initiated, and the driver must re-poll).

Reference layout (from `docs/nearby-activity/SPEC.md` 8.4, which is untracked and not in the run worktree):

```
Nearby activity · X-7OMU · 5 jumps            NPC hour ended 12:41 (36 min ago) ⚙
System    J  Owner    NPC 1h     24h        Skyhook       PvP
X-7OMU    0  [CONDI]   12  ↓    ▁▁▂▅▇▅▂▁    —             0
CU9-T0    2  [CONDI]  412  ↑    ▁▂▅▇▇▆▃▁    VI  open 47m  1
2R-CRW    3  [CONDI]  188       ▁▁▁▃▆▇▅▂    II  in 1h20m  0
```

Reference pocket reply (SPEC 6.2):

```json
{ "enabled": true, "meta": { "kills_published_at": "2026-11-28T12:41:25Z", "kills_hours": 7,
    "skyhooks_fetched_at": "2026-11-28T13:12:30Z", "skyhooks_stale": false },
  "origin": 30004746,
  "rows": [ { "solar_system_id": 30004746, "solar_system_name": "X-7OMU", "region_name": "Deklein",
      "security": "-0.4", "jumps": 0,
      "sovereignty": { "alliance_id": 1354830081, "ticker": "CONDI", "name": "..." },
      "npc_kills": { "last_hour": 12, "prev_hour": 40, "history": [0, 0, 31, 220, 412, 40, 12], "hours": 7 },
      "ship_kills": 0, "pod_kills": 0,
      "skyhooks": [ { "planet_id": 40300501, "planet_name": "X-7OMU VI", "reagent_type_id": 81143,
          "start": "...", "end": "...", "value_estimate": null } ] } ] }
```

# Acceptance criteria

AC1. The generator run on the official SDE JSONL export writes `priv/repo/data/skyhook_planets.json` with one entry per `planetResources.jsonl` row that has a `reagent` object (3,462 for build 3754864), keys numerically sorted, prints the build number and row count; a second run with the same input produces a byte-identical file.
AC2. Generator input where a reagent planet is missing from `mapPlanets.jsonl` — exits non-zero and names the planet id; no output file is written or the previous one is left unchanged.
AC3. `Planets.get/1` returns the five fields for a planet in the file and nil for an unknown id; `Planets.name/2` gives `"3-JCJT III"` for celestial index 3, correct numerals for indices 1–20 (e.g. 4 → IV, 9 → IX, 14 → XIV), and nil for an unknown planet.
AC4. Planet file missing or not valid JSON — `Planets.get/1` returns nil and `pocket/2` still answers (skyhook `planet_name` and `reagent_type_id` nil); an error is logged, nothing raises.
AC5. `pocket/2` for a nullsec origin with radius R returns exactly the systems `Graph.within(origin, R)` yields, origin first with `jumps: 0`, sorted by jumps then name, each row with the fields of SPEC 6.2.
AC6. `pocket/2` with radius above 10 or below 0 — behaves as 10 or 0; the event with a missing or non-numeric radius uses 5.
AC7. `pocket/2` for a w-space, unknown or non-integer origin — `%{enabled: true, meta: ..., origin: <id or nil>, rows: []}`, no crash.
AC8. A pocket row before the first kills fetch — `npc_kills` is nil, `ship_kills` and `pod_kills` are 0; after three stored consecutive hours — `npc_kills.history` has three values oldest first and `hours` is 3.
AC9. A system in the pocket absent from the latest kills hour — `last_hour` 0, `ship_kills`/`pod_kills` 0 (absent means zero).
AC10. A skyhook window whose `end` is in the past (stored copy up to 5 minutes old) — not present in the row; an open and an upcoming window are both present with `planet_name`, `reagent_type_id` and `value_estimate: nil`.
AC11. A skyhook whose planet is not in the static file — the window is still listed, with `planet_name` and `reagent_type_id` nil.
AC12. Feature flag off — `get_nearby_activity_pocket` replies `%{enabled: false}`, and the widget shows the disabled state and makes no further pocket requests.
AC13. Jump counts in a pocket match ESI `GET /route/{origin}/{destination}` (shortest, stargates only) for at least five systems at different distances.
AC14. Planet names produced for at least five entries currently in `/skyhooks/raidable` match the planet names ESI returns for those planet ids (`GET /universe/planets/{id}`, with a compatibility date at which the route still exists).
AC15. The widget appears in the widget checkbox list, is hidden on a fresh profile (not in the default visible set) and renders inside the standard `Widget` frame when enabled.
AC16. `selected` mode with a nullsec system selected — the table lists the pocket of that system at the configured radius; selecting another system shows the new pocket after one request, without waiting for the 60 s poll.
AC17. `location` mode with nothing selected — the table shows the pocket of the system of the followed character, or of the main character when none is followed; when that character's location changes to another k-space system, the widget shows the new system's pocket after one request (no later than the next 60 s poll).
AC18. `location` mode with the character in w-space or with no known location — the empty state "Your character is not in k-space" with a control that switches `target` to `selected`.
AC19. `selected` mode with nothing selected or a w-space system selected — the empty state "Select a k-space system".
AC20. A pocket reply arriving after the target or radius changed (older request) — ignored; the table keeps showing the current target.
AC21. Default sort: rows with a future skyhook window or `last_hour >= npcThreshold` first, then `last_hour` descending, then jumps, then name; a header click sorts by that column and a second click reverses it.
AC22. `onlyActive` on — rows with zero (or null) NPC kills and no future skyhook window are hidden; off — all rows are shown.
AC23. Sparkline with 0, 1 and 24 history values renders without NaN/invalid SVG; with `hours < 24` its tooltip says `<hours> of 24 hours` (3 hours → `3 of 24 hours`).
AC24. Header shows the system name, radius and `NPC hour ended HH:MM (N min ago)` from `meta.kills_published_at`, and a warning icon only when `meta.skyhooks_stale` is true; null `kills_published_at` shows no age instead of an invalid date.
AC25. Changing radius or NPC threshold in the widget settings updates the widget (new request with the new radius) and the node badges' nearby counts, and both values are the same after a page reload.
AC26. Right-click on a row with an online own character — the waypoint menu opens; choosing "Set Destination" sends `set_autopilot_waypoint` with `destination_id` equal to that row's system id and the chosen characters; with no online own character no menu opens and nothing is sent.
AC27. A pocket poll whose data did not change re-renders no map node (`SolarSystemNodeDefault`/`SolarSystemNodeTheme`) and no node badge.
AC28. The widget unmounted (closed) — its polling stops; no pocket requests afterwards.
AC29. `location` mode, the character in a k-space system whose static info is not loaded on the client (the system is not on the map) — the widget requests the pocket and shows the table, not the "not in k-space" state; for an unknown-class target in w-space the server's empty `rows` leads to the "not in k-space" state (or "Select a k-space system" in `selected` mode).
AC30. Toggling `target` or `onlyActive` in the widget — `MapRootContent` and map nodes do not re-render (React commit recorder), and the driver does not re-poll the summary.
AC31. Planet file missing at boot — exactly one error log line across repeated pocket requests.

# Constraints

- Upstream files may change only as SPEC section 10 lists; Phase 2 needs only: `map_event_handler.ex` (add the
  event name to the existing list), `widgets/index.ts` (one export), `constants.tsx` (widget id and the two
  list entries). Everything else is new files or Phase 1 fork files.
- No migrations, `priv/resource_snapshots`, Ash resources, `mix.exs` dependency changes or new npm
  dependencies. No new ESI calls from the browser; no new static-data ESI routes on the server
  (`/universe/planets` is only used by hand for verification AC14, never by the app).
- The pocket reply is built from memory only (fetcher caches, static file, static info cache); no ESI call
  happens on a pocket request.
- Map nodes are memoized and `MapRootContent` re-renders the whole map: nothing in this change may subscribe
  `MapRootContent` or nodes to widget state.
- English UI text; no comments that retell the code (`no-comment-by-default`).

# Non-goals

- Phase 3: `PricesFetcher`, `value_estimate` values, the Value column, `showValue` UI (stays `null`/off).
- Removing the widget from the widget list when the feature is disabled (see Assumptions).
- Creating the GitHub fork, adding `origin`, pushing, `sync-upstream.yml` / `publish-image.yml`.
- Jump bridges, wormhole routing, standings colours, notifications.
- Changes to Phase 1 behavior other than what the widget needs (e.g. `planet_name` becoming nullable in
  the shared TS type).

# Decisions

- The user accepted "Phase 2: the widget" as the next step and asked to keep working without them
  ("я потом все проверю"); the user creates the fork later from the command the agent gives.
- Earlier user decisions still in force: local-only harness install; Docker toolchain; commits stay local,
  nothing is pushed.

# Assumptions

- Base branch is `nearby-activity`, not `main`: Phase 2 builds on Phase 1, which exists only there, and the
  repository has no `origin` remote, so the run cannot follow `origin/main`. The run branch
  `agent/nearby-activity-widget` is created from `nearby-activity` 583f90b3; no PR is delivered (no origin).
- SPEC 8.1 says to leave the widget out of the widget list when the feature is disabled. The client learns
  the flag only from an event reply (`to_client_env/0` does not reach React; Phase 1 finding), and the widget
  lists in `constants.tsx` are static. Hiding it would need edits to upstream list-rendering files outside
  section 10, so the widget stays listed and shows a "Nearby activity is disabled on this server" state.
- SPEC 8.4 says to take the location from `userCharacters`; in this code `userCharacters` is a list of eve ids
  and locations live on `characters` (`CharacterTypeRaw.location`), so the location is read from `characters`.
- A pocket for a non-k-space origin has empty `rows` (consistent with `summary/3` skipping non-k-space ids);
  non-k-space systems inside the BFS result (none exist through stargates in practice) are skipped too.
- `planet_name` (and `reagent_type_id`) is `null` for a planet missing from the file; the TS type
  `NearbyActivityPocketSkyhook.planet_name` becomes `string | null`.
- The settings UI includes `target`, `radius`, `npcThreshold`, `showNodeBadge`, `onlyActive`; `showValue` is
  not exposed (Phase 3).
- `scripts/generate_skyhook_planets.py` is a product data script, not harness: the `harness` area is not
  affected (the local-only `scripts/verify` is untouched).
- SPEC Phase 2 AC1/AC2 ask for in-game route and planet-name checks; the user is away, so AC13/AC14 verify
  against ESI instead (`/route` and `/universe/planets`), which return the same in-game data. AC4 of SPEC
  Phase 2 (destination set in game) is verified up to the `set_autopilot_waypoint` event being sent (AC26);
  the in-game effect needs a tracked character with a live ESI token and is left for the user.
- SPEC Phase 2 AC5 (three points after 3 hours of uptime) is verified by seeding three consecutive hours
  into the kills state (unit test and a runtime seed on the dev node) instead of waiting 3 hours.

# Affected components

lib:
- `lib/wanderer_app/nearby_activity/planets.ex` (new)
- `lib/wanderer_app/nearby_activity.ex` (fork file: `pocket/2`)
- `lib/wanderer_app_web/live/map/event_handlers/map_nearby_activity_event_handler.ex` (fork file: pocket clause)
- `lib/wanderer_app_web/live/map/map_event_handler.ex` (upstream, section 10: add `"get_nearby_activity_pocket"` to the list)
- tests: `test/unit/nearby_activity/planets_test.exs` (new), `nearby_activity_test.exs`,
  `map_nearby_activity_event_handler_test.exs`, a small planet fixture

priv:
- `priv/repo/data/skyhook_planets.json` (new, generated)

assets:
- `assets/js/hooks/Mapper/components/mapInterface/widgets/WNearbyActivity/` (new: widget, table, sparkline,
  settings, helpers + Jest tests)
- `assets/js/hooks/Mapper/components/mapInterface/widgets/index.ts` (upstream, one export)
- `assets/js/hooks/Mapper/components/mapInterface/constants.tsx` (upstream, id + two entries)
- `assets/js/hooks/Mapper/types/nearbyActivity.ts`, `assets/js/hooks/Mapper/nearbyActivity/helpers.ts`,
  `nearbyActivity/store.ts` (selector hooks for single settings), `nearbyActivity/useNearbyActivityDriver.ts`
  (subscribe to `radius`/`npcThreshold` only) — fork files

other:
- `scripts/generate_skyhook_planets.py` (new), `docs/nearby-activity/README.md` (new)

# Contracts

`lib` ↔ `assets`, LiveView UI event `get_nearby_activity_pocket` (AGENTS.md "Map LiveView events"):

- Client sends `outCommand({type: OutCommand.getNearbyActivityPocket, data: {solar_system_id: number,
  radius: number}})`.
- Server guarantees a reply map, JSON-encoded as is (atom keys, `DateTime` as ISO 8601):
  `{enabled: false}` when the feature is off; otherwise `{enabled: true, meta: {kills_published_at,
  kills_hours, skyhooks_fetched_at, skyhooks_stale}, origin, rows: [...]}` with rows as in Required
  behavior and the TS type `NearbyActivityPocketRow` (with `planet_name: string | null`).
- Invalid input never crashes the LiveView: bad id → empty rows, bad radius → 5.
- Errors reach the user as the widget's error state (rejected `outCommand` promise) or disabled state.
- Out of scope: server push; per-map settings; `value_estimate` (always `null`).

Feature flag (`config` → `lib` → `assets`): unchanged; the widget learns it from the pocket reply.

# Verification requirements

- `scripts/verify` (full run) green; full `MIX_ENV=test mix test` green; Jest green (`npx jest` in
  `assets/`); no new tsc errors and no ESLint errors on added lines in touched files.
- ExUnit: `Planets` (AC3, AC4), `pocket/2` against seeded caches and a hand-built adjacency (AC5–AC11),
  event handler disabled/enabled and input parsing (AC6, AC7, AC12). Phase 1 tests stay green.
- Generator: run on the real SDE export (AC1) and on a trimmed fixture with a missing planet (AC2); rerun and
  `cmp` for byte identity.
- Jest: sort order and header re-sort (AC21), `onlyActive` filter (AC22), sparkline geometry for 0/1/24 points
  and the hours tooltip text (AC23), hour-age formatting incl. null (AC24), target resolution
  following/main/w-space/unknown class (AC17–AC19, AC29), skyhook window label reuse. ExUnit for the single
  error log with a missing planet file (AC31).
- Runtime: in `location` mode put the character in a nullsec system that is not on the map (AC29); toggle
  `target`/`onlyActive` under the React commit recorder (AC30).
- runtime check via `playwright-cli` against the dev server (flag on, seeded user/map, signed session):
  - open the widget from the widget list (AC15); `selected` mode: select a nullsec system, check rows and
    switch selection (AC16, AC19); `location` mode: seed the main character's location to a nullsec system
    in the DB/cache, then change it and observe the switch (AC17, AC18);
  - change radius/threshold, reload, confirm persistence and that node badges' nearby counts changed (AC25);
  - right-click a row, choose Set Destination, capture the outgoing `set_autopilot_waypoint` frame (AC26;
    needs an online own character, seeded);
  - React commit recorder: a pocket poll with unchanged data re-renders 0 nodes and 0 badges (AC27); close
    the widget and confirm no further pocket frames (AC28);
  - flag off: disabled state and no repeated requests (AC12);
  - seed three consecutive kills hours on the node and check the sparkline has three points and the tooltip
    `3 of 24 hours` (AC8/AC23).
- Data checks against live ESI: five jump counts vs `/route` (AC13), five planet names vs `/universe/planets`
  (AC14).

# Definition of done

- `scripts/verify` green (linters on touched files and tests of the affected areas), full `mix test` green,
  Jest green.
- reviewer verdict PASS on the final commit.
- Every AC above covered by a test or by the recorded runtime/data check; those that need the user in game
  are listed as left for the user.
- lib: only own files formatted, compiles with `--warnings-as-errors`; no migrations, snapshots or Ash
  resources.
- assets: no new tsc or ESLint errors in touched files, no new npm dependencies, re-render check done (AC27).
- Only the section 10 upstream edits listed in Constraints; no unrelated changes.
- `docs/nearby-activity/README.md` documents the generator; known limitations recorded in the final report.

# Sources

- Base: local branch `nearby-activity` at 583f90b3bfbbe07108dc0833d46f50fc0383e9b8, snapshot
  `.agents/state/base/583f90b3bfbb/` (the untracked `docs/nearby-activity/SPEC.md`, `AGENTS.md` and
  `.agents/project/` were copied in, since they are not in git).
- `docs/nearby-activity/SPEC.md` sections 3, 5.5–5.7, 6, 7, 8, 10, 11, 12.
- Code read: `lib/wanderer_app/nearby_activity.ex`, `nearby_activity/kills_fetcher.ex`,
  `skyhooks_fetcher.ex`, `map_nearby_activity_event_handler.ex`, `cached_info.ex`,
  `api/map_solar_system.ex` (`security` is a string), `nearbyActivity/store.ts`, `types/nearbyActivity.ts`,
  `widgets/WSystemKills/WSystemKills.tsx`, `mapInterface/constants.tsx`, `widgets/index.ts`,
  `contexts/hooks/useWaypointMenu/useWaypointMenu.ts`,
  `contexts/ContextMenuSystemInfo/useContextMenuSystemInfoHandlers.ts`, `types/mapUnionTypes.ts`,
  `types/character.ts`.
- Deduplication: no `docs/specs/` in the base; no `agent/*` branches; no run directories; no `origin`, so no
  open PRs or tracker issues can be listed.
- Vector: none
- Spec review: PASS, rounds: 2, fixed: F1, F2, F3, F4, F5, rejected: none, open: none
