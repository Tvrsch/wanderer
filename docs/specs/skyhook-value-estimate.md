---
status: SPEC_READY
kind: implementation
open_questions: none
spec_version: 1
spec_id: skyhook-value-estimate
areas: [lib, assets, config]
base_branch: main
base_commit: 7c826babdd6de583ca1adc445a83743e715bf5ab
prepared_at: 2026-12-01T14:26:00Z
---

# Objective

The Nearby Activity widget shows an ISK estimate of what can be stolen from each listed skyhook, the way
third-party raid tools do: `467M` when the server has seen the skyhook raided and knows how long its bay has
been refilling, `≥432M` when it has not and only a minimum is known.

ESI gives the stock of a skyhook only to its owner corporation, so the server infers it: it records raids from
consecutive readings of the public raidable list, and multiplies the planet's known output since the last
raid by the reagent price.

# Current behavior

- `WandererApp.NearbyActivity.SkyhooksFetcher` reads `GET /skyhooks/raidable` every 5 minutes and keeps only
  the latest list in `WandererApp.Cache`; each success replaces the whole set, a failure keeps the old one.
  Nothing about past windows is kept, in memory or on disk.
- `WandererApp.NearbyActivity.pocket/2` returns for every skyhook window `planet_id`, `planet_name`,
  `reagent_type_id`, `start`, `end` and `value_estimate: nil` (`lib/wanderer_app/nearby_activity.ex`,
  `pocket_skyhook/2`).
- `EsiClient.market_prices/0` exists and nobody calls it. `Planets.get/1` returns `amount_per_cycle` and
  `unsecured_capacity` for every reagent planet and nobody reads them.
- `config/runtime.exs` reads `WANDERER_NEARBY_ACTIVITY_SURPLUS_HOURS` (default 72) and
  `WandererApp.Env.nearby_activity_surplus_hours/0` exposes it; nothing uses it. It was reserved for an earlier
  formula (one 72-hour period) that ignores rollover.
- The widget table has the columns System, J, Owner, NPC 1h, 24h, Skyhook, PvP. The client type
  `NearbyActivityPocketSkyhook` carries `value_estimate`, and the settings object has `showValue` (default
  `false`), which no UI edits and no code reads.
- `WANDERER_NEARBY_ACTIVITY_DATA_DIR` holds only the NPC kills snapshot (`nearby_activity_kills.bin`).

# Required behavior

## 1. Raid ledger

The server keeps a ledger next to the raidable list. It holds:

- `tracking_since`: the time of the first poll that counted (see below);
- for a planet, the time its surplus bay was last seen emptied (`emptied_at`), if a raid was seen;
- the windows it has seen and not yet closed, each with the planet, `start`, `end` and the time it was first
  found missing, if it was.

Poll time `T` is the `Last-Modified` of the response when the response has one, otherwise
the server clock at the time of the reading.

A poll counts for the ledger only when the response is a success, its `skyhooks` list is not empty and every
entry of the list could be parsed. Any other outcome (transport error, non-200 status, unexpected body, an
exception in the fetch, an empty list, a list with an entry that cannot be parsed) leaves the ledger exactly
as it was, whatever it does to the published list. The ledger is kept across any gap between polls, however
long.

On every poll that counts, at time `T`:

1. The very first one sets `tracking_since` to `T`. Later ones never change it.
2. A tracked window is identified by planet and `start`; it is "listed" when the list has an entry with that
   planet and that `start`. For each tracked window, in this order:
   - listed: any recorded miss is forgotten;
   - not listed, `T` is before the window's `end` and no miss is recorded yet: the miss is recorded with
     time `T`;
   - not listed, and `T` is at or after the window's `end` or the list has the planet with another `start`:
     the window is closed and no longer tracked. If it has a recorded miss, the planet's `emptied_at`
     becomes the miss time, replacing an older one. If it has none, `emptied_at` is left as it was.
3. Every listed window that is not tracked yet becomes tracked.

The existing readers of the fetcher (`for_system`, `by_system`, `meta`, `stale?`) behave as before.

## 2. Ledger persistence

- With `WANDERER_NEARBY_ACTIVITY_DATA_DIR` set, the ledger is written to a file in that directory after every
  poll that counts, atomically (temporary file, then rename), the way `KillsFetcher` writes its snapshot. On
  start the fetcher loads it before the first poll, so the rules apply across a restart as if the polls
  were consecutive.
