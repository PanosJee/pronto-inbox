# Try Paseo Pronto

## Run locally

Open `apple/PaseoPronto.xcodeproj`, choose the `PaseoPronto` scheme, and run on **My Mac** or an **iOS Simulator**. Neither target requires an Apple developer team. First launch opens to onboarding until you pair a bridge host; an empty first launch is expected.

To try the full Relay UI safely without bringing your live Paseo tasks into testing, start the loopback contract fixture from the repo root:

```sh
node scripts/serve-qa-fixtures.mjs 16789
```

In **Bridge Host, URL, or Service**, enter `http://127.0.0.1:16789` (or open `pronto://onboarding?seed=http%3A%2F%2F127.0.0.1%3A16789`), then tap **Verify & Connect**. The fixture provides a waiting task (`Update notes`) requiring approval, subtasks, usage telemetry, changed-file diffs, and inline prompt/output conversation entries. It is an isolated loopback fixture rather than a tailnet peer.

For your own local macOS Paseo bridge, pair with `http://127.0.0.1:6789` instead. From another device over your tailnet, use your bridge's Tailscale HTTPS address (`https://<host>.<tailnet>.ts.net:6789`) and restrict tailnet access to intended clients; never expose the bridge through Funnel.

## Relay UX highlights

- **Palette & surfaces:** Warm Creme (`#F7F4EC`) light canvas and Deep Twilight Plum (`#191829`) dark canvas with elevated surface cards, sunken code/prompt wells, hairline borders, and Liquid Glass floating toolbars/capsules (`apple/ProntoBrand/RelayDesignSystem.swift`).
- **Inbox-first triage:** Single lane selector (`Waiting`, `Running`, `Review`, `Done`) and a single top-bar actions menu (**New Task**, **Search**, **Hosts**) without Kanban columns or horizontal swipe-to-change-lane noise.
- **Executive task detail & inline agent output:** Full view surfaces **Prompt** bubbles, **Latest Output** / **Agent Output** cards (`pronto.detail.latestReply`), and **Error** cards inline alongside hero **This turn** / **Context %** tiles, permission approval diffs, **Changed Files**, **Properties**, **Subtasks** (`Pip`), **Usage**, and **Activity** — filtering out interim reasoning, plan checklists, and tool-step clutter.
- **Text-only steering:** Frosted Liquid Glass `Quick reply…` / `Steer this turn…` composer above the bottom safe area (`ProntoTaskComposer`), with offline mutation guards (`Offline Snapshot` + **Retry** + disabled **Allow** / **Deny**). No Speech/microphone permissions or dictation UI exist.
- **Tailnet onboarding & fleet hosts:** Local `utun*` inspection (`ProntoNetworkSignalMonitor`) acts strictly as a non-blocking onboarding hint—never asserting confirmed `tailscaleOff`, blocking `/v1/health` verification, or gating cached offline access—and keeps **Advanced (Tailnet & Port)** collapsed unless needed. **Hosts** owns the sole **Add / Pair Bridge Host** entrypoint, including the explicit macOS sheet action (`pronto.hosts.pairButton`).
- **Yes/No interactive notifications & multi-answer guardrails:** `PendingPermission.binaryMode` (`apple/ProntoKit/Sources/ProntoModels/Mutations.swift`) classifies direct approvals and strict single-question 2-option Yes/No prompts so zero-PII iOS and macOS notifications (`ProntoPermissionNotificationCatalog`), iOS notification actions (`ProntoNotificationDelegate`), macOS MenuBar/notifications (`ProntoMacTriage` / `ProntoMacNotificationDelegate`), and feed cards offer direct **Yes** / **No** (sending `behavior: "allow"` with `answers: [questionId: [selected]]`). Multi-answer (`multiple == true`), multi-question, >2-option, non-yes/no, and free-text questions never allow blind confirmation—instead offering **Answer in Pronto** / **View questions**.
- **iPhone Duo folded one-task queue & binary swipe:** On iPhone Duo Closed cover screen (`ProntoFoldedTriageDeck`) and active `.division` folds (`ProntoAdaptiveShell` / `ProntoInspectorDetailProvider`), Pronto displays strictly **one task per screen** (`"1 of N"` / `"1 remaining"`) with no skip button and advances automatically only once the current task is addressed. Binary approvals and Yes/No questions support horizontal **swipe right** (Yes / Allow) and **swipe left** (No / Deny) via `ProntoSwipeDecisionContainer` (and `List` `.swipeActions`), while multi-answer questions render inline checkboxes and disable swiping.

