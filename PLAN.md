# Paseo Pronto — Multi-Agent Implementation Plan

## Goal Description

Build **Paseo Pronto**, an independent, 100% native Apple multiplatform client (Swift 6.4 / SwiftUI for **iOS 27.1+ / iPadOS / iPhone Duo / macOS 27.1+**) for Paseo built around four pillars from [goals.md](./goals.md):

1. **iOS & macOS Native System Surfaces First:** Lock Screen Live Activities (`ActivityKit` + Push-to-Start + `stale-date`/`relevance-score`/`dismissal-date`), Dynamic Island (minimal/compact/expanded), StandBy, interactive Home/Lock Screen/Desktop `WidgetKit` widgets, zero-open `LiveActivityIntent` **Approve / Deny** actions, and a native macOS `MenuBarExtra` triage companion.
2. **Zero-Login, Privacy-First Tailscale + Per-User Durable Object Stack:** No accounts, no cloud relay for code/chat, no global shared DB. Every dev host runs a thin server-only Paseo plugin behind `tailscale serve --bg --https=6789 http://127.0.0.1:6789`, discovers sibling Paseo hosts via `tailscale status --json`, and dispatches push lifecycle events to a **per-user SQLite-backed Cloudflare Durable Object (`UserPushCoordinator`)** keyed by an opaque user/tailnet hash.
3. **Full Offline Inspection & Disconnected-Host UX:** Explicit reachability state machine (`connected`, `reconnecting`, `offline`, `tailscaleOff`) backed by a persistent on-device offline snapshot store (hosts, lane feeds, **and full per-task `TaskDetail` snapshots** including First prompt, Last reply, folded work summary, timeline, Git/PR metadata, and subtasks) so you can still inspect what every agent was doing when hosts disconnect (`Offline Snapshot • last synced Xm ago`), plus DO alarms that mark Lock Screen Live Activities stale/offline automatically if a host sleeps mid-turn.
4. **iPhone Duo–First Adaptive UX + Better Paseo Task Depth:** Continuous pose-adaptive layout inspired by *Spark on iPhone Duo* (`NavigationSplitView` + iOS 27.1+ `ArrangementView` / `.division` folding region), paired with *Better Paseo* (`RoundRedDot/better-paseo`) state lanes and progressive per-task disclosure when unfolded or on macOS/iPad.

Native UI direction: editorial hierarchy and restrained status color, using Apple system controls and the Spark / Better Paseo interaction patterns above.

Verified local environment baseline: **Xcode 27.2**, **iOS 27.2 SDK**, **macOS 27.2 SDK**, **Swift 6.4.2**, **Paseo 0.19.1**, **Tailscale**, **Node**, and **Bun**.

---

## Locked Architectural Decisions

1. **Deployment Targets:** **iOS 27.1+ / iPadOS 27.1+ / iPhone Duo** and **macOS 27.1+** natively via one shared multiplatform SwiftUI app + `ProntoKit` SwiftPM package (`#if os(iOS)` guards iOS-only `ActivityKit` / Dynamic Island / `.division` folding region APIs; macOS adds `MenuBarExtra` + Desktop `WidgetKit` + native window ergonomics).
2. **Independent Bundle IDs & No Apple Dev ID Required Yet:** Uses independent reverse-DNS identifiers centralized in `apple/Config.xcconfig`:
   - App Bundle ID: `app.pronto.client`
   - Widget Extension: `app.pronto.client.widgets`
   - App Group: `group.app.pronto.client`
   - Default local dev uses `DEVELOPMENT_TEAM = ""` and unsigned/local simulator + macOS builds (with optional `LocalSigning.xcconfig` override for adding an Apple Developer Team ID & APNs entitlements later).
3. **Tailscale Serve Port:** Standardized on `tailscale serve --bg --https=6789 http://127.0.0.1:6789` (`https://<host>.<tailnet>.ts.net:6789`) — one straightforward command, valid Let's Encrypt TLS out of the box, and keeps `:443` free for other host services.
4. **Cloudflare Per-User Durable Object (`UserPushCoordinator`):**
   - SQLite-backed DO (`new_sqlite_classes: ["UserPushCoordinator"]`), deterministically routed via `env.USER_PUSH_COORDINATOR.getByName(opaqueUserKey)` (where `opaqueUserKey = SHA-256(userSecret)`).
   - Typed DO RPC methods (`registerDevice`, `ingestHostEvent`, `getStatus`) — never legacy `fetch()` inside the DO.
   - Coordinates APNs device & Live Activity push tokens across all of a user's hosts, deduplicates pushes (`apns-collapse-id`), globally prunes `410`/`BadDeviceToken` tokens, and uses **DO Alarms (`ctx.storage.setAlarm`)** to detect silent/sleeping hosts mid-turn and push an `offline`/stale Live Activity update automatically.
   - **Privacy boundary:** DO SQLite stores *only* push tokens, opaque host IDs, and minimal Live Activity state (title/status/heartbeat timestamps) — never source code, diffs, prompts, or conversation logs.
5. **Full On-Device Offline Snapshot Persistence:** `ProntoState` persists full `CachedFleetSnapshot` + `CachedTaskDetail` records (eagerly caching active/waiting/review task details while connected) so offline browsing remains rich and read-only mutations give immediate, honest feedback.

---

## System Architecture

```mermaid
flowchart LR
    subgraph DevHost["Dev Host(s) (macOS / Linux)"]
        Daemon["Paseo Daemon (localhost:6767)"]
        Bridge["Paseo Pronto Bridge Plugin (127.0.0.1:6789)"]
        Tailscaled["tailscaled (tailscale status --json)"]
        TSServe["tailscale serve (--https=6789 + Identity Headers)"]
        Daemon <--> Bridge
        Tailscaled --> Bridge
        Bridge <--> TSServe
    end

    subgraph Cloud["Cloudflare Edge (Per-User Durable Object)"]
        Edge["Worker Router (Bearer Auth -> SHA-256 userKey)"]
        DO["UserPushCoordinator DO (SQLite + Alarms + ES256 JWT)"]
        APNs["Apple APNs (api.push.apple.com)"]
        Edge -->|"RPC: getByName(userKey)"| DO
        DO -->|"alert + liveactivity + stale alarm"| APNs
    end

    subgraph AppleClient["iPhone / iPhone Duo / iPad / macOS (Zero Login)"]
        VPN["System Tailscale VPN"]
        Intents["LiveActivityIntent & AppIntents"]
        Surfaces["Live Activities / Dynamic Island / Widgets / macOS MenuBarExtra"]
        App["Paseo Pronto Multiplatform SwiftUI App"]
        OfflineStore["App Group + Persistent Offline TaskDetail Store"]
        APNs --> Surfaces
        Surfaces --> Intents
        Intents --> VPN
        App --> VPN
        App <--> OfflineStore
        Surfaces <--> OfflineStore
        Intents <--> OfflineStore
    end

    Bridge -->|"POST /v1/events & /v1/devices"| Edge
    VPN <-->|"WireGuard + TLS (REST + SSE)"| TSServe
```