- A missing file means a new ledger. A file that cannot be read or does not have the expected shape is
  ignored with one warning in the log, and a new ledger starts. A failed write is logged as a warning and the
  fetcher keeps running.
- With the variable unset there is no file access; the ledger lives in memory and starts over with the
  process.

## 3. Reagent prices

- A new supervised fetcher reads `GET /markets/prices` through `EsiClient.market_prices/0` on start and then
  every hour, and keeps `average_price` for the reagent types 81143 (Magmatic Gas) and 81144 (Superionic Ice)
  in `WandererApp.Cache`. Rows of other types are ignored. A reagent row without a numeric `average_price`
  leaves that type without a price.
- On a failure or an unexpected body it keeps the prices it has, logs a warning and retries in 5 minutes.
  Before the first success there are no prices.
- It is started with the other fetchers by `WandererApp.NearbyActivity.children/0`, only while the feature is
  enabled.

## 4. Value in the pocket reply

For each skyhook window in a pocket row, at request time `now`:

```
reference   = emptied_at of the planet, or tracking_since when the planet has none
hours       = max(now - reference, 0), in hours, fractional
units       = min(0.5 * amount_per_cycle * hours, unsecured_capacity)
value_estimate    = round(units * average_price(reagent_type_id))     integer ISK
value_lower_bound = the planet has no emptied_at and units is below unsecured_capacity
```

`value_estimate` is `nil` and `value_lower_bound` is `false` when the planet is not in the bundled planet
table, when there is no price for its reagent, or when there is no ledger yet. The rest of the row is
unaffected. Building the reply reads memory only; no ESI call happens on a pocket request.

The summary reply (`get_nearby_activity_summary`, used by node badges) does not change.

## 5. Widget

- While the `showValue` setting is on, the table has a `Value` column right after `Skyhook`; while it is off,
  the table is as it is today. The cell belongs to the window the `Skyhook` cell
  shows (the open one, otherwise the earliest upcoming one):
  - `value_estimate` is a number and `value_lower_bound` is false: the formatted value, e.g. `467M`;
  - `value_lower_bound` is true: `≥` and the formatted value, e.g. `≥432M`;
  - no shown window, or `value_estimate` is `null`: `—`.
- Format of a value `v` in ISK: below 1,000 → `0`; below 999,500 → thousands rounded to an integer with `K`
  (`51K`); below 999,500,000 → millions rounded to an integer with `M` (`467M`); otherwise billions with one
  decimal and `B` (`1.2B`).
- The cell has a tooltip. Lower bound: `At least this much: no raid on this skyhook has been seen since
  tracking began`. Otherwise: `Estimated from the last raid seen on this skyhook`. No tooltip on `—`.
- Clicking the `Value` header sorts like the other headers (first click ascending, second descending) by the
  value of the shown window; a row without a value sorts as the lowest. The default order does not change.
  When the column is hidden while the table is sorted by it, the table returns to the default order.
- `showValue` stays a per-browser setting. Its default becomes `true`. The settings dialog gets a checkbox
  `Show the skyhook value estimate`, applied and stored with the other settings by `Apply`. A browser that
  stored `showValue: false` before this change keeps it off until the checkbox is ticked.

## 6. Configuration and documents

- `WANDERER_NEARBY_ACTIVITY_SURPLUS_HOURS` is no longer read: its lines leave `config/runtime.exs` and
  `WandererApp.Env`.
- `docs/nearby-activity/README.md` describes: how the value is estimated (the formula, where each input comes
  from, what `≥` means, that a raid shows in the data as the entry leaving the list before its `end`), the
  `showValue` checkbox and that browsers with settings saved earlier have it off, that
  `WANDERER_NEARBY_ACTIVITY_DATA_DIR` now also keeps the raid ledger and that
  without it every restart starts the estimate over, the cold start, and the known limitations listed under
  Non-goals.

# Acceptance criteria

Ledger:

AC1. First poll that counts, at `T`, with no stored ledger — `tracking_since` is `T`; a listed planet has no
`emptied_at`.

AC2. A window listed in poll A, not listed in poll B with `T_B` before its `end`, and not listed again before
a poll at or after its `end` — the planet's `emptied_at` is `T_B`.

AC3. A window listed in poll A and not listed in poll B with `T_B` at or after its `end` — no `emptied_at` is
set or changed for the planet.

AC4. A window listed in A, not listed in B (`T_B` before `end`), listed again in C with the same `start` — no
`emptied_at` is set for the planet, also after the window has ended.

