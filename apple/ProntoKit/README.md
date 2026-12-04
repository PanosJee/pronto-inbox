# ProntoKit integration (T4)

Link the local Swift package in `apple/ProntoKit` (Swift 6.4, iOS/macOS 27.1+). No runtime dependencies outside Apple frameworks.

| Product / import | Entry points |
| --- | --- |
| `ProntoModels` | `Health`, `Hosts`, `Host`, `Feed`, `TaskSummary`, `TaskDetail`, `ProntoSSEEvent`, `DeviceRegistration`, `CachedFleetSnapshot`, `CachedTaskDetail`; `ProntoJSON.decoder()` / `.encoder()` for v1 wire and disk data. On iOS, `ProntoActivityAttributes(hostId:taskId:)` and `ProntoActivityAttributes.ContentState`. Content-state timestamps are RFC 3339 strings so ActivityKit can use its default decoder. |
| `ProntoClient` | `ProntoClient.normalizeSeed(_:tailnet:)`, `ProntoClient(baseURL:hostId:)`, `health()`, `hosts()`, `feed()`, `taskDetail(taskId:)`, `events()`, `respond(permissionId:response:)`, `action(taskId:action:)`, `registerDevice(_:)`. Use `hostId/taskId` for registration's activity token keys. |
| `ProntoState` | `OfflineSnapshotStore()` is throwing. `loadFleet()` and `loadTask(hostId:taskId:)` return `nil` only for missing records. `FleetSync(store:)`, `refresh(seed:)`, `run(host:)`, `taskDetail(host:taskId:)`. Read `TaskDetailSnapshot.source` and `.syncedAt` for the offline disclosure. `reachability.status(for:)` or `reachability.updates()` report per-host state and last contact. |
| `ProntoIntents` | `ApprovePermissionIntent(hostId:taskId:permissionId:)`, `DenyPermissionIntent(hostId:taskId:permissionId:)`, `StopTaskIntent(hostId:taskId:)`, `RefreshFleetIntent()` / `RefreshFleetIntent(hostId:)`. Include `ProntoIntentsPackage.self` in the consuming targets' `AppIntentsPackage.includedPackages`. `IntentExecutor(store:reachability:)` applies the same live identity and mutation checks to foreground actions. |

Create one `FleetSync` per app. After entering a seed, `refresh(seed:)` saves its current feed and discovered host routes; retain one caller-owned `Task` running `run(host:)` per host. Cancel and restart that task when its URL changes, and cancel it when the host is no longer monitored. Never reuse SSE IDs for replay or compare them across hosts. A feed patch replaces the feed for that host. `tailscaleOff` requires explicit evidence passed to `setTailscaleAvailability(_:)`; generic network/VPN hints never establish it.

App and widget targets should use `group.app.pronto.client`. Without a usable group, each sandbox uses its own Application Support cache; unsigned builds cannot assume cross-sandbox visibility. The canonical files are `fleet-summary.json` and `tasks/<hostId>/<taskId>.json`; IDs containing uppercase ASCII use a disjoint encoded path on case-insensitive Apple volumes. Intent feedback is separate from the v1 files (`loadIntentFeedback(hostId:)`). Permission/stop intents can require device authentication without opening Pronto. They do not queue offline actions or retry a mutation automatically.

T6 owns rendering, Live Activity subscriptions, and token observers. ProntoKit only updates existing matching activities in response to an intent and supplies the registration API.
