# Release blockers (commercial sale is NOT cleared)

| # | Blocker | Owner | Status |
|---|---|---|---|
| 1 | Clean-room separation: the same agent wrote specs and code and has seen the restricted personal edition. The provenance gate shows no textual overlap, but this is **not** a clean-room process. Independent review or re-implementation by someone without access is required, or written permission from the Mark LVIII author. | Vijay / counsel | open |
| 2 | Legal review of licensing matrix, terms, privacy policy | counsel | open |
| 3 | Employment-contract check for side work / IP | Vijay | open |
| 4 | Apple Developer Program (Developer ID + notarisation) | Vijay (US$99/yr) | open |
| 5 | Wake word "Hey Thozha" — no cleared model; explicit activation only | engineering | open |
| 6 | Production licence key pair generated offline (sandbox key only today) | Vijay | open |
| 7 | Live payment provider account and authorisation | Vijay | open |
| 8 | Real-app, real-API, clean-machine acceptance | engineering | open |

## Keychain prompt per local rebuild (P0 follow-up)
The self-signed "Thozha 3.0 Local Code Signing" certificate has no Apple Team ID, so macOS
records Keychain access by the binary's cdhash (`partition_id: cdhash:…`). Every rebuild has a
new cdhash, so the first credential read after each rebuild asks once ("Always Allow").
In-process caching (`CachedSecretStore`) removes the repeated prompts within a session.
A Developer ID certificate (Team ID → `teamid:` partition) removes the per-rebuild prompt.