AC5. Poll A counts, poll B fails (each of: `{:error, _}`, an unexpected body, an exception raised by the
fetch), poll C counts with the window still listed — no `emptied_at`; the ledger after B equals the ledger
after A. With the window not listed in C and `T_C` before `end` — `emptied_at` is `T_C`.

AC6. A window listed in A, then a 200 response with an empty `skyhooks` list at `T_B` before its `end`, then
a poll at or after its `end` without it — no `emptied_at`; the ledger after B equals the ledger after A. The
same with a response at `T_B` that lists other windows and one entry that cannot be parsed (for example
without `theft_vulnerability`).

AC7. A response with `last_modified` one minute before a tracked window's `end`, read when the server clock
is already past that `end`, without the window — the miss is recorded at `last_modified` and the planet ends
with `emptied_at` equal to it. A response without `last_modified` — the server clock is the poll time.

AC8. A planet with `emptied_at` t1 whose next window is seen raided at t2 — `emptied_at` is t2.

AC9. A window with a recorded miss, then a poll before its `end` that lists the same planet with another
`start` — the old window is closed, `emptied_at` is the miss time, and the new window is tracked.

AC10. Two polls that count 30 hours apart — `tracking_since` and every `emptied_at` are the same after the
second; a window tracked before the gap whose `end` passed during it is closed without changing
`emptied_at`.

AC11. With a data directory: after a poll that counts the ledger file exists there; a fetcher started later
on the same directory keeps `tracking_since` and every `emptied_at`; a window listed before the restart and
not listed in the first poll after it, with that poll time before the window's `end`, ends with `emptied_at`
at that poll time.

AC12. A ledger file with arbitrary bytes, and one holding a valid Erlang term of another shape — ignored, one
warning logged, the fetcher starts a new ledger and keeps polling.

AC13. Data directory unset — no file is created or read; the fetcher works from memory. A directory that
cannot be written — a warning is logged, the list and the ledger keep updating.

AC14. A closed window is no longer tracked: after a window ends, the ledger holds no entry for it (the set of
tracked windows does not grow with time).

AC15. The existing `SkyhooksFetcher` tests (group by system, replace on success, keep on error, drop ended
windows on read, staleness) stay green unchanged in meaning.

Prices:

AC16. A `/markets/prices` body with rows for 81143, 81144 and other types — exactly the two reagent prices are
kept, as `average_price`.

AC17. Before the first successful fetch — no price for either type. A failed fetch or a body that is not a
list after a successful one — the earlier prices are still served.

AC18. A row for 81144 without `average_price` (or with a non-number) next to a valid 81143 row — 81143 has a
price, 81144 has none.

AC19. `NearbyActivity.children/0` contains the prices fetcher when the feature is enabled and is empty when it
is disabled.

Value:

AC20. Planet with `amount_per_cycle` 1059 and reagent 81143, price 1747.11, `emptied_at` exactly 506 hours
before `now` — `value_estimate` is 468097941 and `value_lower_bound` is false.

AC21. Planet with `amount_per_cycle` 804 and reagent 81143, price 1747.11, no `emptied_at`, `tracking_since`
exactly 616 hours before `now` — `value_estimate` is 432640344 and `value_lower_bound` is true.

AC22. Planet with `amount_per_cycle` 41, `unsecured_capacity` 59860, reagent 81144, price 3453.78: with the
reference 3000 hours before `now` — `value_estimate` is 206743271 (59860 units) and `value_lower_bound` is
false whether or not the planet has `emptied_at`; with the reference 2000 hours before `now` and an
`emptied_at` — 141604980.

AC23. A window on a planet missing from the planet table; a planet whose reagent has no price; a request
before the first skyhook poll that counts — `value_estimate` is `nil`, `value_lower_bound` is false, the other
fields of the skyhook and of the row are as before.

AC24. A reference later than `now` (clock difference) — `value_estimate` is 0, not negative.

AC25. `summary/3` replies carry no value fields; the existing summary tests stay green.

Widget:

AC26. With `showValue` on, a row whose shown window has `value_estimate` 467400000 and `value_lower_bound`
false shows `467M` in the `Value` column; with 432640344 and true it shows `≥432M`.

AC27. A row without a shown window, and a row whose shown window has `value_estimate` `null` — `—`, no
tooltip.

