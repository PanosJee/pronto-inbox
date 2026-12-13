<p align="center">
  <img src="brand/relay-icon.png" alt="Pronto icon" width="96" />
</p>

<h1 align="center">Pronto</h1>

<p align="center">
  <strong>Ambient computing for autonomous coding agents — deeply integrated into iOS, iPadOS, and macOS.</strong>
</p>

<p align="center">
  <a href="#why-ambient-computing">Why</a> ·
  <a href="#dynamic-island--live-activities">Dynamic Island & Live Activities</a> ·
  <a href="#live-widgets">Live Widgets</a> ·
  <a href="#architecture">Architecture</a> ·
  <a href="#deep-ios-integration">Deep iOS Integration</a> ·
  <a href="#quick-start">Quick Start</a>
</p>

---

**Pronto** (`pronto-inbox`) is a native Swift 6 / SwiftUI client for [Paseo](https://paseo.sh) and standalone Tern/omp agent hosts, built to explore **ambient computing** and **deep Apple platform integration**. Instead of trapping autonomous agent workflows inside a chat window you have to remember to check, Pronto projects agent state directly onto the iOS system surfaces you already glance at—**Dynamic Island**, **Lock Screen Live Activities**, **StandBy**, **Home & Lock Screen Widgets**, **Siri / App Shortcuts**, **Actionable Notifications**, and the **macOS Menu Bar**.

When an agent runs across your workstations, you see live progress in the periphery. When it needs a human decision—a shell command, a workspace diff, or a structured confirmation—you can inspect and **Approve**, **Deny**, or **Stop** right from the Lock Screen or Home Screen without unlocking into an inbox.

---

## Why Ambient Computing

Coding agents invert the traditional app loop:

1. **Work happens asynchronously on remote machines** while you step away from your desk. Polling a terminal or opening a full mobile app every two minutes breaks focus.
2. **Most interactions are micro-decisions, not conversations.** Approving a file edit, answering a binary confirmation, checking whether a subagent is still making progress, or noticing that a laptop went to sleep mid-turn should take **one glance and one tap**.
3. **System surfaces must tell the truth when hosts disappear.** If your workstation sleeps or drops off your tailnet, a frozen progress bar is worse than useless. Every surface—Dynamic Island, Lock Screen platters, Home Screen widgets, and cached task views—explicitly transitions to an honest **Offline / Stale** state while preserving full on-device snapshots for inspection.

Pronto is designed around one rule: **Apple system surfaces are the primary UI; the in-app inbox is the drill-down inspector.**

---

## Dynamic Island & Live Activities

Pronto uses `ActivityKit` (`NSSupportsLiveActivities`, Push-to-Start, `stale-date`, `relevance-score`, `dismissal-date`, and `.supplementalActivityFamilies([.medium])` for Apple Watch Smart Stack) to follow master agent sessions while suppressing noisy read-only subagent chatter—folding active subagent counts into the main session's telemetry strip.

### Dynamic Island (SpringBoard Live Captures)

| Active & Waiting Input | Stale / Host Unreachable (Automatic Transition) |
| :---: | :---: |
| <img src="docs/screenshots/dynamic-island-active.png" alt="Dynamic Island active running and waiting input pills" width="460" /> | <img src="docs/screenshots/dynamic-island-stale.png" alt="Dynamic Island automatic stale and offline transition" width="460" /> |
| *Running session (`play` minimal pill) alongside a waiting input badge (`Relay mark` + amber prompt indicator).* | *Automatic transition to `network.slash` via `stale-date` and Durable Object alarms when the host stops heartbeating.* |

### Lock Screen Live Activity Platters

Each Live Activity platter adapts to the current turn phase—live turn timer (`Text(timerInterval:)`), context utilization ring, diff line counters (`+N -M`), segmented plan step track, active subagent count, and zero-open `LiveActivityIntent` action buttons (**Approve / Deny**):

| Dark Appearance | Light Appearance |
| :---: | :---: |
| <img src="docs/screenshots/live-activity-lockscreen-dark.png" alt="Lock Screen Live Activities in Dark Mode" width="320" /> | <img src="docs/screenshots/live-activity-lockscreen-light.png" alt="Lock Screen Live Activities in Light Mode" width="320" /> |

---

## Live Widgets

Home Screen, Lock Screen (`accessoryInline`, `accessoryCircular`, `accessoryRectangular`), and macOS Desktop widgets (`WidgetKit`) read from shared App Group storage (`group.app.pronto.client`) or Keychain access-group snapshots (`WidgetKeychainSnapshotStore` on free Personal Team builds), updating only when fleet counts, pending approvals, or host reachability change.

| Live Interactive Widgets (`Pending Approvals` + `Fleet`) | Offline Snapshot Mode (Honest Disconnected Feedback) |
| :---: | :---: |
| <img src="docs/screenshots/widgets-home-live.png" alt="iOS Home Screen Pending Approvals and Fleet Status widgets" width="320" /> | <img src="docs/screenshots/widgets-home-offline.png" alt="iOS Home Screen widgets in offline snapshot mode" width="320" /> |
| *Tap **Approve (`✓`)** or **Deny (`✕`)** directly on the Home Screen via `ApprovePermissionIntent` / `DenyPermissionIntent`.* | *When hosts sleep or Tailscale is off, widgets surface cached counts with an explicit `Offline snapshot` timestamp.* |

---

## Adaptive App, iPhone Duo & macOS Companion

When deeper inspection is needed, the same state flows into a multiplatform SwiftUI app spanning **iPhone (Liquid Glass `.bottomBar`)**, **iPhone Duo** (folded one-task swipe triage vs. unfolded split inspector with `.division` folding-region awareness), **iPad**, and **macOS (`MenuBarExtra`)**:

| iPhone Liquid Glass Inbox | iPhone Duo Folded Swipe Triage | Offline Snapshot Inspector |
| :---: | :---: | :---: |
| <img src="docs/screenshots/ios-inbox-liquid-glass.png" alt="iPhone Inbox with Liquid Glass bottom bar" width="260" /> | <img src="docs/screenshots/duo-folded-triage.png" alt="iPhone Duo folded one-task swipe triage" width="260" /> | <img src="docs/screenshots/ios-offline-snapshot.png" alt="Full offline task inspection when host is unreachable" width="260" /> |

| iPhone Duo Unfolded Split View | macOS `MenuBarExtra` Triage |
| :---: | :---: |
| <img src="docs/screenshots/duo-unfolded-split.png" alt="iPhone Duo unfolded side-by-side split view" width="480" /> | <img src="docs/screenshots/macos-menubar-triage.png" alt="macOS MenuBarExtra live triage popover" width="300" /> |

---

## Architecture

Pronto is built with a **minimum-complexity, zero-login, privacy-first** three-part stack with **zero third-party runtime dependencies** on Apple or Cloudflare:

```mermaid
flowchart LR
    subgraph DevHost["Workstation(s) — macOS / Linux"]
        Daemon["Paseo Daemon / Tern<br/>(localhost:6767 / standalone)"]
        Bridge["paseo-pronto-bridge<br/>(127.0.0.1:6789)"]
        Tailscaled["tailscaled<br/>(tailscale status --json)"]
        TSServe["Tailscale Serve<br/>(--https=6789 + Identity Headers)"]
        Daemon <--> Bridge
        Tailscaled --> Bridge
        Bridge <--> TSServe
    end

    subgraph Cloud["Cloudflare Edge — Zero-PII Push Coordinator"]
        Worker["apns-worker<br/>(Bearer Secret -> SHA-256 userKey)"]
        DO["UserPushCoordinator DO<br/>(SQLite + Alarms + WebCrypto ES256)"]
        APNs["Apple APNs<br/>(api.push.apple.com)"]
        Worker -->|"RPC: getByName(userKey)"| DO
        DO -->|"alert + liveactivity + stale alarm"| APNs
    end

    subgraph Apple["Apple Devices — iOS / iPadOS / iPhone Duo / macOS"]
        VPN["System Tailscale VPN"]
        Surfaces["Dynamic Island · Lock Screen · StandBy<br/>Widgets · Watch · macOS MenuBarExtra"]
        Intents["LiveActivityIntent & AppShortcuts"]
        App["Pronto SwiftUI App"]
        Store["App Group / Keychain + Offline TaskDetail Store"]
        APNs --> Surfaces
        Surfaces --> Intents
        Intents --> VPN
        App --> VPN
        App <--> Store
        Surfaces <--> Store
        Intents <--> Store
    end

    Bridge -->|"Opaque lifecycle + 60s active heartbeat"| Worker
    VPN <-->|"WireGuard + TLS (REST + SSE)"| TSServe
```

### 1. Host Bridge (`packages/paseo-pronto-bridge`)
- A thin bridge running either as a Paseo plugin (`@getpaseo/plugin >= 0.21.3`) or standalone Tern/omp sidecar (`npm run start:tern`), bound exclusively to IPv4 loopback (`127.0.0.1:6789`) and exposed privately over **Tailscale Serve** (`tailscale serve --bg --https=6789 http://127.0.0.1:6789`)—never Funnel.
- **Zero-config peer discovery:** queries `tailscale status --json` and probes online peers on `:6789/v1/health` so pairing one seed host automatically reveals all other Paseo/Tern workstations on your tailnet.
- **State projection & media:** groups agents into `waiting`, `running`, `review`, and `done` lanes, folds tool calls/diffs into concise summaries, extracts verified agent-produced screenshots (`GET /v1/tasks/:id/media/:mediaId`), streams live SSE updates (`/v1/events`), and sends opaque push events every 60s only while visible master turns are active.

### 2. Zero-PII Cloud Push (`packages/apns-worker`)
- A Cloudflare Worker backed by **one SQLite-backed Durable Object per user** (`UserPushCoordinator`, deterministically addressed by `SHA-256(userSecret)`—no accounts, no email, no global database).
- Mints and caches APNs `ES256` JWTs using native **WebCrypto (`SubtleCrypto`)** with zero third-party runtime dependencies.
- Coordinates APNs alert, Push-to-Start, and per-activity push tokens across all of a user's hosts, deduplicates with `apns-collapse-id`, and automatically prunes `410` / `BadDeviceToken` tokens.
- Uses **Durable Object Alarms (`ctx.storage.setAlarm`)** to monitor active turn heartbeats—if a host sleeps or drops offline mid-turn, the DO automatically pushes a stale/offline Live Activity update to the Lock Screen.
- **Strict privacy boundary:** the Worker and APNs **never** receive prompts, replies, diffs, code, repo names, paths, or error messages—only opaque IDs, push tokens, and minimal Live Activity state (`phase`, `model`, `branch`, `planCompleted`/`planTotal`, `linesAdded`/`linesRemoved`, `activeSubtasks`).

### 3. Multiplatform Native Core (`apple/`)
- **`ProntoKit` (`apple/ProntoKit`)**: Pure Swift 6.4 package (`ProntoModels`, `ProntoClient`, `ProntoState`, `ProntoIntents`) using only Apple system frameworks (`Foundation`, `Network`, `Security`, `AppIntents`, `WidgetKit`, `ActivityKit`).
- **Full Offline Inspection (`OfflineSnapshotStore` & `WidgetKeychainSnapshotStore`)**: Persists fleet summaries and full per-task `TaskDetail` payloads (`First prompt`, `Latest output`, diffs, subtasks, usage, pending permissions) locally, plus Keychain-backed widget sharing on free Personal Team iOS builds without App Groups.
- **Explicit Reachability State Machine (`ReachabilityMonitor` + `FleetSync`)**: Tracks `connected`, `reconnecting`, `offline`, and `tailscaleOff` per host using `NWPathMonitor`, SSE heartbeats, and bounded exponential backoff.
- **Zero-Open Execution (`IntentExecutor`)**: Lock Screen and Widget intents (`ApprovePermissionIntent`, `DenyPermissionIntent`, `StopTaskIntent`, `RefreshFleetIntent`) verify live host identity and immediately surface actionable feedback (`Host unreachable — check Tailscale or wake <host>`) when offline rather than silently failing or queuing blind mutations.

---

## Deep iOS Integration

| Apple Framework / Capability | Role in Pronto | Primary Implementation |
| --- | --- | --- |
| **`ActivityKit`** | Live Activities, Dynamic Island (`compact`, `minimal`, `expanded`), StandBy, Apple Watch Smart Stack (`.supplementalActivityFamilies([.medium])`), Push-to-Start & per-activity push tokens, local SSE fallback (`ProntoLocalActivities`) | [`ProntoLiveActivity.swift`](apple/ProntoWidgets/LiveActivity/ProntoLiveActivity.swift), [`ProntoActivityDetail.swift`](apple/ProntoWidgets/LiveActivity/ProntoActivityDetail.swift), [`ProntoPushRegistration.swift`](apple/ProntoApp/App/ProntoPushRegistration.swift) |
| **`WidgetKit`** | `ProntoFleetStatusWidget` (`systemSmall`, `systemMedium`, `accessoryInline`, `accessoryCircular`, `accessoryRectangular`) & interactive `PendingApprovalsWidget` (`systemMedium`, `systemLarge`) | [`ProntoFleetStatusWidget.swift`](apple/ProntoWidgets/Widgets/ProntoFleetStatusWidget.swift), [`PendingApprovalsWidget.swift`](apple/ProntoWidgets/Widgets/PendingApprovalsWidget.swift), [`ProntoWidgetUpdates.swift`](apple/ProntoApp/AppShortcuts/ProntoWidgetUpdates.swift) |
| **`AppIntents` & Siri** | `LiveActivityIntent` **Approve / Deny / Stop / Refresh** with `.requiresLocalDeviceAuthentication`, plus `AppShortcutsProvider` (`Check Paseo Agents`, `Refresh Paseo Hosts`) | [`ProntoIntents.swift`](apple/ProntoKit/Sources/ProntoIntents/ProntoIntents.swift), [`IntentExecutor.swift`](apple/ProntoKit/Sources/ProntoIntents/IntentExecutor.swift), [`ProntoAppShortcuts.swift`](apple/ProntoApp/AppShortcuts/ProntoAppShortcuts.swift) |
| **`SwiftUI` Adaptive & iPhone Duo** | Liquid Glass `.bottomBar`, `NavigationSplitView`, iOS 27.1+ `ArrangementView` & `.division` folding-region avoidance, one-task folded swipe deck | [`ProntoAdaptiveShell.swift`](apple/ProntoApp/DuoLayout/ProntoAdaptiveShell.swift), [`ProntoFoldedTriageView.swift`](apple/ProntoApp/DuoLayout/ProntoFoldedTriageView.swift), [`ProntoLaneFeedView.swift`](apple/ProntoApp/Feed/ProntoLaneFeedView.swift) |
| **`Network`, `Security` & `Observation`** | Per-host reachability state machine (`NWPathMonitor` + SSE heartbeats), Keychain widget snapshot store, fine-grained `@Observable` timeline invalidation | [`ReachabilityMonitor.swift`](apple/ProntoKit/Sources/ProntoState/ReachabilityMonitor.swift), [`WidgetKeychainSnapshotStore.swift`](apple/ProntoKit/Sources/ProntoState/WidgetKeychainSnapshotStore.swift), [`OfflineSnapshotStore.swift`](apple/ProntoKit/Sources/ProntoState/OfflineSnapshotStore.swift) |
| **`UserNotifications`** | Zero-PII actionable notifications with binary **Yes / No** vs. **Answer in Pronto** classification across iOS and macOS | [`ProntoPermissionNotificationCatalog.swift`](apple/ProntoApp/App/ProntoPermissionNotificationCatalog.swift), [`ProntoNotificationDelegate.swift`](apple/ProntoApp/App/ProntoNotificationDelegate.swift) |
| **macOS Companion** | Native multiplatform window + `MenuBarExtra` live triage popover + macOS desktop widgets | [`ProntoApp.swift`](apple/ProntoApp/App/ProntoApp.swift), [`ProntoMenuBarView.swift`](apple/ProntoApp/MacMenuBar/ProntoMenuBarView.swift) |

---

## Repository Structure

```text
.
├── apple/
│   ├── Config.xcconfig              # Centralized bundle IDs, Swift 6.4 strict concurrency, Personal Team & Signed modes
│   ├── Pronto.xcodeproj             # Multiplatform iOS + macOS app & WidgetKit/ActivityKit extension targets
│   ├── ProntoKit/                   # Core SwiftPM package (ProntoModels, ProntoClient, ProntoState, ProntoIntents)
│   ├── ProntoBrand/                 # Relay design system, colorsets, typography, and identity assets
│   ├── ProntoApp/                   # Multiplatform SwiftUI app (Onboarding, Inbox, DuoLayout, TaskDetail, MacMenuBar)
│   └── ProntoWidgets/               # WidgetKit widgets + ActivityKit Live Activity / Dynamic Island extension
├── packages/
│   ├── paseo-pronto-bridge/         # Paseo plugin & standalone Tern bridge (REST, SSE, media, git diffStat, Tailscale discovery)
│   └── apns-worker/                 # Cloudflare Worker + SQLite UserPushCoordinator DO + WebCrypto ES256 APNs
├── contracts/
│   ├── pronto-api-v1.schema.json    # Shared JSON Schema for REST, SSE, disk cache, and APNs payloads
│   ├── fixtures/                    # Deterministic contract fixtures
│   └── verify-fixtures.test.mjs     # Zero-dependency schema & fixture test suite
├── scripts/
│   ├── serve-qa-fixtures.mjs        # Local deterministic loopback bridge for UI/Simulator testing
│   ├── smoke-bridge.mjs             # Read-only end-to-end health, feed, task detail & SSE smoke test
│   └── upload-testflight.sh         # Release archive & App Store Connect / TestFlight upload script
├── brand/                           # Relay identity sheet and vector/raster app icons
├── docs/screenshots/                # Verified Simulator & macOS captures
├── goals.md                         # Product & ambient computing design principles
├── PLAN.md                          # Architectural decisions & implementation board
├── WALKTHROUGH.md                   # Detailed feature walkthrough & verification notes
└── LICENSE                          # MIT License
```

---

## Quick Start

### 1. Try the Apple App Immediately (No Paseo or Apple Developer Account Required)

1. Start the deterministic loopback fixture server from the repo root:
   ```sh
   node scripts/serve-qa-fixtures.mjs 16789
   ```
2. Open `apple/Pronto.xcodeproj` in Xcode, select the **`Pronto`** scheme, and run on **My Mac** or an **iOS Simulator**.
3. On onboarding, enter `http://127.0.0.1:16789` (or open `pronto://onboarding?seed=http%3A%2F%2F127.0.0.1%3A16789`) and tap **Verify & Connect**.

> **Sideload on a physical iPhone with a free Apple ID:** Create a gitignored `apple/LocalSigning.xcconfig` with `DEVELOPMENT_TEAM = YOUR_PERSONAL_TEAM_ID` and `PRONTO_BUNDLE_PREFIX = com.yourname.pronto` (Option A in [`apple/Config.xcconfig`](apple/Config.xcconfig)). Local SSE Live Activities, interactive `LiveActivityIntent` approvals, and Keychain-shared Home Screen widgets work out of the box without paid App Groups or APNs.

### 2. Run Against Your Own Paseo or Tern Host Over Tailscale

1. Install and enable the bridge from `packages/paseo-pronto-bridge`:
   ```sh
   cd packages/paseo-pronto-bridge && npm install
   # As a Paseo plugin:
   paseo plugin install "$(pwd)"
   # Or standalone for Tern / omp sessions:
   npm run start:tern
   ```
2. Expose the loopback bridge privately on your tailnet (never via Funnel):
   ```sh
   tailscale serve --bg --https=6789 http://127.0.0.1:6789
   ```
3. Verify read-only end-to-end connectivity:
   ```sh
   node scripts/smoke-bridge.mjs https://<your-host>.<your-tailnet>.ts.net:6789
   ```
4. *(Optional)* Deploy `packages/apns-worker` to Cloudflare Workers for background APNs **Push-to-Start** and Durable Object offline alarms:
   ```sh
   cd packages/apns-worker && npm install
   npx wrangler secret put APNS_KEY_ID
   npx wrangler secret put APNS_TEAM_ID
   npx wrangler secret put APNS_AUTH_KEY_P8
   npx wrangler deploy
   ```
   See [`packages/apns-worker/.dev.vars.example`](packages/apns-worker/.dev.vars.example) and Option B in [`apple/Config.xcconfig`](apple/Config.xcconfig) for signed App Groups + APNs entitlements.

---

## Verification & Tests

```sh
# 1. Shared v1 JSON Schema & fixtures (zero dependencies)
node --test contracts/verify-fixtures.test.mjs

# 2. Paseo / Tern host bridge (typecheck + unit/integration suites)
npm --prefix packages/paseo-pronto-bridge run typecheck
npm --prefix packages/paseo-pronto-bridge test

# 3. Cloudflare APNs Worker & SQLite Durable Object tests
npm --prefix packages/apns-worker run types
npm --prefix packages/apns-worker run typecheck
npm --prefix packages/apns-worker test

# 4. ProntoKit Swift 6 package tests
swift test --package-path apple/ProntoKit

# 5. Multiplatform Xcode builds (iOS Simulator + macOS)
xcodebuild -project apple/Pronto.xcodeproj -scheme Pronto -destination 'generic/platform=iOS Simulator' build
xcodebuild -project apple/Pronto.xcodeproj -scheme Pronto -destination 'platform=macOS' build
```

For deeper visual and architectural details, see [goals.md](goals.md), [PLAN.md](PLAN.md), and [WALKTHROUGH.md](WALKTHROUGH.md).

---

## License

[MIT](LICENSE)
