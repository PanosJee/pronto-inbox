# Paseo Pronto

Native Apple triage for Paseo hosts on your tailnet. System surfaces and full on-device task snapshots take priority over the in-app inbox. See [goals.md](goals.md) and the [implementation board](PLAN.md#task-board-for-agent-pickup).

## v1 interchange

[JSON Schema](contracts/pronto-api-v1.schema.json) contains the named REST, SSE, storage, and push shapes in `$defs`. Run `node --test contracts/verify-fixtures.test.mjs` without installing dependencies. All datetime fields are UTC RFC 3339 strings (fractional seconds optional). Omit absent optional fields; do not emit `null`. IDs are case-sensitive opaque strings. Use `hostId/taskId` for a fleet-wide activity token key. Compare neither task IDs nor SSE IDs across hosts.

The SSE fixture is NDJSON with `{id,event,data}` records. On the wire, emit `id:`, `event:`, and JSON `data:` as separate SSE fields, then a blank line. `feed_patch` carries a complete replacement feed for one host; it is not a JSON patch. The stream ID increases within a bridge process and may reset on restart. Refresh current state when reconnecting; replay is not required in v1. `selfHost` is excluded from `discoveredHosts`.

Successful mutations return `MutationResult`; unsuccessful HTTP requests return `Error`. Use `409` with `error: "permission_already_resolved"` for a response to a permission that is no longer pending. The `done` lane may include archived tasks (`lane: "archived"`); count those only in `counts.archived`.

## Privacy and local development

The bridge binds to loopback; clients reach it over Tailscale Serve on port 6789. Restrict the tailnet grant to your intended clients before exposing the bridge; private prompts, diffs, and live actions are available to authorized callers. The bridge's per-user push secret is for host-to-Worker calls only. Do not copy prompts, replies, diffs, source, permission previews, or commands into cloud payloads, including into display fields. Push permission summaries only carry the opaque ID and kind; open the host-backed app for full inspection.

Keep signing credentials and the local signing override out of Git. Simulator and ad-hoc macOS development do not require an Apple developer team. Physical-device APNs is a separate signed verification step.
