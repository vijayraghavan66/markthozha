# Provider data-flow audit (source-level, f6a9b98 + this checkpoint)

Status legend: SOURCE = read/changed in source; TESTED = covered by isolated tests; LIVE = not performed (managed host, no GUI/mic/screen).

| Data | Leaves device? | Path | Controls | Evidence |
|---|---|---|---|---|
| Raw DOM | No | Observer → BrowserContextStore (local) | Only bounded semantic elements stored; hidden content counted, never labelled | TESTED |
| Semantic page context | Yes, to the selected live provider only | Store → Gemini Live `[browser context]` messages (coalesced, rate-limited) | BrowserAccessPolicy (private/excluded/no consent => nothing), labels scrubbed (emails, digit runs, tokens), instruction-like text neutralised, marked untrusted | TESTED |
| Supervisor browser summary | Yes, to the task's provider | Short summary only when policy permits | Same policy | TESTED |
| Field values / passwords / OTP / card | Never | Page script never reads values; sensitive fields flagged without label; upload/interact refuse them | | TESTED (Chromium runtime) |
| Screenshots (`look`) | Yes, one image, once | Explicit user approval each time; refused on sensitive/private/excluded pages; not stored | | SOURCE |
| Microphone | To the live provider while a session is active | Existing mic gate; not touched here | | LIVE not run |
| Uploads | Only the approved file's name/outcome reach the model | Home-folder only; credential/key paths, symlink escapes, >20 MB refused; per-file approval | | TESTED |
| Downloads | Local only | Status reported to model as names/state | | SOURCE |
| Logs | No page content logged | Only frame-pacing summary and curl status codes use NSLog; no URL/text/credential logging found in browser code | | SOURCE (grep) |
| URLs | Query and fragment stripped in store | | | TESTED |
| Policy changes | Native UI only | Page messages cannot alter BrowserAccessPolicy | | TESTED |

Defects found/fixed this pass: cancelling a paused or queued task left it paused and resumable with its checkpoint (could be re-run); a cancelled/finished task could be rescheduled by `resume`. Both fixed and tested.
Residual: microphone/memory/provider paths were reviewed only where unchanged since earlier audits; live verification is pending the VM phase.
