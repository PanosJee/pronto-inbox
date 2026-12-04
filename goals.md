# Paseo Pronto — Goals & Architecture

**Paseo Pronto** is an independent, 100% native Apple multiplatform client (Swift 6 / SwiftUI for **iOS 27.1+ / iPadOS / iPhone Duo / macOS 27.1+**) for Paseo, prioritizing **iOS-native system surfaces** (Live Activities, Dynamic Island, Widgets, Lock-Screen Intents), **full offline inspection when hosts drop**, and **zero-login Tailscale privacy** over a traditional in-app inbox.

## Core Goals

1. **iOS-Native System Surfaces First (More Important Than In-App Inbox)**
   - **Live Activities & Dynamic Island (`ActivityKit`, iOS):** First-class Lock Screen, StandBy, and Dynamic Island (minimal, compact, and expanded) experiences with **Push-to-Start** when the app is closed.
   - **Optimized Lifecycle & Relevance:** Uses APNs `stale-date`, `relevance-score`, `dismissal-date`, and per-user Cloudflare Durable Object alarms so active agents and pending approvals stay fresh, transition to offline/stale if a host sleeps mid-turn, and dismiss cleanly when resolved.
   - **Lock-Screen Interactive Approvals (`AppIntents`):** `LiveActivityIntent` **Approve** / **Deny** buttons directly on the Lock Screen, Dynamic Island expanded view, and Widgets—plus `AppShortcuts` / Siri and Apple Watch mirroring—so most triage never requires opening the app.
   - **Home, Lock Screen & Desktop Widgets (`WidgetKit`):** Glanceable active host/agent counts, pending approval queue, and one-tap interactive widget actions backed by App Group shared state across iOS, iPadOS, and macOS.
   - **Native macOS Companion:** Full multiplatform SwiftUI app + `MenuBarExtra` live triage status + native actionable notifications + desktop `WidgetKit` widgets for fast daily use and local development without requiring an Apple Developer ID.

2. **Resilient Disconnected-Host Handling, Full Offline Inspection & Surface Feedback**
   - **Explicit Reachability States:** Tracks per-host and network state (`connected`, `reconnecting`, `offline`, `tailscale-off`) using `NWPathMonitor`, SSE heartbeats, and bounded exponential backoff.
   - **Full Offline Snapshot Persistence:** Persists fleet hosts, lane feeds, and **full per-task details** (First prompt, Last reply, folded work summary, recent timeline, Git/PR metadata, subtasks, usage, and pending permissions) locally so when a host sleeps or drops off Tailscale, you can still browse and inspect exactly what was happening (`Offline Snapshot • last synced Xm ago`).
   - **Honest Feedback Across Every Surface:**
     - **Live Activities:** Automatically transition to a stale/offline visual state (`Host unreachable • last seen 2m ago`) via DO alarm pushes / `stale-date` instead of showing frozen progress.
     - **Widgets & In-App:** Render App Group cached snapshots with clear offline/Tailscale-off badges and last-updated timestamps (never blank screens or endless spinners).
     - **Lock-Screen Intents:** If a `LiveActivityIntent` cannot reach the host, immediately surface an actionable error state (`Host offline — open app or check Tailscale`) rather than failing silently.