---

## Guardrails & Engineering Constraints

> [!IMPORTANT]
> **Production Dependency Policy (Zero Third-Party Runtime Deps)**
> - `packages/apns-worker`: Native WebCrypto (`SubtleCrypto` ES256) + Cloudflare Workers `DurableObject` (`cloudflare:workers`) + `fetch` API only (`wrangler`, `vitest`, `@cloudflare/vitest-pool-workers` as devDependencies).
> - `packages/paseo-pronto-bridge`: Paseo-provided `@getpaseo/plugin` + `zod` + Node built-ins (`node:http`, `node:fs/promises`, `node:child_process`, `node:crypto`) only.
> - `apple/`: 100% native Apple frameworks (`SwiftUI`, `ActivityKit`, `WidgetKit`, `AppIntents`, `Network`, `UserNotifications`, `Observation`).

> [!IMPORTANT]
> **Paseo Plugin Trust & Local Installation (`T11`)**
> Installing `paseo-pronto-bridge` on a local Paseo daemon requires `pluginsEnabled: true` in Paseo's `config.json`. Execution agents must check `paseo daemon status --json` and ask explicit user permission before changing `pluginsEnabled` if it is currently disabled.

> [!WARNING]
> **Paseo SDK 0.19 Action Boundaries**
> Verified against Paseo 0.19 SDK docs: `agents.list`, `agents.ref(id).respondToPermission`, `.archive()`, `.send()`, `.refresh()`, `.timeline.refetch({ wholeTurns: true })`, `workspaces.list`, `projects.list`, and `hosts.list` are first-class SDK APIs. For **read/unread tracking**, **stop/unarchive**, and **Git ahead/behind/dirty counts**, Task **T2** must inspect the installed `@getpaseo/plugin` 0.19.1 `.d.ts` definitions first and use daemon-stored plugin metadata + cached `git status --porcelain=v2 --branch` as a clean fallback where the SDK does not expose them directly.

---

## Agent Routing & Execution Waves (`agy` vs `omp+gpt`)

### Routing Philosophy
- **`omp+gpt`** owns **deterministic contracts, backend infrastructure (Cloudflare Per-User DO Worker + Paseo Host Bridge plugin), protocol/state-machine logic, and headless multiplatform Swift core (`ProntoKit` + persistent offline store)** where strict TypeScript/Swift typing, DO SQLite/Alarm/WebCrypto correctness, and automated unit/integration test loops shine.
- **`agy`** owns **multiplatform Xcode project wiring (iOS 27.1+ & macOS 27.1+), iOS-native visual surfaces (Live Activities, Dynamic Island, StandBy, Widgets, `LiveActivityIntent` UX), macOS `MenuBarExtra` & desktop ergonomics, Spark-inspired iPhone Duo pose layouts, Better Paseo visual Task Details, offline UX states, and Simulator/macOS visual verification**.

### Parallel Execution DAG

```mermaid
flowchart TD
    T0["T0: Monorepo & Wire Contract [omp+gpt]"]
    T1["T1: Cloudflare Per-User DO Push Worker [omp+gpt]"]
    T2["T2: Paseo Bridge Core, Discovery & Projector [omp+gpt]"]
    T3["T3: Paseo Bridge Hooks, Heartbeats & DO Push Client [omp+gpt]"]
    T4["T4: ProntoKit Multiplatform Core & Offline Store [omp+gpt]"]
    T5["T5: Multiplatform Xcode Project (iOS + macOS + Widgets) [agy]"]
    T6["T6: Live Activities, Dynamic Island & Intents [agy]"]
    T7["T7: Interactive Widgets (iOS + macOS) & MenuBarExtra [agy]"]
    T8["T8: Zero-Login Onboarding, Host Health & Offline Banners [agy]"]
    T9["T9: iPhone Duo & macOS Adaptive Shell + Triage Feed [agy]"]
    T10["T10: Unfolded Task Details (Online + Offline) & Quick Reply [agy]"]
    T11["T11: End-to-End, Offline Fault Injection, macOS & Simulator QA [agy + omp+gpt]"]

    T0 --> T1
    T0 --> T2
    T0 --> T4
    T1 --> T3
    T2 --> T3
    T4 --> T5
    T5 --> T6
    T5 --> T8
    T6 --> T7
    T8 --> T9
    T9 --> T10
    T3 --> T11
    T6 --> T11
    T7 --> T11
    T10 --> T11
```

### Task Board (For Agent Pickup)

> Status legend: `[ ]` pending · `[~]` in progress · `[x]` done