## What the checks establish

Verified on the final source tree:

- `node --test contracts/verify-fixtures.test.mjs` — **18/18 passed** (schema vocabulary, health/hosts/feed/task-detail/DO push/Activity/cache/task-creation fixtures, SSE monotonicity, validation rejections).
- `npm --prefix packages/paseo-pronto-bridge run typecheck && npm --prefix packages/paseo-pronto-bridge test` — typecheck clean + **45/45 passed** across 6 suites (`discovery`, `git-work`, `http`, `lifecycle`, `projector`, `push-dispatcher`).
- `npm --prefix packages/apns-worker run types && npm --prefix packages/apns-worker run typecheck && npm --prefix packages/apns-worker test` — Wrangler types & TypeScript clean + **10/10 passed** across 2 suites (`jwt`, `coordinator` including real SQLite-backed DO alarm offline pushes and `410` token pruning).
- `swift test --package-path apple/ProntoKit` — **44/44 passed** across 4 test runs (`9 + 14 + 7 + 14` tests covering tailnet normalization, SSE byte-framing, task creation payloads, binary Yes/No vs multi-answer classification, offline cache persistence, offline Allow/Deny rejection, and live recovery without mutating offline actions).
- `xcodebuild -project apple/PaseoPronto.xcodeproj -scheme PaseoPronto -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/relay-ios build` — **`BUILD SUCCEEDED`**, 0 compiler warnings, 0 errors.
- `xcodebuild -project apple/PaseoPronto.xcodeproj -scheme PaseoPronto -destination 'platform=macOS' -derivedDataPath .build/relay-mac build` — **`BUILD SUCCEEDED`**, 0 compiler warnings, 0 errors.
- `node scripts/smoke-bridge.mjs http://127.0.0.1:6789` — **PASS** (`health, hosts, feed, task detail, and live SSE (heartbeat and feed_patch)`), read-only against the live local bridge without creating or modifying Paseo tasks.
- macOS binary launch sanity check — `.build/relay-mac/Build/Products/Debug/PaseoPronto.app/Contents/MacOS/PaseoPronto` launched cleanly against an isolated temporary `HOME` directory and exited cleanly.

## Visual verification inventory

Real CoreSimulator captures (against isolated loopback fixtures `http://127.0.0.1:39821` and `http://127.0.0.1:39822`, stored under `.build/ui-proof/relay-final/`):

- **SpringBoard Live Activities (`iPhone 18 Pro` `iOS 27.2`, live `ProntoLocalActivities` -> `WidgetRenderer-Activities` on SpringBoard):** `la-springboard-compact.png` (active Dynamic Island compact + minimal pills with Relay mark, question badge, and active state) and `la-springboard-stale.png` (compact + minimal Dynamic Island stale/offline transition when the `45s` heartbeat window elapses in the background).
- **Binary Yes/No vs Multi-Answer Inbox (`iPhone 18 Pro` `iOS 27.2`, loopback fixture `http://127.0.0.1:39822`):** `ios-iphone-yesno-vs-multi.png` showing direct **Yes** / **No** actions on `Deploy staging build to beta testers?` next to **View questions** / **Deny** on the multi-answer `Choose verification matrix` prompt.
- **iPhone Duo Folded One-Task Queue + Swipe Right/Left + Multi-Answer (`iPhone Duo` `051A888B-BEA0-42EB-887A-93AB7C794B75`, Closed cover `--display=primary`, loopback fixture `http://127.0.0.1:39822`):**
  1. `duo-folded-1-yesno.png` — strictly one card (`1 of 3 · Waiting`) for `Ship TestFlight staging release` with **Yes** / **No** and swipe hint (`← Swipe left: No · Swipe right: Yes →`); real horizontal right swipe submitted `{"agentId":"task-yesno","behavior":"allow","answers":{"q1":["Yes"]}}` and auto-advanced.
  2. `duo-folded-2-multi.png` — auto-advanced to `1 of 2 · Waiting` (`Choose verification matrix`) with inline `SELECT ONE OR MORE` checkboxes (`iOS Simulator`, `Live Activities` selected), active **Submit Answers**, and no swipe gesture; submitting logged `{"agentId":"task-multi","behavior":"allow","answers":{"q1":["iOS Simulator","Live Activities"]}}`.
  3. `duo-folded-3-diff.png` — auto-advanced to `1 remaining · Waiting` (`Update folded crease threshold`) with diff summary and swipe hint (`← Swipe left: Deny · Swipe right: Allow →`); real horizontal left swipe submitted `{"agentId":"task-diff","behavior":"deny"}`.
  4. `duo-folded-4-done.png` — auto-advanced to `All caught up` empty deck state.