AC28. A row with an ended window carrying a value and an upcoming window carrying another — the cell shows
the upcoming window's value. With an open and an upcoming window — the open window's value.

AC29. Format boundaries: 0 → `0`; 999 → `0`; 1000 → `1K`; 51400 → `51K`; 999499 → `999K`; 999500 → `1M`;
467400000 → `467M`; 999499999 → `999M`; 999500000 → `1.0B`; 1234000000 → `1.2B`.

AC30. Clicking `Value` once orders rows by ascending value with value-less rows first, twice by descending
value with value-less rows last; equal values keep the existing tie-break by system name.

AC31. The lower-bound cell and the exact cell carry their tooltip texts from Required behavior 5.

AC32. With `showValue` off — the table has no `Value` header and no value cells, and its other columns are
unchanged. Turning it off while the table is sorted by `Value` — the rows are in the default order.

AC33. No stored settings — `showValue` is `true`. Stored settings `{"radius":7,"showValue":false}` — radius 7
and `showValue` false. The dialog's `Show the skyhook value estimate` checkbox shows the current value; after
unticking it and `Apply` the column is gone and the stored settings hold `showValue: false`; `Cancel` changes
nothing.

Configuration:

AC34. `WANDERER_NEARBY_ACTIVITY_SURPLUS_HOURS` and `nearby_activity_surplus_hours` appear nowhere in
`config/`, `lib/` or `docs/nearby-activity/README.md`; the application compiles and boots with the variable
set in the environment.

# Constraints

- Fork rules: new behavior lives in fork files (`lib/wanderer_app/nearby_activity*`, the widget and
  `nearbyActivity` client files). The only upstream files touched are `config/runtime.exs` and
  `lib/wanderer_app/env.ex`, and only to delete the surplus-hours lines. `lib/wanderer_app/application.ex` is
  not touched: the new fetcher is added through `NearbyActivity.children/0`.
- No migrations, `priv/resource_snapshots`, new Ash resources, `mix.exs` dependency changes or new npm
  dependencies. Nothing is stored in the database.
- No new ESI route and no change to the compatibility date; no ESI call from the browser; no extra calls to
  `/skyhooks/raidable` beyond the existing 5-minute poll (the route allows 30 requests per 15 minutes).
- The summary reply and the nearby-activity store are not changed, so map nodes and badges get no new
  re-renders; nothing subscribes `MapRootContent` or nodes to widget state.
- English UI text; no comments that retell the code (`no-comment-by-default`).

# Non-goals

- Reading exact stock through `GET /corporations/{corporation_id}/structures/skyhooks/{skyhook_id}` (owner
  corporation only, needs a token with `esi-structures.read_corporation.v1` and the Station Manager role).
- A value on the node badge or in the summary reply; predicting future windows; routing; a min/max pair for
  uncertain values; showing since when a value counts.
- Known limitations, to be documented and not solved:
  - cold start: every value is a lower bound counted from `tracking_since` until a raid on that planet is
    seen;
  - a raid in a window that ends between two polls that count (the last minutes of a window, or any window
    that passes while the server is down or ESI fails) is not seen, and the value then overestimates until
    the next raid seen on that planet; records are kept across such a gap;
  - a skyhook that is destroyed, unanchored or switched off during its window leaves the list like a raided
    one;
  - whether an owner can empty the surplus bay is unknown; such a withdrawal would be invisible;
  - the 0.5 factor and the meaning of `unsecured_capacity` rest on CCP's descriptions and on a match with a
    reference tool, not on an in-game measurement.
- Editing `docs/nearby-activity/SPEC.md` in the PR: the file is untracked in the user's checkout and absent
  from `main`. Its outdated statements are handed to the user instead (see Definition of done).

# Decisions

- The user approved the plan "recorder of raids, hourly reagent prices, Value column, as one feature ending in
  a PR" with "go" (see `task_text.md`).
- Price source: ESI `/markets/prices` `average_price` (from the task text).

# Assumptions

- `showValue` defaults to `true` from now on. It was `false` while the formula was unconfirmed; the formula is
  now supported by CCP's description and by the match with the reference tool. A stored `false` cannot be told
  from a user's choice, so browsers that saved settings earlier keep the column off until the checkbox is
  ticked; the README and the final report say so, and the PR's Risks name the new default (spec review
  R2-F1).
- The ledger is never reset by a gap. The task lists the downtime gap as a limitation to record; a reset would
  throw away weeks of records to avoid an error on the few planets whose window passed unseen.
