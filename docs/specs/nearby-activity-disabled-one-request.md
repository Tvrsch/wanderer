---
status: SPEC_READY
kind: implementation
open_questions: none
spec_version: 1
spec_id: nearby-activity-disabled-one-request
areas: [assets]
base_branch: main
base_commit: bae898cc7550821ff2fc540828fe7c6e9bcd524a
prepared_at: 2026-11-30T09:34:00Z
---

# Objective

With the nearby activity feature flag off on the server, the map's badge driver sends one `get_nearby_activity_summary` request and then stops, instead of sending a second one first.

# Current behavior

`useNearbyActivityDriver` (`assets/js/hooks/Mapper/nearbyActivity/useNearbyActivityDriver.ts`) runs one effect keyed on `[key, radius, npcThreshold]`. The effect returns at once when `nearbyActivityStore.getState().enabled === false`; otherwise it sends the first request after a 1 s debounce and then every 60 s.

When the effect re-runs while a request is in flight (the set of map system ids changes, or the radius or threshold changes), the old run is cleaned up and marked `cancelled`. Its reply is then dropped (`if (cancelled) return;`) before `nearbyActivityStore.applySummary`, so a `{enabled: false}` reply never reaches the store. The new run has already checked `enabled` (still `undefined`) at its start, so after its debounce it sends a second request; only that reply sets `enabled: false` and stops polling.

Observed in the runtime check of nearby-activity-widget (AC12): with the flag off, two `get_nearby_activity_summary` frames, both answered `{"enabled": false}`. The re-run of the effect as the trigger is inferred from the code, not observed; the runtime check below decides: if it still shows two frames, the cause is diagnosed again before the fix is delivered.

# Required behavior

1. A reply with `enabled: false` is applied to the store even when the run that sent it has been cancelled: the flag is a server setting and does not depend on the request's ids, radius or threshold.
2. A reply with `enabled: true` from a cancelled run is still ignored, as now: its data was requested for parameters that are no longer current.
3. Every poll, before sending, checks the store: if `enabled === false`, it sends nothing and stops its run's timers. This covers a disabled reply that arrived after the current run started but before its debounce or interval fired.
4. With the flag on, behavior is unchanged: the same debounce, interval, request payload and store updates.
5. Known limitation: a second request can still go out if, after a re-run, the old run's disabled reply takes longer than the 1 s debounce to arrive. The server answers `%{enabled: false}` without doing any work, so on a working connection this window is not reached.

# Acceptance criteria

AC1. Flag off, no re-run of the effect — exactly one summary request is sent; after the `{enabled: false}` reply no further request is sent while timers advance by several poll intervals, and the store's `enabled` is `false`.
AC2. Flag off, the effect re-runs (the map's system id set changes) after the first request is sent and before its reply arrives; the `{enabled: false}` reply then arrives before the new run's debounce fires — no second request is sent, and the store's `enabled` is `false`.
AC3. Flag off, the effect re-runs because the radius or the NPC threshold setting changes while the first request is in flight; the disabled reply arrives before the new run's debounce fires — no second request is sent.
AC4. Flag on, the effect re-runs while a request is in flight; the old request's `{enabled: true, ...}` reply arrives after the re-run — that reply is not applied to the store (the store does not get its systems), and the new run polls with the new parameters as before.
AC5. Flag on, no re-run — the first request is sent after the 1 s debounce and then every 60 s with `solar_system_ids`, `radius` and `npc_threshold` as before.
AC6. The store's `enabled` is already `false` when the driver mounts or re-runs — no request is sent (existing behavior kept).
AC7. A request fails (the promise rejects) — a warning is logged and polling continues on the interval, as before; a rejection from a cancelled run does not stop the current run.
AC8. The map has no systems (`key === ''`) — no request is sent (existing behavior kept).

# Constraints

- Only fork files change: `useNearbyActivityDriver.ts` and a new Jest test next to it. No upstream files, no server changes, no new npm dependencies.
- The driver keeps subscribing to nothing that changes on a poll: the host `MapRootContent` re-renders the whole map, so `enabled` is still read from the store, not subscribed to.
- Keep the change inside the effect body: the pending widget PR (`nearby-activity` → `main`) edits this file's import line and its settings selector line, and the two must merge without conflict.

# Non-goals

- Issue #3 (planet table cold load logging): separate task, its code is not on `main` yet.
- The widget's own pocket polling (`usePocket`): it already sends one request when the flag is off.
- Reacting to the server flag being turned on during a session: a flag change needs a server restart and the page reconnects.

# Decisions

none

# Assumptions

- Task outside the session vector ("Git remote authentication setup"), taken as is: the user asked to fix the filed issues.
- A disabled reply that arrives after the new run's request has already been sent can still produce a second request; the fix targets the observed case, where a reply arrives well within the 1 s debounce. Making it impossible would need serializing requests across runs, which is more than the issue needs.
- The test mocks `useMapRootState` (and `getSystemStaticInfo` where needed) with Jest module mocks, and drives the hook with `react-dom/client` and fake timers, like `WNearbyActivity/usePocket.test.ts` on the widget branch.

# Affected components

assets:
- `assets/js/hooks/Mapper/nearbyActivity/useNearbyActivityDriver.ts` — apply a disabled reply from a cancelled run; check the store before each send.
- `assets/js/hooks/Mapper/nearbyActivity/useNearbyActivityDriver.test.ts` (new) — AC1–AC8.

# Verification requirements

- `scripts/verify` green: Jest (including the new test and the existing `nearbyActivity/store.test.ts`, `nearbyActivity/helpers.test.ts`), ESLint and tsc on the touched files, full `mix test` as the project check runs it.
- runtime check with playwright-cli on the dev server with the flag off: open a map with k-space systems, add a system to the map within the first seconds (or change the radius setting) so the effect re-runs, and count `get_nearby_activity_summary` frames over 70 s: exactly one. With the flag on: the badges still appear and requests repeat every 60 s.

# Definition of done

- `scripts/verify` green; reviewer verdict PASS on the final commit; no unrelated changes.
- Jest green; no new tsc or ESLint errors in touched files; no new npm dependencies.
- The map root and nodes do not re-render more than before (the driver subscribes to nothing new).

# Sources

- Snapshot: `.agents/state/base/bae898cc7550` (origin/main bae898cc).
- Read: `assets/js/hooks/Mapper/nearbyActivity/useNearbyActivityDriver.ts`, `store.ts` (`applySummary`, `enabled`), `types/mapHandlers.ts` (`getNearbyActivitySummary = 'get_nearby_activity_summary'`), `components/mapRootContent/MapRootContent.tsx` (host), `AGENTS.md`.
- Deduplication: no `docs/specs` on main; no open PRs touching this behavior (the widget, pending as a PR `nearby-activity` → `main`, only changes the driver's import and settings selectors); no other runs. The issue text names the event `get_nearby_activity`; its real name is `get_nearby_activity_summary`.
- Issues: #4
- Vector: Git remote authentication setup
- Spec review: PASS, rounds: 1, fixed: none, rejected: none, open: none