3. **Pure SwiftUI & iPhone Duo–First Adaptive UX (Inspired by Spark on iPhone Duo & Better Paseo)**
   - Built in pure Swift & SwiftUI (`ActivityKit`, `WidgetKit`, `AppIntents`, `Network`, `SFSpeechRecognizer`) for instant cold-start, native haptics, and voice input.
   - **Same Content & Actions in Every Pose — Only Layout Adapts (Zero Manual Settings):**
     - **Closed (iPhone Duo 5.4" outer display / standard iPhone):** Streamlined single-lane triage feed behind lane tabs with counts (`Waiting`, `Running`, `To Review`, `Done`), showing compact task cards (status, title, provider/model/thinking pill, live timer, context ring when >80%, and thumb-zone **Allow / Deny / Stop / Mark as read** actions).
     - **Fully Open (iPhone Duo 7.6" inner display / iPad / Stage Manager):** Automatic side-by-side layout via `NavigationSplitView` — state lanes & host/agent list on one side, full **Better Paseo–inspired Task Details** + live timeline & diff/command approval inspector on the other, eliminating back-and-forth screen switching.
     - **Partially Folded (Book Pose):** Interactive controls (**Allow / Deny**, prompt composer, diffs, sheets, and alerts) stay completely clear of the center **folding region** using iOS 27.1+ `ArrangementView` and `GeometryProxy.reservedRegions(kind: .division)` (with even-column grids aligned to the crease so layouts never jump).
     - **Seated / Standing (Propped on Desk):** Acts as an ambient desktop companion — live agent transcript/diff & task telemetry on the primary pane and quick approval controls + voice/text reply composer on the secondary pane via `ArrangementView(.split)`.

## Per-Agent Task Data & Progressive Disclosure (Inspired by `RoundRedDot/better-paseo`)

Organize agents across hosts into **state-based lanes** (`Waiting` oldest-first, `Running` longest-first, `To Review` unread/failed, `Done` / `Archived`) and progressively reveal richer task telemetry as screen real estate grows:

- **System Surfaces (Live Activity / Dynamic Island / Widgets):**
  - Lane counts (`Waiting · Running · Review`), active task status mark + title + project/workspace, live turn timer (`Text(timerInterval:)`), context usage ring, plan/step progress capsule, and pending permission summary with direct **Approve / Deny**.
- **Closed / Compact Card (Outer Display / Standard iPhone):**
  - Status mark (red tint on failure), title, provider mark + model + thinking level pill, live timer/elapsed duration, subtask status counts, context ring (>80%), and primary actions (`Allow / Deny`, `Stop`, `Mark as read`, `Archive`).
- **Unfolded / Expanded Task Details (Inner Duo Display / iPad):**
  - **Attention-First Top Block:** Pending permission with full diff/command preview, structured question prompt, failure error notice, or live running turn clock + token/context bar.
  - **Properties & Git Context:** Project icon & name, workspace name/kind, Git branch (`+ahead` / `-behind` + dirty indicator), linked PR, Paseo labels (with label colors), workspace directory path, and parent task link.
  - **Work Summary & Timeline:** Folded work summary (`N steps · M tool calls`, `Edited N files +N −M`), **First prompt** & **Last reply** (collapsible Markdown), and compact typed tool/plan/checklist rows.
  - **Subtasks:** Child & subagent rows with per-status badges, model/context pills, and rollup counts.
  - **Usage & Activity:** Context utilization ring, input/cached/output token mix, total cost, last turn duration, and timestamps (created, last message, waiting since, last error).

## Architecture (Minimum-Complexity Stack)

- **Network & Zero-Login Auth — Tailscale Always:**
  - Every dev host exposes the bridge via `tailscale serve --bg --https=6789 http://127.0.0.1:6789` (`https://<host>.<tailnet>.ts.net:6789`), keeping `:443` free and providing valid Let's Encrypt TLS out of the box.
  - **No accounts, no logins, no cloud auth:** relies on the system Tailscale app (iOS/macOS); WireGuard authenticates every peer at the network layer and `tailscale serve` injects `Tailscale-User-Login` / `Tailscale-User-Name` identity headers locally.
  - Zero Relay / Noise NK handshake in Swift, and direct background reachability from `AppIntent`s and `WidgetKit`.
- **Automatic Host & Instance Discovery:**
  - Connect once to any seed host (via MagicDNS short name, QR code, or a Tailscale Service like `svc:paseo`).
  - The host bridge queries local `tailscaled` (`tailscale status --json`), probes online tailnet peers on `:6789/v1/health` for Paseo bridge instances, and returns the full fleet—new Paseo hosts on the tailnet appear automatically with zero Tailscale API keys.
- **Host Bridge — Thin Paseo Plugin / Sidecar:**
  - Runs on the daemon host (using `@getpaseo/plugin` against `localhost:6767`) and exposes a minimal REST + SSE API on `127.0.0.1:6789`:
    - `GET /v1/health` — host identity, Paseo version, and liveness
    - `GET /v1/hosts` — tailnet-discovered hosts and running Paseo instances
    - `GET /v1/feed` — lane-grouped task summaries (`waiting`, `running`, `review`, `done`) + pending permissions & lane counts
    - `GET /v1/tasks/:id` — full unfolded task payload (properties, Git branch/PR, usage/tokens/cost, subtasks, folded work summary, first prompt, last reply, live timeline)
    - `GET /v1/events` — SSE stream for live foreground updates + 15s heartbeats
    - `POST /v1/permissions/:id/respond` — stateless `allow` / `deny` / `answer`
    - `POST /v1/tasks/:id/action` — task triage actions (`stop`, `mark_read`, `keep_unread`, `archive`, `unarchive`, `reply`)
    - `POST /v1/devices` — registers APNs device + Live Activity push tokens
  - Forwards `permission_request`, `turn_started`, `turn_finished`, `agent_error`, and active-turn heartbeats to the user's Cloudflare Durable Object.
- **Cloud Push — Cloudflare Worker + Per-User Durable Object (`UserPushCoordinator`):**
  - **One SQLite-backed Durable Object per user** (`getByName(opaqueUserKey)` derived from a per-user/tailnet shared secret hash — zero login, zero PII, zero global DB).
  - Holds the Apple `.p8` APNs Auth Key in Worker secrets and mints/caches `ES256` JWTs via WebCrypto.
  - Coordinates APNs device & Live Activity tokens across all of a user's dev hosts (single-writer deduplication, `apns-collapse-id`, automatic `410`/`BadDeviceToken` pruning across hosts).
  - Uses **Durable Object Alarms** (`ctx.storage.setAlarm`) to watch active host heartbeats and automatically push an `offline`/stale Live Activity update if a host goes to sleep mid-turn.
  - Stores **only** push tokens, opaque host IDs, and minimal Live Activity state—never source code, diffs, prompts, or conversation transcripts.

## Phased Milestones

- **Phase 1 — Host Bridge + Cloudflare Per-User DO Push Worker**
  - Minimal server-only Paseo bridge plugin (`health`, `hosts`, `feed`, `tasks/:id`, `events`, `respond`, `action`, `devices`) behind `tailscale serve --bg --https=6789 http://127.0.0.1:6789` with `tailscale status --json` peer discovery.
  - Cloudflare Worker + SQLite-backed per-user `UserPushCoordinator` Durable Object with RPC methods, ES256 APNs dispatch (`alert` + `liveactivity`), token pruning, and stale-host alarms.
- **Phase 2 — Multiplatform SwiftUI Core (iOS 27.1+ / iPhone Duo / macOS 27.1+) + Full Offline Inspection**
  - App Group shared snapshot store + persistent per-task offline cache (`TaskDetail` + feed + hosts) so disconnected hosts remain inspectable (`Offline Snapshot • last synced Xm ago`).
  - `NWPathMonitor` reachability (`connected` / `reconnecting` / `offline` / `tailscale-off`), zero-login seed setup, and automatic tailnet host discovery.
  - Pose-adaptive `NavigationSplitView` + iOS 27.1+ `ArrangementView` / `.division` folding-region layout (closed outer feed, open side-by-side triage + live conversation, seated/standing desk monitor) + native macOS window & `MenuBarExtra`.
- **Phase 3 — iOS & macOS Native System Surfaces (Primary Experience)**
  - `WidgetExtension` target with Home/Lock Screen/Desktop widgets and StandBy support.
  - `ActivityKit` Live Activity + Dynamic Island (minimal/compact/expanded) + Push-to-Start registration + DO-driven `stale-date`/`relevance-score`/`dismissal-date` lifecycle tuning.
  - `ApprovePermissionIntent` / `DenyPermissionIntent` (`LiveActivityIntent`) with explicit offline/unreachable feedback + `AppShortcuts`.