- An empty list and a list with an unparsable entry do not count as polls for the ledger: about 180 entries
  are listed at any time, so an empty list means a faulty reply, and one faulty reply would otherwise mark
  every tracked window as missed.
- A raid is taken to show as the entry leaving the list (observed three times in the live check); a listed
  `end` that changes is not given a special rule.
- `emptied_at` is the time of the first poll that missed the window, not an estimate of the raid moment; the
  difference is at most one poll interval.
- `unsecured_capacity` is taken as reagent units and applied as a cap: ESI describes `unsecured_stock` as a
  unit count to be rolled forward "using the SDE", and the SDE gives `amount_per_cycle`, `cycle_period` and the
  two capacities for that. At half rate the cap is reached after 2,920 hours without a raid.
- `WANDERER_NEARBY_ACTIVITY_SURPLUS_HOURS` is deleted in this change (area `config`): the formula it
  parameterized is replaced, and deleting it shrinks the fork's edits to upstream files.
- The ledger file is a second file in the data directory, in the same Erlang term format as the kills
  snapshot; its name and internal shape are the implementer's choice.
- The value is rounded to integer ISK on the server; the client only formats.
- The values in a pocket reply change with every request (they grow with time), so the widget table
  re-renders on each 60-second poll; that is the widget alone and is accepted.

# Affected components

lib:
- `lib/wanderer_app/nearby_activity/skyhooks_fetcher.ex` — keeps, updates, publishes, loads and saves the
  ledger; poll time from `last_modified`.
- A new module for the ledger rules (pure functions), e.g. `lib/wanderer_app/nearby_activity/skyhook_ledger.ex`.
- A new prices fetcher, e.g. `lib/wanderer_app/nearby_activity/prices_fetcher.ex`.
- `lib/wanderer_app/nearby_activity.ex` — `children/0`, `snapshot/0`, `pocket_skyhook/2` (value and flag).
- `lib/wanderer_app/env.ex` — delete `nearby_activity_surplus_hours/0`.
- Tests under `test/unit/nearby_activity/`: new ledger and prices tests, additions to
  `skyhooks_fetcher_test.exs` and `nearby_activity_test.exs`. The existing pocket test in
  `nearby_activity_test.exs` ("lists only future skyhook windows, with planet names") changes: it compares the
  whole skyhook map, so its expectation gains `value_lower_bound: false`, and its planet table has only
  `celestial_index` and `reagent_type_id`, so the no-value path must not read the missing keys (or the fixture
  gains them).

assets:
- `assets/js/hooks/Mapper/types/nearbyActivity.ts` — `value_lower_bound`.
- `assets/js/hooks/Mapper/nearbyActivity/helpers.ts` (+ test) — `showValue` default `true`.
- `assets/js/hooks/Mapper/components/mapInterface/widgets/WNearbyActivity/WNearbyActivity.tsx`,
  `helpers.ts`, `helpers.test.ts` — column behind `showValue`, formatter, sort column, tooltip.
- `.../WNearbyActivity/NearbyActivitySettingsDialog.tsx` — the `showValue` checkbox.

config:
- `config/runtime.exs` — delete the `nearby_activity_surplus_hours` lines.

docs:
- `docs/nearby-activity/README.md`.

# Contracts

Map LiveView event `get_nearby_activity_pocket` (`lib` → `assets`), reply for an enabled server:

```json
{ "enabled": true, "meta": { "...": "unchanged" }, "origin": 30003997,
  "rows": [ { "...": "unchanged",
    "skyhooks": [ { "planet_id": 40251263, "planet_name": "3-JCJT III", "reagent_type_id": 81143,
                    "start": "2026-12-01T14:00:00Z", "end": "2026-12-01T16:00:00Z",
                    "value_estimate": 468097941, "value_lower_bound": false } ] } ] }
```

- `lib` guarantees: `value_estimate` is a non-negative integer (ISK) or `null`; `value_lower_bound` is always a
  boolean and is `false` whenever `value_estimate` is `null`; every other field keeps its present meaning.
- `assets` expects exactly that and renders `—` for `null`. A client built before this change ignores the new
  field and keeps working.
- Errors: a server that cannot estimate (no price, unknown planet, no ledger) answers `null`; the widget shows
  `—` in that cell and no error state. The disabled reply `%{enabled: false}` is unchanged.
- Out of scope: the request shape, the summary event, server pushes, `to_client_env/0`.

