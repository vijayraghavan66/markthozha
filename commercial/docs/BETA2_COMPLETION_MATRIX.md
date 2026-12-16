# Thozha Beta 2 — completion and evidence matrix

Branch: `beta2/universal-intelligence`, starting checkpoint `98bcdbd`. **Implementation presence is separate from runtime acceptance.** No row is GREEN until its named runtime evidence exists. The latest detailed audit is [BETA2_SOURCE_AUDIT.md](BETA2_SOURCE_AUDIT.md); the personal-Mac procedure is [BETA2_MANUAL_ACCEPTANCE.md](BETA2_MANUAL_ACCEPTANCE.md).

| Feature | Source/route status | Headless evidence | Live status | Remaining gap |
|---|---|---|---|---|
| Shared Rust core: policy, privacy, routing, paths, redaction, C ABI | Implemented and linked statically into macOS Preview; Windows consumes the Rust cdylib | Rust 24/24; Swift bridge/full suite passed | Pending | Windows/MSVC build and live app integration |
| macOS package architecture and linkage | Corrected: arm64, macOS 14 target, no Rust dylib load command; audit rejects the old fault | Exact app bundle audit and strict signature check pass | User opened the prior fixed candidate from mounted DMG; not installed | Latest post-audit remediation still needs its own rebuild; local signature remains non-distributable |
| Cloud/Hybrid/Offline routing | All modes call the shared Beta 2 objective loop by default; Beta 1 engine remains an explicit compatibility option | Unit coverage for provider/privacy routing | Pending | App-mode and actual egress acceptance |
| Central authorization and one-shot approval | Connected to macOS gate and Rust policy; approval-resume loop fixed | Swift and Rust approval regressions pass | Pending | Send/Deny/Approve-once fixture acceptance |
| AX and visual execution | macOS adapters are connected; visual requires AX + Screen Recording and an allowed grounder | Swift tests pass | Pending | Exact app/model, visual and human acceptance |
| File operations and path confinement | Rust path check plus platform file adapters; home-root and symlink guards | Rust path/symlink tests pass | Pending | Disposable file-fixture acceptance |
| Shell | Runner source exists, but core routing defaults it unavailable because no OS sandbox or bounded-output guarantee exists | Router test proves shell is omitted | Disabled pending remediation | Implement OS sandbox, output bound and child-process cleanup |
| MCP | User-configured stdio adapter is connected in Cloud/Hybrid; Offline blocks MCP; timeouts/cancellation terminate the child | MCP slow-server timeout/cancel fixture tests pass | Pending | Test a real configured server in the authorized app |
| Codex/coding delegation | Connected to the existing workspace-authorized coding agent for code-change intents; Cloud/Hybrid only | Swift/Rust routing tests pass | Pending | Disposable project integration and human review |
| Browser companion | Connected when paired; scoped observation/action passes through existing browser broker | Node 38/38; fixture Python 4/4; manifest valid | Pending | Fresh isolated browser pairing and live task acceptance |
| Offline voice | Apple on-device speech source path is wired to Offline mode | Unit coverage only | Pending | Human English/Tamil/Tanglish, interruption and egress acceptance |
| Task control, approvals, pause/resume/cancel, clarification and takeover | UI/core paths implemented; pause race fixed; clarify/resume preserves the same task checkpoint | Swift/Rust tests pass | Pending | Live clarification, control, stop and permission-denial acceptance |
| Exact saved-file proof and compound recovery | Rust final `done` requires typed path + exact-byte proof when the request specifies both; failed proof replans within the same task | FileProof Swift tests and Rust final-proof gate tests pass | Pending | Calculator → TextEdit save and recovery must pass with independent file check |
| Strategy/failure/correction memory | Persistent store now feeds fenced hints to Rust planner and records verified outcomes | Swift suite includes memory coverage; Rust checkpoint test passes | Pending | Verify UI visibility, retention and deletion in app |
| Android approval companion | Not connected to the Beta 2 gate | None | Deferred | Android explicitly deferred |
| Windows WPF and adapters | Source exists; shell is disabled until sandbox; secure-field typing and task-map concurrency were corrected | Rust source logic tests only; no WPF compile | Pending | Build and test on personal Windows laptop; no toolchain installed here |
| DMG installation and launch | Latest `cdb6ad7` candidate is build-only and audited | Exact bundle/DMG checks pass; `spctl` rejects local signature | Not installed/launched; earlier `98bcdbd-dirty` startup was manually observed from mounted DMG | Managed-device authorization, Developer ID and notarization; no bypass permitted |

## Current headless results

- Swift: **532/532**.
- Rust shared core: **24/24**.
- Browser extension: **38/38** Node tests and **4/4** Python fixtures; manifest validation passes.
- Release tooling: **12/12** Python tests.
- Native messaging: **13/13** Python tests passed against the previously built local native host.
- Windows Rust cross-build attempt: **blocked** at `ring`'s C compilation because MSVC headers are not present on this Mac. No additional toolchain was installed. Windows runtime remains deferred.

The exact running process observed from the user's manually opened DMG was `/Volumes/Thozha Preview 98bcdbd-dirty/Thozha Preview.app`, bundle version `98bcdbd-dirty`. This proves that build launched on this host at that time; it does not prove installation, notarization or acceptance of later source changes. The running process was not driven or altered by the agent.
