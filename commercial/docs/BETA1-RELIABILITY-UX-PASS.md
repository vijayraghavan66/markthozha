# Beta 1 reliability and onboarding pass (15 Dec 2026)

Supersedes candidate `8e16b81` (obsolete: browser blocked onboarding; failures below).
The `63b2dd1` candidate is obsolete (NSWindow over-release crash) and removed from `commercial/release/`.

## Failures found in Vijay's installed-app history (local only; no private content committed)

| Request (paraphrased) | What happened | Root cause | Fix |
|---|---|---|---|
| Type a query into amazon.in's search bar and press Enter (×2) | Failed instantly: "No URL to work with" | Native browser route dead-ended when no full URL was given, without planning | No-URL browser objectives now go to the observed planning executor (`startObjective`) on the named/frontmost browser |
| Search Amazon in Dia | `sensitive_site` refusal | Content script matched sensitive words (`signin`, `auth.`) anywhere in the URL, including query strings such as `ref_=nav_signin` | Content script checks host + path only (service worker already did) |
| Open folder `dms-details` | "Couldn't find" | Resolver only checks direct children of Desktop/Documents/Downloads/home | Spotlight fallback: exact folder name, home-scoped, excludes Library/hidden/.app/.noindex, 3 s bound; unique match opens and is Finder-verified, multiple asks which |
| Close tab | Reported "not independently confirmed" | Correct behaviour (honest unverified) | No change |
| Look at VS Code | Refused | Intended IDE privacy exclusion | No change |
| Held-out "area of rectangle 17×23" | Reported **verified** with display `17 × 23` (false success) | Planner's completion proof matched an unevaluated expression | `incompleteObjectiveReason` rejects expression-shaped proofs and forces a replan |

No new crash reports since `ThozhaPreview-2026-12-15-180817.ips` (the NSWindow over-release fixed in `f0f3195`).

## Onboarding

- Browser companion and coding agent are **optional extras** (`SetupCapability.isOptional`). They are never required by `SetupReadiness.canFinish`; failures show "Set up later" and do not disable Continue. Both remain in Settings.
- Required checks unchanged and still real: Accessibility, Automation, Screen Recording (if visual help enabled), and for voice: Gemini key, Free-tier test, Live test, microphone, speaker confirmation.
- Checks screen: progress bar, phase titles (Preparing / Checking your Mac / Almost ready / You're ready. Meet Thozha.), one primary card for the next step with plain-language instructions, grouped "Required" and "Optional extras" lists, per-row buttons and capability toggles behind "Show details". Auto-verification and auto-resume on app activation unchanged.

## Evidence (candidate build, real Gemini planner, disposable fixtures)

| Check | Result |
|---|---|
| Swift suite | 439/439 |
| Browser extension tests (Node + Python) | pass |
| Held-out native objectives round 1 | replace/save ✔, follow-up append ✔, cancellation ✔; Calculator area hit step budget (honestly reported, not false success) |
| Held-out native objectives round 2 | 4/4 ✔ incl. Calculator 391 independently read from display |
| Onboarding checks (3 rounds) | Accessibility ✔, visual help ✔ |
| UI lifecycle smoke | passed |
| Spotlight folder lookup | nested disposable folder found by exact-name query |

## Not verified by automation (needs Vijay)

- Fresh-profile walkthrough of the new checks screen by eye; partial-setup recovery; skipping browser/coding.
- Amazon search in Dia/Safari through the new planner path (live third-party site; not exercised automatically).
- Voice: mic, speaker, EN/Tamil/Tanglish, wake word, barge-in, ambient rejection.
- Dynamic Island visual states.

## Distribution

Locally signed, no Developer ID, not notarized; Gatekeeper rejects. External distribution blocked (₹0 budget).
