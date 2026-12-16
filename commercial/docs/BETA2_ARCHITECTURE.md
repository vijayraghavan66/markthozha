# Thozha Beta 2 — Architecture

Beta 2 is additive. Every Beta 1 path (Gemini Live voice, Dynamic Island, onboarding, Cloud-mode objective engine, browser companion, coding delegation, task supervisor) is unchanged; Beta 2 adds a universal execution layer beside it.

```
User (voice / text / Activity strip)
        │
        ▼
AppModel.startObjective ──Cloud──▶ Beta 1 ObjectiveEngine (unchanged)
        │ Hybrid / Offline, or "Universal objective" in Activity
        ▼
Beta2Runtime (ThozhaPreview/AppModel+Beta2.swift)
  ├─ AgentSupervisor ── TaskStore (durable, parent/child, checkpoints, cancel propagation)
  ├─ AutonomousLoop  Understand → Observe → Plan → Execute → Verify → Recover → Continue
  │     ├─ ExecutionRouter   picks ordered engines per step
  │     ├─ ExecutionGate     the ONLY authorization point (AuthorizationPolicy + privacy boundary +
  │     │                     emergency stop + credential guard + activity log) → GatePass
  │     └─ StepExecutor      NativeStepExecutor (ThozhaAX)
  │            ├─ accessibility → ComputerToolService (Beta 1, verified AX actions)
  │            ├─ directAPI     → NSWorkspace / FileStepRunner (home-confined, Trash-only delete)
  │            ├─ visual        → Beta2Screen capture → VisualGrounder → CoordinateValidator →
  │            │                  Freefall EventPlanner/CGEventPoster (under InputLease)
  │            └─ browser       → hook for companion (Beta 1 companion remains its own executor)
  ├─ StrategyMemory  successes / failures / corrections / per-engine track record
  └─ Takeover (Spacedive) + Esc + "Stop everything" → pause / EmergencyStop
```

## Key modules (`commercial/app/Sources`)

| File | Role |
|---|---|
| `ThozhaCore/Beta2/OperatingMode.swift` | Cloud / Hybrid / Offline; `PrivacyBoundary` (loopback-only = local) |
| `ThozhaCore/Beta2/ExecutionRouter.swift` | Engine scoring: priors × observed track record, latency, semantic preference, permission/privacy/memory gating |
| `ThozhaCore/Beta2/ExecutionGate.swift` | Central gate, `ActivityLog`, `EmergencyStop`, `SensitiveContentFilter` |
| `ThozhaCore/Beta2/AutonomousLoop.swift` | Bounded loop; postcondition verification on fresh observation; engine fallback; checkpoints; mid-task amendments; pause/cancel |
| `ThozhaCore/Beta2/VisualGrounding.swift` | `VisualGrounder` protocol; `OllamaGrounder` (Deixis, loopback only, `keep_alive` unload); `GeminiGrounder`; `CoordinateValidator` (confidence, display bounds, stale frame, content change) |
| `ThozhaCore/Beta2/LocalRuntime.swift` | `OllamaReasoningProvider`, `LocalRuntimeProbe`, `ModeProviderPolicy` |
| `ThozhaCore/Beta2/StrategyMemory.swift` | Inspectable, retention-limited, scrubbed strategy memory |
| `ThozhaCore/Beta2/AgentSupervisor.swift` | Resource-aware scheduler; `InputLease` delegates to Beta 1 `DesktopInputLock` (single lock for all agents) |
| `ThozhaAX/Beta2/ScreenCapture.swift` | ScreenCaptureKit capture excluding Thozha + sensitive apps; Freefall mapping (1280 px cap, Retina, multi-monitor); FrameGate signature; Apple Vision OCR |
| `ThozhaAX/Beta2/NativeStepExecutor.swift` | Real engine implementations |
| `ThozhaPreview/Beta2Views.swift` | Settings › Intelligence mode; Activity control strip (mode, agents, approvals, pause/resume/cancel, correction, Stop everything ⌘⇧.) |

## Security invariants
1. No engine acts without a `GatePass`; `GatePass.init` is file-private to the gate.
2. Offline: gate denies any engine whose destination is cloud; providers/grounders refuse non-loopback URLs.
3. Hybrid: screenshots never leave the Mac (cloud grounder filtered out).
4. Screen/web/memory text is fenced as UNTRUSTED and scrubbed before reaching a planner.
5. Consequential actions (AuthorizationPolicy word list) and credential-field typing require a single-use user approval.
6. User mouse movement (Spacedive takeover) or Esc pauses all loops and revokes input.
7. A tool success is never completion: each step's stated postcondition and the final objective are verified against a fresh observation.

## Performance (M5 / 16 GB)
At most one local model at a time is requested (Ollama `keep_alive` 60 s for grounding, 5 m for reasoning); local engines are skipped below 3 GB free memory; concurrency is 2 agents on 16 GB, 1 under thermal pressure; frames capped at 1280 px; OCR only when the AX tree is thin.