- **Wide `iPad Pro 13-inch (M5)` (`iOS 27.2`):** `ipad-executive-light.png` / `ipad-executive-dark.png` (3-column `NavigationSplitView` with untruncated sidebar host rows), `ipad-twocolumn-light.png` / `ipad-twocolumn-dark.png` (collapsed-sidebar 2-column executive inspector with inline **Prompt**, **Latest Output**, `1 file edited`, Hero Stats, Usage, Activity, Subtasks, and floating glass dock), and `ipad-hosts-light.png` (`Fleet` sheet).
- **`iPhone Duo` (`051A888B-BEA0-42EB-887A-93AB7C794B75`, Closed cover `--display=primary` inspector proof):** `duo-closed-light.png`, `duo-closed-detail-light.png`, and `duo-closed-output-light.png` (verifying right-edge Duo status chrome, flowing metadata chips, and inline **Prompt** + **Latest Output** with zero interim step rows).
- **Standard `iPhone 18 Pro` (`iOS 27.2`, Relay visual & fault-injection pass):** `ios-onboarding-light/dark/seeded.png`, `ios-inbox-light/dark.png`, `ios-actions-menu-light.png`, `ios-hosts-light.png`, `ios-detail-light/dark/files/info/info-scrolled/info-bottom-dark.png`, `ios-detail-reduced-motion.png`, `ios-detail-offline-light.png` (`Offline Snapshot` banner + muted/gated **Allow**/**Deny** + non-overlapping lock caption), and `ios-detail-recovered-light.png` (live state restored after tapping **Retry** on fixture restart).

Earlier supplemental captures (pre-Relay SwiftUI layout references; post-Relay widget/Live Activity edits are verified by the zero-warning builds and SpringBoard Dynamic Island captures above):

- `.build/ui-proof/widgets/` — Home Screen widgets and pre-Relay macOS menu reference (`T7`).
- `.build/ui-proof/live-activity/` — Pre-Relay SwiftUI layout preview renders of `ProntoLiveActivity` states (`pronto-t6-states-preview.png`, `pronto-t6-feedback-preview.png`, `Actual view components · not SpringBoard UI`).

## Signing, desktop session, and network limits

- **Unlocked macOS GUI & Device Hub postures:** During final unattended verification, macOS reported `CGSSessionScreenIsLocked == 1` (`MainDisplayAsleep: true`), which blocks WindowServer screen capture and Accessibility interaction for `Device Hub` hinge transitions (`iPhone Duo` Open `--display=primary-1` and Partially Open / Seated poses) as well as live desktop window screenshots of the macOS `Hosts -> Pair Bridge Host` flow and `MenuBarExtra` popover. Interactive verification on an unlocked desktop session remains open.
- **Tailscale HTTPS Serve:** `tailscale serve --bg --https=6789 http://127.0.0.1:6789` requires tailnet Serve feature consent on the host account (`https://login.tailscale.com/f/serve?node=nczPyM8SAt11CNTRL`, `CertDomains=0` during check). Do not bypass consent or expose via Funnel.
- **Signed APNs & App Groups:** Physical-device APNs Push-to-Start requires your own Apple Developer team ID in `apple/LocalSigning.xcconfig` and Wrangler APNs secrets on `packages/apns-worker`. Unsigned macOS app and widget extension builds use separate container caches instead of a shared App Group (`Shared data unavailable` in unsigned desktop widgets). Local ActivityKit preview rendering is distinct from live SpringBoard-hosted Dynamic Island / StandBy / Lock Screen observation on a physical signed iPhone.