Feature flag contract: unchanged (`WANDERER_NEARBY_ACTIVITY_ENABLED` still gates all fetchers, including the
new one).

# Verification requirements

- `scripts/verify` green; full `MIX_ENV=test mix test` green; Jest green (`npx jest` in `assets/`); no new tsc
  errors and no ESLint errors on added lines in touched files; `mix format` only on files written here;
  `MIX_ENV=test mix compile --warnings-as-errors`.
- ExUnit: ledger rules as pure-function tests with explicit poll times (AC1–AC4, AC8–AC10, AC14); the fetcher
  with an injected `fetch` and a temporary data directory (AC5–AC7, AC11–AC13, AC15); the prices fetcher with
  an injected `fetch` (AC16–AC18); `children/0` (AC19); `pocket/2` against seeded caches (AC20–AC25).
- Jest: the formatter (AC29), the value cell text and tooltip choice as a helper (AC26–AC28, AC31), sorting
  and the return to the default order (AC30, AC32), settings defaults and normalization (AC33).
- AC34: `grep` over `config/`, `lib/` and the README, and a dev-server start with the variable set.
- runtime check via `playwright-cli` against the dev server (`http://127.0.0.1:4444`, flag on,
  `WANDERER_NEARBY_ACTIVITY_DATA_DIR` set, seeded user and map, signed session):
  - scenario: after the first live skyhook poll take two systems that are in the live `/skyhooks/raidable`
    list and within the widget radius of one k-space system; through the dev node give the planet of the first
    one an `emptied_at` 500 hours ago and leave the second without one, with `tracking_since` 600 hours ago;
    open the Nearby Activity widget on the map page in `selected` mode with that system selected;
  - expected: the table has a `Value` column after `Skyhook`; the first row shows a value without `≥` equal to
    `0.5 * amount_per_cycle * 500 * live average_price` after formatting, the second shows `≥` and the value
    for 600 hours; hovering each shows its tooltip text; rows without a skyhook show `—`; clicking `Value`
    twice puts the highest value first;
  - open the settings dialog, untick `Show the skyhook value estimate`, `Apply`: the `Value` column is gone
    and the other columns are unchanged; reload: still gone; tick it again: the column is back (AC32, AC33);
  - restart the dev server and reload: both values are still there (not back to a near-zero `≥`), and the
    ledger file exists in the data directory;
  - leave the server polling live ESI for at least three polls: `tracking_since` does not move, and no planet
    that is still listed with the same window has an `emptied_at` set by those polls.
- The existing pocket test named under Affected components is updated, not deleted.

# Definition of done

- `scripts/verify` green (linters on touched files and the tests of lib and assets), full `mix test` green,
  Jest green.
- reviewer verdict PASS on the final commit.
- Every AC covered by a test or by the recorded runtime check.
- lib: only own files formatted; compiles with `--warnings-as-errors`; no migrations, resource snapshots or
  Ash resources.
- assets: no new tsc or ESLint errors in touched files; no new npm dependencies; map nodes and the summary
  store untouched.
- config: only the deletion of the surplus-hours lines.
- `docs/nearby-activity/README.md` updated as Required behavior 6 says; the known limitations are also in the
  final report.