| Status | ID | Wave | Agent | Title | Depends On | Owned Paths (Strict Isolation) |
| --- | --- | --- | --- | --- | --- | --- |
| `[x]` | **T0** | 0 | `omp+gpt` | Canonical v1 Wire Contract, Offline Snapshot Schema & Fixtures | — | `contracts/`, root `.gitignore`, `README.md` |
| `[x]` | **T1** | 1 | `omp+gpt` | Cloudflare Per-User Durable Object APNs Worker (`UserPushCoordinator`) | `T0` | `packages/apns-worker/` |
| `[x]` | **T2** | 1 | `omp+gpt` | Paseo Bridge: HTTP/SSE Server, Tailscale Discovery & Task Projector | `T0` | `packages/paseo-pronto-bridge/` *(excluding `push-dispatcher.ts`)* |
| `[x]` | **T3** | 1.5 | `omp+gpt` | Paseo Bridge: Lifecycle Hooks, Active Heartbeats & DO Push Client | `T1`, `T2` | `packages/paseo-pronto-bridge/server/push-dispatcher.ts`, hook wiring in `index.server.ts`, `test/push-dispatcher.test.ts` |
| `[x]` | **T4** | 1 | `omp+gpt` | `ProntoKit` Multiplatform SwiftPM Core (Models, Client, SSE, Reachability, Full Offline Store, Intents) | `T0` | `apple/ProntoKit/` |
| `[x]` | **T5** | 2 | `agy` | Multiplatform Xcode Project (`iOS 27.1+` + `macOS 27.1+` + `WidgetExtension`, Unsigned Local Dev Ready) | `T4` | `apple/PaseoPronto.xcodeproj/`, `apple/Config.xcconfig`, `apple/PaseoProntoApp/App/`, entitlements |
| `[x]` | **T6** | 2.5 | `agy` + `omp+gpt` | iOS Live Activities, Dynamic Island, StandBy & Lock-Screen Intents *(Primary Surface)* | `T5` | `apple/PaseoProntoWidgets/LiveActivity/`, `apple/ProntoKit/Sources/ProntoIntents/` *(UI/error feedback refinement)* |
| `[x]` | **T7** | 3 | `ios-coder` | Interactive iOS + macOS Widgets & macOS `MenuBarExtra` Companion *(Primary Surface)* | `T6` | `apple/PaseoProntoWidgets/Widgets/`, `apple/PaseoProntoWidgets/PaseoProntoWidgetsBundle.swift`, `apple/PaseoProntoApp/MacMenuBar/` |
| `[x]` | **T8** | 2.5 | `agy` | Zero-Login Seed Setup, Auto-Discovery & Disconnected-Host Feedback UI | `T5` | `apple/PaseoProntoApp/Onboarding/`, `apple/PaseoProntoApp/Hosts/` |
| `[x]` | **T9** | 3 | `agy` | Spark-Inspired iPhone Duo & macOS Adaptive Shell + Lane Triage Feed | `T8` | `apple/PaseoProntoApp/DuoLayout/`, `apple/PaseoProntoApp/Feed/` |
| `[x]` | **T10** | 3.5 | `ios-coder` | Better Paseo–Inspired Unfolded Task Details (Online + Offline Snapshot Mode) & Quick Reply | `T9` | `apple/PaseoProntoApp/TaskDetail/` |
| `[ ]` | **T11** | 4 | `agy` + `omp+gpt` | End-to-End Integration, Offline Fault Injection, macOS App & iOS Simulator QA | `T3`, `T6`, `T7`, `T10` | Verification scripts, integration tests, walkthrough |

> [!TIP]
> **Maximum Parallelism:** Right after **T0** lands, **T1**, **T2**, and **T4** run completely in parallel across three `omp+gpt` workers with zero file overlap. Right after **T4** + **T5**, **T6** (iOS System Surfaces) and **T8** (Onboarding/Hosts) run in parallel via `agy`. Because the app builds natively for **macOS 27.1+**, you can also launch and verify the live desktop app + `MenuBarExtra` immediately on your Mac without needing an Apple Developer ID.

---

## Detailed Task Specifications

### T0 — Canonical Wire Contract & Fixtures (`omp+gpt`)

Define a single source of truth for REST, SSE, Offline Snapshot, and Per-User DO Push payloads so TypeScript and Swift decode identical shapes.

- **[NEW]** `contracts/pronto-api-v1.schema.json`
- **[NEW]** `contracts/fixtures/` (`health.json`, `hosts.json`, `feed.json`, `task-detail.json`, `sse-events.ndjson`, `do-host-event.json`, `do-device-register.json`)
- **[NEW]** `contracts/verify-fixtures.test.mjs`, root `.gitignore`, `README.md`

Key wire contract shapes:
- **`GET /v1/health`**: `{ version, hostId, hostname, tailnetDnsName, paseoVersion, ok: true, serverTime }`
- **`GET /v1/hosts`**: `{ selfHost, discoveredHosts: [{ hostId, hostname, dnsName, baseUrl, online, bridgeReachable, lastSeenAt, paseoVersion, waitingCount, runningCount, reviewCount }] }`
- **`GET /v1/feed`**:
  - `hostId`, `generatedAt`, `counts: { waiting, running, review, done, archived }`
  - `lanes: { waiting: TaskSummary[], running: TaskSummary[], review: TaskSummary[], done: TaskSummary[] }`
  - `pendingPermissions: PendingPermission[]`
  - `TaskSummary` carries: `id`, `hostId`, `lane`, `status`, `failed`, `title`, `projectName`, `projectColor`, `projectIcon`, `workspaceName`, `provider`, `model`, `thinkingLevel`, `mode`, `turnStartedAt`, `turnEndedAt`, `waitingSince`, `contextUsageRatio`, `planSummary`, `subtaskCounts: { running, waiting, failed, done }`, `parentId`, `isSubagentReadOnly`, `unread`, `topPermission?`, `lastError?`.
- **`GET /v1/tasks/:id`**: Full unfolded `TaskDetail` (extends `TaskSummary` with `properties: { workspaceKind, directory, branch, gitAhead, gitBehind, gitDirty, linkedPrUrl, linkedPrNumber, labels, parentTitle, parentArchived }`, `usage: { contextRatio, inputTokens, cachedTokens, outputTokens, totalCostUsd, lastTurnDurationMs }`, `activity: { createdAt, lastMessageAt, turnStartedAt, waitingSince, lastErrorAt }`, `workSummary: { stepCount, toolCallCount, editedFileCount, linesAdded, linesRemoved, files[] }`, `firstPrompt`, `lastReply`, `subtasks[]`, `timeline[]`).
- **`GET /v1/events`**: SSE stream (`event: heartbeat | feed_patch | permission_requested | permission_resolved | turn_started | turn_finished | host_changed`) with `id:` monotonic sequence numbers and 15s heartbeat events for instant disconnect detection.
- **`POST /v1/permissions/:id/respond`**: `{ agentId, behavior: "allow" | "deny", message?, answers? }`
- **`POST /v1/tasks/:id/action`**: `{ action: "stop" | "mark_read" | "keep_unread" | "archive" | "unarchive" | "reply", text? }`
- **`POST /v1/devices`**: `{ deviceId, bundleId, environment: "production" | "sandbox", alertToken?, liveActivityStartToken?, activityTokens?: Record<string, string> }`
- **Cloudflare DO Push Event (`POST /v1/push/events`):** `{ hostId, hostName, eventType: "turn_started" | "permission_requested" | "permission_resolved" | "turn_finished" | "task_closed" | "host_heartbeat", taskId?, title?, projectName?, phase?, turnStartedAt?, contextUsageRatio?, permissionSummary?, staleAfterSeconds, sentAt }`

