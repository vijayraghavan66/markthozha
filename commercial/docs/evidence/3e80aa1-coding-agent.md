# 3e80aa1 coding-agent evidence (automated integration: real Codex CLI 0.177.3, real files, disposable dirs under $TMPDIR)
Classification: AUTOMATED INTEGRATION via `ThozhaAcceptance coding` (same `CodingAgent` code the app uses). NOT signed-app, NOT voice.
| case | state | wall | first progress | independent checks |
|---|---|---|---|---|
| build Python word counter | done | 31 s | 6 s | 3 files created; py_compile OK; unittest 4 tests passed |
| build static site | done | 86 s | 6 s | index.html + style.css; HTML entry valid |
| fix seeded bug (a-b → a+b) | done | 21 s | 5 s | calc.py now `return a + b`; unittest passed |
| cancel at 12 s | cancelled | 17 s | 6 s | process tree of 5 pids; 0 alive 4 s after cancel |
Earlier run found a verifier bug (/private symlink path mangling) → fixed before this run.
