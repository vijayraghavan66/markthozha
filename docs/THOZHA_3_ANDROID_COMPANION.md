# Thozha 3.0 Android Companion Integration

## Current evidence

- Mark LVIII has a desktop-attached durable task engine in `core/tasks/` and
  desktop lifecycle binding in `core/tasks/desktop.py`.
- Mark's branch now implements USB-loopback routes for pairing, `/system/info`,
  `/tasks`, and `/link/tasks`. The separate `/local-gateway/*` Wi-Fi/TLS routes
  are still absent. Mark's `core/cloud.py` pairing flow remains unrelated.
- The existing Thozha checkout contains a source-derived OpenAPI contract at
  `openapi/thozha-v1.yaml`; it is currently untracked in that checkout and was
  read only. That repository working tree remains untouched by this branch.
- The Android companion and `jarvis-link/` folders in the reviewed Windows
  checkpoint have no component-level license file. The nested `openjarvis/`
  project has Apache-2.0, but that license does not cover sibling folders.
  No Android, Jarvis Link, or OpenJarvis source has been copied into this
  Mark-derived branch.

## Integration boundary

Keep Mark's Gemini Live session and `core/tasks/` as the desktop runtime. Add a
separate, opt-in companion gateway that translates the mobile contract into
typed calls to those existing services. Do not expose Mark's dashboard, raw
actions, arbitrary file access, or shell execution through the gateway.

The initial route set should be limited to:

| Route family | Mark-side source | Access boundary |
|---|---|---|
| Pairing invitations and claims | New pairing store and device-key verifier | Short-lived challenge, phone key proof, explicit local owner approval, one-time claim |
| `/system/info` | Fixed read-only system facts | Paired device only; never accept command names or arbitrary fields |
| `/tasks` and `/tasks/{id}` | `core.tasks.desktop.engine()` and persisted `TaskStore` | Paired device; task ownership and bounded pagination |
| `/link/tasks` and status/cancel | `TaskEngine.start/get/cancel` | Idempotency key, bounded request body, only reviewed agent profiles |
| `/local-gateway/identity` and `/address` | Gateway TLS certificate and pinned host signing identity | Loopback bootstrap route only; nonce-bound signature |

Task events must be read from persisted events, not synthesized progress. A
mobile request must remain an ordinary supervised task; pairing must never
grant native computer-control permission. Privileged desktop actions continue
to use Mark's local confirmation gate.

## Network and key requirements

- Default disabled. Starting Mark must not open a LAN listener.
- Keep any general API on loopback. If local Wi-Fi is enabled, bind only to
  the explicitly selected private interface and require HTTPS with a pinned
  certificate; never bind to `0.0.0.0` or expose a public tunnel.
- Store the host signing key in the OS-backed secret store. Store only public
  device keys and revocation state in the pairing database. Keep phone bearer
  credentials out of QR payloads and logs.
- Authenticate every paired request, enforce body and time limits, rate-limit
  pairing attempts, and make invitation claims one-use. Verify a phone's
  public-key possession and require a visible owner approval before issuing a
  device credential.
- Keep Firebase/FCM registration optional and disabled until the user opts in.

## Acceptance sequence

1. Contract tests for invitation expiry, replay rejection, phone-key proof,
   owner approval, revocation, route/method allowlisting, and HTTPS pinning.
2. Adapter tests proving a companion task uses Mark's durable `TaskEngine`,
   survives restart, reports only stored events, and cancels by owner/idempotency
   key.
3. Local desktop integration with the Wi-Fi listener disabled by default;
   verify that no port opens until the user enables it.
4. Build the existing Android app, pair an actual device on a test Wi-Fi,
   verify status/task/cancel flows, then revoke the phone and confirm access is
   denied. No source-derived compatibility test replaces this physical-device
   acceptance.

## Status

The engine-side adapter is implemented in `core/tasks/companion.py`. It adds
device-scoped list/get/cancel, request-size and profile checks, a durable
SQLite idempotency index, crash recovery from task metadata, and a small public
task projection that omits filesystem paths and internal pairing metadata.
Progress events retain the task engine's durable sequence numbers. Device task
lists omit full results and include only a small recent-progress window; the
detail route returns the bounded result/event projection. Full device revocation
cancels that device's active assistant/research tasks. Revoking only the
development scope cancels remote builds while leaving assistant tasks active.
Focused tests cover duplicate and concurrent submissions, restart recovery,
ownership, cancellation/revocation, stable event cursors, bounded list payloads,
and redaction. These checks use temporary directories and do not call a model
or open a network listener.

The pairing authority is implemented in `core/companion/pairing.py`. It
creates a P-256 host key protected by `core.secretstore`, signs the Android
v1 invitation payload, verifies a phone's P-256 challenge proof, exposes only
pending-device metadata for owner review, requires an explicit approval before
issuing a claim challenge, and issues a revocable 90-day token only after the
phone signs that challenge. Token hashes are used for authentication; the
retryable claim token is stored only in protected form. Five isolated tests
cover signature verification, expiry, owner approval, claim replay, revocation,
protected persistence, and storage-unavailable failure. These tests use a
temporary fake secret store and do not initialize credentials on this Mac.

The composition root in `core/companion/runtime.py` starts the HTTP transport
only with an explicit enable flag, passes the actual bound loopback port into
the signed invitation, and provides owner operations for approvals and device
revocation. The transport in `core/companion/http_server.py` is IPv4-loopback
only, has a fixed route allowlist, rejects unknown fields/routes, caps JSON
bodies at 8 KiB, and times out partial requests. Task IDs and progress events
use the Android client's expected 32-hex ID and event fields. Runtime and HTTP
contract tests use ephemeral ports and fake secrets; they do not create a
listener in normal startup.

The owner-facing QR, approve/reject, device revoke, and separate Development
grant controls are implemented in Setup. Development scope uses a durable
Codex CLI workspace queue: it writes only into a new project folder, has no
network, installs no dependencies, runs no generated code, supports cancel,
and marks interrupted builds for review. New builds require both an explicit
per-device Development grant and Codex CLI sign-in; revoking that grant cancels
queued/running jobs. An optional `conversation_id` is explicitly rejected
because chat-context continuation is not implemented. The local Wi-Fi TLS
gateway and actual Android-device acceptance remain open. The source checkout's
untracked OpenAPI file and existing Thozha project were not modified. Android
and Thozha Link code remain unreused unless their ownership/license boundary
is confirmed or the integration is independently implemented against the
user's API contract.