**Done Criteria (T0):** `node --test contracts/verify-fixtures.test.mjs` validates all fixtures against schema cleanly.

---

### T1 — Cloudflare Per-User Durable Object APNs Worker (`omp+gpt`)

Optimized for **one SQLite-backed Durable Object per user** (`UserPushCoordinator`) following Cloudflare Workers + Durable Objects best practices:

- **[NEW]** `packages/apns-worker/wrangler.jsonc`
  - `compatibility_date`: `"2026-12-04"`
  - Structured Worker logs without invocation logs or automatic traces. APNs request paths contain push tokens and must not enter observability data.
  - `durable_objects.bindings`: `[{ "name": "USER_PUSH_COORDINATOR", "class_name": "UserPushCoordinator" }]`
  - `migrations`: `[{ "tag": "v1", "new_sqlite_classes": ["UserPushCoordinator"] }]`
  - Secrets via Wrangler secrets (`APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_AUTH_KEY_P8`, optional `ACCESS_SHARED_PEPPER`).
- **[NEW]** `packages/apns-worker/src/auth.ts`
  - Authenticates incoming requests via per-user opaque `Authorization: Bearer <userSecret>` (plus optional deployment pepper) and derives deterministic `userKey = hex(SHA-256(pepper + ":" + userSecret))` using WebCrypto. Uses constant-time checks where verifying optional admin/deployment keys. Zero user accounts, zero email/PII stored.
- **[NEW]** `packages/apns-worker/src/jwt.ts`
  - Imports PKCS#8 `.p8` ECDSA P-256 private key via `crypto.subtle.importKey`, signs ES256 JWT (`alg: "ES256"`, `kid`, `iss`, `iat`), and caches the JWT in isolate memory for 45 minutes keyed by `keyId`.
- **[NEW]** `packages/apns-worker/src/apns.ts`
  - Dispatches `POST https://api.push.apple.com/3/device/<token>` (or `api.sandbox.push.apple.com`), setting exact `apns-topic` (`<bundleId>` vs `<bundleId>.push-type.liveactivity`), `apns-push-type`, `apns-priority`, `apns-collapse-id`, and `apns-expiration`. Returns `{ ok, status, reason, invalidToken }`.
- **[NEW]** `packages/apns-worker/src/coordinator.ts` (`export class UserPushCoordinator extends DurableObject<Env>`)
  - Initializes DO SQLite schema inside `ctx.blockConcurrencyWhile()` in constructor ONLY (never across external `fetch()`):
    - `devices(device_id PRIMARY KEY, bundle_id, environment, alert_token, start_token, updated_at)`
    - `live_activities(task_key PRIMARY KEY, host_id, host_name, task_id, title, project_name, phase, turn_started_at, stale_at, last_heartbeat_at, marked_offline INTEGER)`
    - `activity_tokens(device_id, task_key, push_token, PRIMARY KEY (device_id, task_key))`
  - **Typed RPC Methods** (called via `env.USER_PUSH_COORDINATOR.getByName(userKey)`):
    - `registerDevice(payload)`: persists device alert token, Push-to-Start token, and per-task Live Activity update tokens in DO SQLite (synchronous `sql.exec`, persist before external I/O).
    - `ingestHostEvent(event)`: single-writer coordinator across all of a user's hosts — updates `live_activities` + `stale_at`, dispatches APNs Push-to-Start / `update` / `end` + `alert` fallback (respecting `relevance-score`, `stale-date`, `dismissal-date`), prunes any `invalidToken` immediately across all future host events, and schedules the single DO alarm (`ctx.storage.setAlarm(nextEarliestStaleAt)`).
    - `alarm()`: queries DO SQLite for active `live_activities` where `stale_at <= now` and `marked_offline = 0` (meaning the dev host slept or dropped mid-turn without sending `turn_finished`!), marks them offline in SQLite, pushes a stale/offline APNs Live Activity update (`phase: "offline"`), and reschedules the alarm for the next earliest active deadline (or clears the alarm when idle).
- **[NEW]** `packages/apns-worker/src/index.ts`
  - Thin stateless entry router: `GET /health`, `POST /v1/devices`, `POST /v1/push/events` (bounds body size, derives `userKey`, calls typed DO RPC, never logs tokens or secrets).

**Done Criteria (T1):** `wrangler types`, `tsc --noEmit`, and Cloudflare Vitest (`@cloudflare/vitest-pool-workers`) pass covering: DO SQLite schema init, deterministic per-user isolation (`userA` vs `userB`), ES256 WebCrypto JWT signature verification, Push-to-Start vs `update` vs `end` routing, `410` token pruning, and **DO `alarm()` triggering an automatic offline Live Activity push when a host stops heartbeating**.

---

### T2 — Paseo Host Bridge Plugin: Server, Discovery & Task Projector (`omp+gpt`)

Server-only Paseo plugin (`index.server.ts`, no `index.client.tsx` so Paseo mobile/desktop clients carry zero bundle overhead).

