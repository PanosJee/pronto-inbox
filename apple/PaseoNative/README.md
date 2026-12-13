# Paseo Native (scaffold)

A native macOS SwiftUI client for the [Paseo](https://github.com/getpaseo/paseo)
daemon — omp/agy coding-agent session management — whose dashboard is
rendered from a [json-render](https://json-render.dev/) spec instead of a
fixed view tree. Think "remake the Paseo desktop app, but native and
generative-UI-driven".

**Status: scaffold with sample data.** The UI, catalog, spec editor and
action wiring work against six labeled sample sessions. The daemon client
is a transport stub. Nothing here has been compiled yet — see
"Honesty box" below.

## Open and run

Requires Xcode with Swift 5.9+ and macOS 13+.

```sh
open Package.swift   # opens the package in Xcode
```

Then select the `PaseoNative` scheme and Run (⌘R). Xcode will fetch the
json-render package from GitHub on first open. Alternatively from a
terminal on the Mac: `swift run PaseoNative`.

## What's in the app

- **Sidebar** (native SwiftUI): sample sessions with status icons; toolbar
  badge counts sessions waiting for approval.
- **Dashboard pane**: the session cards rendered by
  `JSONRenderView` from a json-render spec
  (`{root, elements, state}`), using a custom catalog registered via
  `BuiltInComponents.registry(extraComponents:actions:)`:
  `SessionCard`, `ApprovalPrompt`, `DiffSummary`, `StatusBadge`,
  `HeadingText`, `VStack`, plus json-render built-ins (`Text`, `Button`, …).
  Approve/Reject/Pause/Resume/Steer buttons mutate the sample store.
- **Spec editor pane**: edit the spec JSON and Apply to re-render live;
  Reset returns to the bundled sample; "Regenerate from sessions" rebuilds
  the spec from current store state via `SpecBuilder` (the seam where an
  LLM would generate the spec, constrained to the catalog).
- **Native catalog pane**: small demo of json-render's built-in
  `NativeCatalog.registry()` (Card/Metric/Badge/Progress with SF Symbols).
- **Activity pane**: log of every action dispatched from the rendered UI.
- **Daemon pane**: stub WebSocket client + host setting (also in
  Settings, ⌘,). Default `ws://127.0.0.1:6767/ws`; set the host to your
  always-on machine's Tailscale name/IP for a remote daemon.

## Architecture

```
┌───────────────────────────── this app (SwiftUI) ─────────────────────────────┐
│  Sidebar (native)        Dashboard = JSONRenderView(spec, catalog)           │
│        │                            │ actions: approve/reject/steer/…        │
│        └────────── SessionStore ────┘                                        │
│                        │                                                     │
│               PaseoDaemonClient (WebSocket, stub)                            │
└────────────────────────┼─────────────────────────────────────────────────────┘
                         │ ws://<host>:6767/ws   (Tailscale for remote)
                ┌────────▼─────────┐
                │  Paseo daemon    │  agent lifecycle, worktrees, providers
                │  (unchanged)     │  (omp, agy via ACP, …), timeline, MCP
                └──────────────────┘
```

Key idea: **the daemon stays Paseo's.** Paseo's own desktop app is an
Electron wrapper around its shared Expo UI that bundles/manages the
daemon; this app replaces only the client. And because the dashboard is a
json-render spec, the same spec + catalog concept renders on web (React)
and iOS (SwiftUI) — one generative-UI format across surfaces.

Trade-off vs Electron, honestly: you lose Chromium (in-app browser with
persistent profiles), xterm.js and web-grade diff rendering, and the
shared UI codebase with mobile. You gain a small, fast, truly native app
and native extensions (widgets, Live Activities) later.

## Sample vs real

| Piece | State |
|---|---|
| SwiftUI shell, sidebar, toolbar | Real |
| json-render catalog + spec rendering | Real, sample spec |
| Approve/reject/steer/pause/resume | Wired to local sample store + activity log |
| Spec editor / regenerate | Real |
| Session data | **Sample** (`SampleData.swift`, `Resources/SampleSpec.json`) |
| Daemon connection | **Transport stub**: connects, sends/receives/logs frames; no Paseo protocol yet |
| Terminal, diff viewer, timeline | Not present |

## Next steps

1. **Real daemon protocol.** Mirror the handshake, subscriptions and
   commands from `@getpaseo/client` (TypeScript SDK) in
   `PaseoDaemonClient`; fold daemon timeline events into `SessionStore`;
   replace local mutations with daemon commands. Do not invent message
   shapes — read the SDK/daemon source.
2. **Typed action params.** `SessionStore.handleAction` currently matches
   the session id inside the params description, because the params type's
   accessor API isn't documented in the Swift README. Replace with typed
   extraction once verified in Xcode.
3. **Combine catalogs.** Check whether `NativeCatalog.registry` accepts
   `extraComponents`/`actions`; if yes, merge the native catalog with the
   custom components into one registry and drop the separate demo pane.
4. **Terminal + diff.** SwiftTerm for agent terminals; a native diff view
   (or syntax-highlighted unified diff) for worktree changes.
5. **Daemon lifecycle.** Optionally spawn/manage a local daemon subprocess
   like the Electron app does, for the single-machine case.
6. **Distribution.** Wrap in an Xcode app project (or keep SPM + a bundle
   script) for signing, notarization and a proper `.app`/DMG.
7. **iOS target.** Same Swift package, `JSONRenderSwiftUI` on iOS 16+;
   add lock-screen/home-screen widgets and Live Activities for
   "agent waiting for approval" — the thing a web/Electron client can't do.

## Honesty box

This scaffold was written on a Linux VM **without a Swift toolchain**, so
the SwiftUI code has **not been compiled**. It was written against the
documented API in `swift/JSONRender/README.md` of
vercel-labs/json-render (fetched 2026-12-13):

- `Spec.decodePartial(jsonString) -> Spec?`
- `JSONRenderView(spec:registry:)`
- `BuiltInComponents.registry(extraComponents:actions:)` with
  `ComponentDefinition { context in AnyView(...) }`,
  `context.props.string("title")`,
  `ChildViews(children: context.identifiedChildren)`
- `NativeCatalog.registry()` and its component props table
- Spec format `{root, elements:{id:{type,props,children}}, state}` with
  `$template`/`$state` expressions and `on: {press: {action, params}}`
  bindings (the `on` shape follows the cross-platform json-render format)

Unverified assumptions to check on first build:

- `RendererRegistry<AnyView>` as the registry return type name.
- Action handler closure signature `{ params in ... }` and the params
  type (handled defensively, see Next steps #2).
- Whether extra components may shadow built-in names (avoided here:
  custom layout is named `VStack`, not `Stack`).
- Exact `repeat`/visibility syntax (avoided; elements are listed
  explicitly, `SpecBuilder` generates them).
- All sample-spec props are strings, parsed in Swift, to avoid assuming
  undocumented numeric/bool prop accessors.

The sample spec JSON was validated as JSON, and the Swift sources were
checked for balanced braces; that is not a substitute for a first Xcode
build. Expect small fix-ups.