- The final report of `implement` lists, for the user to apply by hand, the statements of the untracked
  `docs/nearby-activity/SPEC.md` that this change makes wrong, each with its replacement text: section 3.4
  ("No public project computes a skyhook ISK value from the public route"), section 5.6 (`PricesFetcher` as
  phase 3), section 5.8 (the `WANDERER_NEARBY_ACTIVITY_SURPLUS_HOURS` row), section 6.2 (`value_estimate` stays
  `null`; the new `value_lower_bound`), section 8.2 (`showValue` default and "phase 3"), section 10 (the
  surplus-hours getter in `env.ex`), section 11 phase 3 (the formula and "Do not turn `showValue` on by
  default"), open questions 1 and 2.
- No unrelated changes; no abstraction beyond the ledger module and the prices fetcher.

# Sources

- Base: `origin/main` at 7c826babdd6de583ca1adc445a83743e715bf5ab, snapshot `.agents/state/base/7c826babdd6d/`.
  `AGENTS.md`, `.agents/project/` and the untracked `docs/nearby-activity/SPEC.md` are not in git and were
  copied into the snapshot from the checkout; there is no `.agents/project/delivery.md`.
- Code read in the snapshot: `lib/wanderer_app/nearby_activity.ex`, `nearby_activity/skyhooks_fetcher.ex`,
  `kills_fetcher.ex`, `planets.ex`, `esi_client.ex`, `lib/wanderer_app/env.ex`, `config/runtime.exs`,
  `config/test.exs`, `assets/js/hooks/Mapper/types/nearbyActivity.ts`, `nearbyActivity/helpers.ts`,
  `nearbyActivity/store.ts`, `widgets/WNearbyActivity/WNearbyActivity.tsx`, `helpers.ts`,
  `NearbyActivitySettingsDialog.tsx`, `widgets/WSystemKills/helpers/killRowUtils.ts` (`formatISK` prints two
  decimals, too wide for this column), `docs/nearby-activity/README.md`, `docs/specs/nearby-activity-widget.md`,
  test names in `test/unit/nearby_activity/`.
- The user's untracked `docs/nearby-activity/SPEC.md` (sections 3, 10, phase 3, open questions), read only.
- ESI OpenAPI spec at compatibility date 2026-11-19
  (`https://esi.evetech.net/meta/openapi.json?compatibility_date=2026-11-19`): `/skyhooks/raidable` is public
  and returns `planet_id`, `solar_system_id`, `theft_vulnerability {start, end}`;
  `/corporations/{corporation_id}/structures/skyhooks/{skyhook_id}` returns `reagents[] {type_id,
  secured_stock, unsecured_stock, last_cycle}` ("use SDE to calculate the current values") behind scope
  `esi-structures.read_corporation.v1` and role `Station_Manager`. `https://esi.evetech.net/meta/changelog`
  and `/meta/compatibility-dates`: no date newer than 2026-11-19.
- Method: HookWatch forum thread
  `https://forums.eveonline.com/t/hookwatch-intelligent-skyhook-raid-and-routing-tool/520839` ("By recording
  the ESI public endpoint I can infer if a hook has been raided simply if the window ends early"; about 18,000
  windows and 3,700 raids in 28 days), confirmed in the user's chat.
- Mechanics: `https://www.eveonline.com/news/view/equinox-update-enhanced-skyhooks` (half of production to the
  secure bay, half to the surplus bay, the whole surplus bay drops in a raid),
  `https://wiki.eveuniversity.org/Orbital_Skyhook` (an unraided surplus rolls over),
  `https://www.eveonline.com/news/view/skyhook-enhancements-live-now-faq` (next window 72 hours plus a normal
  offset with a 3-hour standard deviation).
- Formula check, 2026-12-01: six Magmatic Gas planets from the reference tool's post, values divided by
  `amount_per_cycle * average_price` (ESI `/markets/prices`: 81143 at 1747.11, 81144 at 3453.78). Rows without
  `≥` give 252.4 and 253.4 hours of full output, which is 506 hours at half rate, 7.03 windows of 72 hours;
  rows with `≥` give 307.5 to 308.6 hours, one common reference moment. Jita sell differed from `average_price`
  by about 1%.
- Live check of `/skyhooks/raidable`, 2026-12-01 14:11–14:32 UTC, five readings 5 minutes apart (raw files in
  the session scratchpad, `scratchpad/esi/poll/`): 181 to 186 entries, about 75 open, every window exactly
  120 minutes; `Last-Modified` 1 to 53 seconds before each reading; entries that reach their `end` leave the
  list within a minute of it; no entry ever changed its window. Between the 14:22 and 14:27 readings three
  entries left the list before their `end`: planet 40145973 (20 minutes before its `end`), 40037595 (89
  minutes before) and 40036008 (113 minutes before, 7 minutes after its `start`); none came back in the next
  reading. So a raid shows as the entry leaving the list, not as a changed `end`. In one reading, windows not
  yet open averaged 19 to 20 per 20 minutes of start time and open ones 12 to 13, which fits about a third of
  open windows leaving the list early.
- Deduplication: `docs/specs/` holds `nearby-activity-widget` (left `value_estimate: nil` and `showValue` for a
  later phase), `nearby-activity-disabled-one-request`, `nearby-activity-planets-single-load`; none covers this.
  `gh pr list --state open`: none. `.agents/harness/issues list`: none. No `agent/skyhook-value-estimate`
  branch locally or on origin, no run directory.
- Vector: EVE ESI planetary monitoring tooling
- Spec review: PASS, rounds: 2, fixed: F1, F2, F3, F4, F5, F6, F7, rejected: none, open: none