- **[NEW]** `packages/paseo-pronto-bridge/paseo-plugin.json` (`requirements.paseo: ">=0.19.1"`) & `OVERVIEW.md`
- **[NEW]** `packages/paseo-pronto-bridge/shared/settings.ts`
  - Host-scoped `defineSettings`: `bindPort` (default `6789`), `tailscaleServePort` (default `6789`), `apnsWorkerUrl`, `userPushSecret` (shared per-user opaque secret across that user's hosts to route into their DO), `apnsEnvironment` (`"production" | "sandbox"`), `staleAfterSeconds` (default `120`), `allowedTailnetLogins` (optional allowlist checked against `Tailscale-User-Login`).
- **[NEW]** `packages/paseo-pronto-bridge/server/discovery.ts`
  - Runs `tailscale status --json` via `@getpaseo/plugin/server`'s `execCommand` (15s cache + in-flight deduplication).
  - Probes online peers in parallel with bounded concurrency (500–1500ms timeout) against `https://<dnsName>:6789/v1/health`, caching results so `GET /v1/hosts` stays sub-50ms and never stalls on sleeping laptops.
- **[NEW]** `packages/paseo-pronto-bridge/server/projector.ts` & `server/git.ts`
  - Maintains live daemon observations (`paseo.agents.list({ subscribe: {} })`, `paseo.workspaces.list()`, `paseo.projects.list()`) and releases them cleanly on plugin teardown.
  - Classifies non-background agents (`!agent.background`) into Better Paseo lanes: `waiting` (oldest wait first), `running` (longest first, including parents with active subtasks), `review` (unread finished or failed), `done` / `archived`.
  - Computes `TaskDetail` on demand for `GET /v1/tasks/:id`: `agent.timeline.refetch({ direction: "tail", limit: 1, wholeTurns: true })` → folded work card (`stepCount`, `toolCallCount`, `editedFileCount`, `+linesAdded / -linesRemoved`), `firstPrompt`, `lastReply`, plus cached `git status --porcelain=v2 --branch` (10s TTL per workspace).
- **[NEW]** `packages/paseo-pronto-bridge/server/http.ts` & `server/device-store.ts`
  - `node:http` server bound strictly to `127.0.0.1:6789` (never `0.0.0.0`).
  - Optional `Tailscale-User-Login` check when `allowedTailnetLogins` is configured; zero login required by default.
  - SSE `/v1/events` fan-out with 15s heartbeats and clean client teardown on plugin unload.
  - Atomic local JSON store of registered devices (and forwards registrations to the user's Cloudflare DO when `apnsWorkerUrl` is configured).

**Done Criteria (T2):** `npm run typecheck` and `vitest` pass covering Tailscale JSON parsing, peer probe timeouts, lane sorting, folded work-card diff counting, and SSE heartbeat/disconnect cleanup.

---

### T3 — Paseo Host Bridge Plugin: Lifecycle Hooks, Active Heartbeats & DO Push Client (`omp+gpt`)

- **[NEW]** `packages/paseo-pronto-bridge/server/push-dispatcher.ts`
- **[MODIFY]** `packages/paseo-pronto-bridge/index.server.ts` (hook registrations, active-turn heartbeat timer, cleanup)
- **[NEW]** `packages/paseo-pronto-bridge/test/push-dispatcher.test.ts`

Subscribes to Paseo 0.19 hooks (all `async`, skipping `event.agent.background === true`):
- `agent.permission.before` → `eventType: "permission_requested"` (high priority, `relevance-score: 100`, `staleAfterSeconds: 300`).
- `agent.permission.after` → `eventType: "permission_resolved"` (`phase: "running"`, `staleAfterSeconds: 120`).
- `agent.turn.before` → `eventType: "turn_started"` + enables periodic 60s `host_heartbeat` while any turn is active (automatically stops timer when zero turns are running → zero idle traffic, and if the laptop sleeps mid-turn the DO alarm fires!).
- `agent.turn.after` → `eventType: "turn_finished"` (includes `outcome.kind`: `completed` | `failed` | `canceled`).
- `agent.close.after` / `agent.archive.after` → `eventType: "task_closed"`.
- Forwards `POST /v1/devices` registrations to the user's DO (`POST /v1/devices` with `Authorization: Bearer <userPushSecret>`).

**Done Criteria (T3):** `npm run typecheck` and `vitest` pass covering every hook → DO event payload, active-turn heartbeat timer start/stop on idle & cleanup, and offline retry/backoff resilience.

---

### T4 — `ProntoKit` Multiplatform SwiftPM Core & Full Offline Store (`omp+gpt`)

Pure Swift 6.4 package supporting **both `.iOS(.v27)` and `.macOS(.v27)`** following `write-swift` rules: `struct`/`enum` value types, `Sendable` public models, Approachable Concurrency, `nonisolated` library APIs, `Logger` (`os`), and **Swift Testing (`@Test`, `#expect`, `#require`)**.

- **[NEW]** `apple/ProntoKit/Package.swift` (platforms: `[.iOS("27.1"), .macOS("27.1")]`)
  1. `ProntoModels` — `Codable`, `Sendable`, `Equatable`, `Identifiable` DTOs mirroring `contracts/pronto-api-v1.schema.json`. `#if os(iOS)` exposes `ProntoActivityAttributes` (`ActivityAttributes` with `ContentState`).
  2. `ProntoClient` — `URLSession` REST client + streaming `AsyncThrowingStream<ProntoSSEEvent, Error>` parser; MagicDNS input normalizer (`"mac-mini"` → `https://mac-mini:6789` / `https://mac-mini.<tailnet>.ts.net:6789`); typed `ProntoClientError` (`tailscaleUnavailable`, `hostUnreachable(hostId, underlying)`, `httpError(status, body)`, `decodingError`, `permissionAlreadyResolved`).
  3. `ProntoState` —
     - **Full Persistent Offline Snapshot Store (`OfflineSnapshotStore`):**
       - Stores a lightweight **App Group summary snapshot** (`fleet-summary.json`, fast read for Widgets/Live Activities/Intents) **plus full per-task `TaskDetail` snapshots** (`tasks/<hostId>/<taskId>.json`, bounded LRU e.g. last 100 tasks per host) using atomic file-coordinated writes (gracefully falling back to `Application Support` when running unsigned without an App Group entitlement on macOS/Simulator!).
       - **Proactive Offline Prefetcher:** While connected, automatically prefetches `GET /v1/tasks/:id` for `waiting`, `running`, and recent `review` tasks (throttled/bounded) so if a host suddenly disconnects or sleeps, the user can immediately open those tasks offline and read the **First prompt, Last reply, folded work summary, diffs, Git branch/PR, subtasks, and usage** with an explicit `Offline Snapshot • last synced Xm ago` timestamp.
     - **Reachability State Machine (`ReachabilityMonitor`):** Combines `NWPathMonitor` (active network + Tailscale utun/VPN path) with per-host SSE heartbeat watchdog (`connected` → `reconnecting` after 20s → `offline` after 45s or failed probe, capped exponential backoff 2s → 4s → 8s → 16s → 30s).
  4. `ProntoIntents` — Shared `AppIntents` (`ApprovePermissionIntent`, `DenyPermissionIntent`, `StopTaskIntent`, `RefreshFleetIntent`; conforms to `LiveActivityIntent` under `#if os(iOS)`). Executes directly against the host's Tailscale bridge URL (6s timeout), updates the snapshot store + Live Activity `ContentState`, and on offline failure writes explicit feedback (`"Host unreachable — check Tailscale or wake <host>"`) instead of hanging or failing silently.

**Done Criteria (T4):** `cd apple/ProntoKit && swift test` passes 100% natively on macOS (fixture decoding against `contracts/fixtures/`, SSE partial-chunk parsing, reachability state transitions, backoff timing, **full `TaskDetail` offline round-trip persistence + LRU eviction + unsigned container fallback**, and mock `URLProtocol` intent success/offline-failure tests).

---

### T5 — Multiplatform Xcode Project (`iOS 27.1+` + `macOS 27.1+` + `WidgetExtension`) (`agy`)

- **[NEW]** `apple/PaseoPronto.xcodeproj`, `apple/Config.xcconfig`, `apple/PaseoProntoApp/App/`
- **Targets:**
  - `PaseoPronto` (Multiplatform SwiftUI App: iOS 27.1+ / iPadOS 27.1+ / iPhone Duo / macOS 27.1+)
  - `PaseoProntoWidgets-iOS` (`WidgetExtension` for iOS Live Activities + Home/Lock Screen Widgets)
  - `PaseoProntoWidgets-macOS` (`WidgetExtension` for macOS Desktop Widgets)
- **Zero-Friction Local Dev (No Apple Dev ID Yet):**
  - `apple/Config.xcconfig` centralizes `PRONTO_BUNDLE_PREFIX = app.pronto.client`, `PRONTO_APP_GROUP = group.app.pronto.client`, `DEVELOPMENT_TEAM = ""`.
  - Optional gitignored `apple/LocalSigning.xcconfig` lets the user plug in an Apple Developer Team ID & APNs entitlements later without touching `.xcodeproj`.
  - macOS builds & runs directly on this Mac (`CODE_SIGN_IDENTITY = "-"`, ad-hoc local run) and iOS builds cleanly for `iphonesimulator27.2`.

**Done Criteria (T5):** Both `xcodebuild -scheme PaseoPronto -destination 'generic/platform=iOS Simulator' build` and `xcodebuild -scheme PaseoPronto -destination 'platform=macOS' build` succeed with zero Swift 6 concurrency warnings.

---

### T6 — iOS Live Activities, Dynamic Island, StandBy & Lock-Screen Intents (`agy`) *(Primary Surface)*

- **[NEW]** `apple/PaseoProntoWidgets/LiveActivity/ProntoLiveActivity.swift`
- **[MODIFY]** `apple/PaseoProntoApp/App/` (`#if os(iOS)` observes `Activity<ProntoActivityAttributes>.pushToStartTokenUpdates` & `pushTokenUpdates` and syncs to `POST /v1/devices`)
- **Lock Screen & StandBy Banner:** Host + project badge, status dot, native `Text(timerInterval:)` clock, context ring (active or >80%), pending command/diff summary, direct `Button(intent: DenyPermissionIntent(...))` / `Button(intent: ApprovePermissionIntent(...))`.
- **Stale / Offline Visual State (`context.isStale` or `phase == .offline`):** Smooth muted amber/gray treatment showing `Host unreachable • last seen <relative>` + `Retry` intent button (also driven automatically when the Cloudflare DO alarm fires!).
- **Offline Intent Feedback:** Displays inline `intentFeedback` banner inside the Live Activity if lock-screen Approve/Deny cannot reach the host.
- **Dynamic Island:** `minimal` (status glyph + pending badge), `compactLeading`/`compactTrailing` (project/agent mark + live timer or `Needs OK`), `expanded` (header + command/diff preview + full-width **Deny** / **Approve** buttons + `pronto://` deep link).

**Done Criteria (T6):** Clean build + iOS Simulator/Preview verification across `running`, `waitingPermission`, `failed`, `stale/offline`, and `intentFailedOffline`.

---

### T7 — Interactive iOS + macOS Widgets & macOS `MenuBarExtra` (`agy`) *(Primary Surface)*

- **[NEW]** `apple/PaseoProntoWidgets/Widgets/ProntoWidgets.swift` & `PaseoProntoWidgetsBundle.swift`
- **[NEW]** `apple/PaseoProntoApp/MacMenuBar/ProntoMenuBarView.swift` (`#if os(macOS)`)
- **`LaneSummaryWidget`** (iOS Small/Medium/Accessory + macOS Small/Medium): Better Paseo–style `Waiting · Running · Review` counts + explicit `Tailscale Off` / `Offline Snapshot • 3m ago` pill from cached store.
- **`PendingApprovalsWidget`** (Medium/Large): Top pending permissions with one-tap interactive `ApprovePermissionIntent` / `DenyPermissionIntent` buttons + `pronto://` deep links.
- **`ProntoAppShortcuts`** (`AppShortcutsProvider`): Siri / Action Button / Spotlight phrases (*"Check Paseo agents"*, *"Refresh Paseo hosts"*).
- **macOS `MenuBarExtra` & Actionable Notifications:** Always-accessible menu bar counter (`Waiting · Running` + offline badge) opening a fast triage popover with one-tap Allow/Deny, host status pills, and "Open Window" — plus macOS `UNUserNotificationCenter` Approve/Deny alerts.

**Done Criteria (T7):** Clean iOS & macOS builds; verified widgets (online + offline snapshots) and live macOS `MenuBarExtra` triage popover.

---

### T8 — Zero-Login Onboarding, Auto-Discovery & Disconnected-Host UI (`agy`)

- **[NEW]** `apple/PaseoProntoApp/Onboarding/` & `apple/PaseoProntoApp/Hosts/`
- Zero-login seed host screen: MagicDNS short name (`mac-mini`), full URL (`https://mac-mini.ts.net:6789`), Tailscale Service (`svc:paseo`), or QR scanner (`#if os(iOS)`).
- Tailscale VPN & Disconnected-Host guidance banner (`NWPathMonitor` state): clear non-blocking banner (*"mac-mini offline • viewing snapshot from 6m ago"* or *"Tailscale disconnected"*) with Retry / Open Tailscale action — never wipes visible cached tasks.
- Auto-discovered host fleet view (`GET /v1/hosts` + cached offline hosts) with per-host reachability badges (`Connected`, `Reconnecting…`, `Offline • 4m ago`, `Tailscale Off`), version, and lane counts.

**Done Criteria (T8):** Clean iOS & macOS builds + verification of zero-login seed pairing, multi-host discovery, and offline/Tailscale-off state banners.

---

### T9 — Spark-Inspired iPhone Duo & macOS Adaptive Shell + Lane Triage Feed (`agy`)

- **[NEW]** `apple/PaseoProntoApp/DuoLayout/` & `apple/PaseoProntoApp/Feed/`
- Continuous adaptive container across every Apple form factor (zero manual mode switches):
  - **iPhone Duo Closed (5.4" outer display) / standard iPhone:** Single-column swipeable lane feed (`Waiting`, `Running`, `Review`, `Done` tabs with counts) + compact Better Paseo cards (status, red failure tint, provider/model/thinking pill, live timer, context ring >80%, subtask counts, swipe & thumb-zone **Allow / Deny / Stop / Mark as read / Archive** + native haptics).
  - **iPhone Duo Fully Open (7.6" inner display) / iPad / macOS:** Automatic side-by-side `NavigationSplitView` (Host/Lane sidebar + Feed + Selected Task Details) with macOS keyboard shortcuts (`⌘R` refresh, `↑/↓` navigate tasks, `⌘1–4` switch lanes).
  - **iPhone Duo Partially Folded / Seated / Standing (`#if os(iOS)`):** Reads `.division` through `GeometryProxy.reservedRegions(kind:options:layoutDirectionBehavior:)`, with `.includeInactive` only when aligning grids. Use SwiftUI’s native split-view fold handling or `ArrangementView` with `.arrangementViewStyle(.split)` as a top-level alternative for the folded layout; do not nest it inside `NavigationSplitView`, a list, or a scroll view. Keep task selection shared across poses.
  - **Offline Mode Indicators:** Offline hosts remain browsable in lanes with subtle cached-timestamp badges and live-action buttons cleanly guarded with `"Host offline"` feedback.

**Done Criteria (T9):** Clean iOS & macOS builds + pose verification across iPhone, iPhone Duo (Closed / Open / Partially Folded / Seated), iPad, and macOS window resizing.

---

### T10 — Better Paseo–Inspired Unfolded Task Details (Online + Offline) & Quick Reply (`agy`)

- **[NEW]** `apple/PaseoProntoApp/TaskDetail/`
- Attention-first detail layout shown side-by-side when unfolded (iPhone Duo / iPad / macOS) and fully inspectable from `OfflineSnapshotStore` even when the host is offline:
  1. **Offline Snapshot Ribbon (when host disconnected):** `"Offline Snapshot • mac-mini last synced 6m ago — read-only until reconnected"` + Retry button.
  2. **Attention-First Top Block:** Pending permission with syntax-tinted diff/command inspector + **Allow / Deny** (or disabled with offline explanation), structured question prompt, red failure notice, or live running turn clock + context bar.
     Keep a compact session header above the detail: status and turn duration, task title, and only the model, effort, and context metrics the host actually sends. Use **Info** for properties/work/usage and **Messages** for the prompt, latest reply, and timeline, with copyable Markdown. Show the latest reply by default when nothing needs a decision; never invent a context limit or permission mode.
  3. **Properties & Git:** Project icon/color, workspace, Git branch pill (`+ahead` green / `-behind` orange + dirty dot), linked PR, Paseo labels, middle-truncated copyable path, parent link.
  4. **Latest Reply & Work:** Directly below the attention block, show the latest reply and `Edited N files +N −M`, with an expandable file list. Keep the **First prompt** and typed tool/plan/checklist timeline under disclosure. The open task adds information that isn't already in the lane row; it does not start with a summary grid.
  5. **Subtasks:** Live/cached child & subagent rows with status badges, model/context pills, and status counts.
  6. **Usage & Activity:** Context ring, input/cached/output token mix bar, total cost, last turn duration, and timestamps.
     Keep one app actions menu for **New Task**, **Search**, and **Hosts**. Search titles, project, model, and host from the cached fleet even offline; selecting a result opens its task inspector. Hosts opens fleet health and owns **Add Host**. New Task uses the selected host's live Paseo workspace/model catalog, requires explicit submission, and opens the returned task. Do not start tasks on a disconnected host or through the push Worker.
  7. **Quick Reply:** Text reply bar (`POST /v1/tasks/:id/action` with `reply`), placed with the permission controls in the lower pane of the folded split arrangement when seated or standing.

**Done Criteria (T10):** Clean iOS & macOS builds + verification of unfolded task inspection in both **live** and **disconnected/offline snapshot** modes.

---

### T11 — End-to-End Integration, Offline Fault Injection, macOS App & iOS Simulator QA (`agy` + `omp+gpt`)

1. **Automated Suite Gate (`omp+gpt`):**
   - `node --test contracts/verify-fixtures.test.mjs`
   - `cd packages/apns-worker && npm run typecheck && npm test` (including DO SQLite + Alarm tests)
   - `cd packages/paseo-pronto-bridge && npm run typecheck && npm test`
   - `cd apple/ProntoKit && swift test`
   - `xcodebuild -project apple/PaseoPronto.xcodeproj -scheme PaseoPronto -destination 'generic/platform=iOS Simulator' build`
   - `xcodebuild -project apple/PaseoPronto.xcodeproj -scheme PaseoPronto -destination 'platform=macOS' build`
   - Verify the Relay design on the merged build: one lane picker per layout, a single Add Host entry, quiet task rows with detail alongside on wider displays, and semantic primary, secondary, and destructive buttons. Check stable pending labels, Reduce Motion, contrast in light and dark, and native WidgetKit/Live Activity presentation without duplicating app chrome.
2. **Local Paseo + Tailscale Serve Smoke Test (`omp+gpt`):**
   - Install local plugin via `paseo plugin install /Users/panosjee/Sources/paseo-pronto/packages/paseo-pronto-bridge`, verify `paseo plugin ls` reports `running`.
   - Expose bridge with `tailscale serve --bg --https=6789 http://127.0.0.1:6789` and verify `/v1/health`, `/v1/hosts`, `/v1/feed`, `/v1/tasks/:id`, and `/v1/events`.
3. **macOS Live App + iOS/iPhone Duo Simulator & Offline Fault Injection QA (`agy`):**
   - Launch native macOS app + `MenuBarExtra` against the live local bridge (`http://127.0.0.1:6789` or Tailscale URL).
   - Verify iPhone, iPhone Duo (Closed / Open / Partially Folded / Seated), and iPad layouts (zero crease overlap).
   - **Offline Fault Injection:** Stop the local bridge mid-turn; confirm:
     1. Feed and unfolded `TaskDetail` (First prompt, Last reply, work summary, Git/PR, subtasks) stay fully browsable from the local offline store with `"Offline Snapshot • last synced ..."` badge.
     2. Tapping Approve/Deny while offline immediately surfaces `"Host unreachable — check Tailscale or wake <host>"` (never hangs).
     3. Live Activity transitions to stale/offline visual state (and DO alarm test verifies automatic cloud-driven stale push when a host stops heartbeating).
     4. Restarting the bridge automatically recovers SSE streaming and clears the offline banner.
4. **Physical Device APNs Push-to-Start (Later, Once User Has Apple Dev ID):**
   - Fill `apple/LocalSigning.xcconfig` with Team ID + custom Bundle ID, deploy `packages/apns-worker` with Wrangler secrets (`APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_AUTH_KEY_P8`), and verify locked-screen Push-to-Start + Approve.

> **T11 Status Note (`[ ]` intentionally retained):** Verified on the final Relay + inline-agent-output codebase: `contracts/verify-fixtures.test.mjs` (18/18), `packages/paseo-pronto-bridge` typecheck + tests (45/45), `packages/apns-worker` types + typecheck + SQLite DO alarm tests (10/10), `apple/ProntoKit` `swift test` (43/43), zero-warning iOS Simulator + macOS `xcodebuild` builds, isolated macOS app binary launch check, read-only `smoke-bridge.mjs http://127.0.0.1:6789` (`PASS`), and CoreSimulator visual captures on standard iPhone (Light/Dark, Reduce Motion, Actions menu, Fleet sheet, Offline Snapshot & SSE Recovery), `iPhone Duo` Closed cover (`--display=primary`), and wide `iPad Pro 13-inch (M5)` 3-column / 2-column executive views (`.build/ui-proof/relay-final/`). Remaining open gates outside this session: unlocked macOS desktop / `MenuBarExtra` / `Device Hub` Open & Folded hinge captures (`CGSSessionScreenIsLocked == 1` blocked WindowServer capture), tailnet Serve consent (`https://login.tailscale.com/f/serve?node=nczPyM8SAt11CNTRL`), signed physical-device APNs, signed macOS App Group widget sharing, and SpringBoard-hosted Live Activity cards. See `WALKTHROUGH.md`.

---

## Standalone Follow-Up Tasks (Post-v1)

Each item below is an independent, self-contained task that can be picked up in any order.

### T12 — Remote APNs Rich Master-Session Telemetry & Subagent Filtering (`packages/paseo-pronto-bridge`, `packages/apns-worker`, `contracts`) — `[Done]`
- **Scope:** Parity between remote APNs push notifications/Live Activities and the local SSE `ProntoLocalActivities` telemetry (`model`, `branch`, `planCompleted`/`planTotal`/`planLabel`, `linesAdded`/`linesRemoved`, `activeSubtasks`) plus skipping `isSubagentReadOnly` subagents in `packages/paseo-pronto-bridge/server/push-dispatcher.ts` and forwarding those zero-PII fields through `PushHostEvent` → `UserPushCoordinator` → APNs payload in `packages/apns-worker/src/contracts.ts` and `coordinator.ts`.
- **Verified:** `contracts/verify-fixtures.test.mjs` **22/22 passed**, `packages/paseo-pronto-bridge` **49/49 passed**, `packages/apns-worker` **11/11 passed**, `apple/ProntoKit` **49/49 passed**, zero-warning `iOS`, `iOS Simulator`, and `macOS` builds.

### T13 — Enable Private Tailscale HTTPS Serve on Dev Host — `[Done]`
- **Scope:** Tailscale Serve consent enabled (`CertDomains: ['my-macbook-air.tailda1722.ts.net']`), started `tailscale serve --bg --https=6789 http://127.0.0.1:6789` (tailnet-only proxy, zero Funnel), and verified `https://my-macbook-air.tailda1722.ts.net:6789/v1/health` returns `200 OK` (`paseoVersion: "0.19.2"`). Restrict tailnet ACL grants to your intended client devices.

### T14 — Physical iPhone Sideload & Live Lock Screen Dogfood (Free Apple ID / Personal Team)
- **Scope:** Create gitignored `apple/LocalSigning.xcconfig` with Option A (`DEVELOPMENT_TEAM` + unique `PRONTO_BUNDLE_PREFIX`), plug iPhone into Mac and run the `PaseoPronto` scheme, trust the Personal Team certificate in **iOS Settings → General → VPN & Device Management**, pair `https://<mac>.<tailnet>.ts.net:6789`, and verify Live Activities on Lock Screen & Dynamic Island, one-tap `LiveActivityIntent` **Approve / Deny** via the local Application Support fallback, `Steer ↗`, and offline recovery.
- **Prerequisites:** Physical USB/Xcode deploy from Mac; `iphoneos` already defaults to Personal Team entitlements (`PersonalTeam.entitlements`). Subject to Apple's 7-day free-account re-signing limit; Home Screen widgets require paid App Groups (`T17`).

### T15 — Unlocked macOS Desktop, MenuBarExtra, & Unfolded Duo / Simulator Cover Sheet Verification
- **Scope:** On an unlocked Mac session (`CGDisplayIsAsleep == false`), verify live macOS window + `MenuBarExtra`, Device Hub Unfolded Duo Landscape/Portrait bottom-right `+` & upper-right `[↻ | ···]` rail, and Simulator `⌘L` live Lock Screen Cover Sheet + interactive Lock Screen `Approve`/`Deny` tap.
- **Prerequisites:** Unlocked macOS GUI session; no Apple Developer Program account required.

### T16 — Ambient UX Ergonomics Tuning (StandBy, Apple Watch Smart Stack, Multi-Session Priority)
- **Scope:** Dogfood and tune StandBy bedside presentation (`surface == .standBy`), Apple Watch Smart Stack Live Activity cards (`.supplementalActivityFamilies([.medium])`), multi-session Live Activity priority when >2 master sessions run simultaneously, and quick steering comment presets.
- **Prerequisites:** Code + live dogfooding (`T14`/`T15`).

### T17 — Optional Paid Apple Developer Program Upgrade (APNs Push-to-Start, App Groups, TestFlight)
- **Scope:** Switch `apple/LocalSigning.xcconfig` to Option B (`Signed.entitlements`, `REGISTER_APP_GROUPS = YES`, `PRONTO_APNS_SANDBOX` or `PRONTO_APNS_PRODUCTION`), deploy `packages/apns-worker` with Wrangler secrets (`APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_AUTH_KEY_P8`), configure `apnsWorkerUrl` and `userPushSecret` in `paseo-pronto-bridge`, verify background APNs Push-to-Start + Durable Object alarm offline pushes while the app is killed, confirm Home Screen widget shared App Group caching, and archive for TestFlight.
- **Prerequisites:** Enrolled paid Apple Developer Program membership ($99/yr) + Cloudflare Workers account.
