# Thozha 5.5.1 — Release Notes

- Tag: `v5.5.1` (annotated)
- Release branch: `release/5.5` (stable, fixes only)
- Development branch for new features: `develop`
- Historical development branch (preserved, unchanged): `thozha-5.0-ambient`
- Code checkpoint: `102c1d4` (5.5.1 latency work). This release adds documentation only on top of it.
- User-accepted rollback baseline: `4750063` (5.5)
- Remote: `markthozha` (https://github.com/vijayraghavan66/markthozha). Never push to `origin` (upstream Mark-LVIII).

## Release acceptance evidence

| Check | Result |
|---|---|
| Full regression suite (`tools/run_tests.sh`) | 107/107 modules passed |
| Installed app `~/Applications/Thozha.app` | Built from `102c1d4` (binary 09:30:14, commit 09:29:53, 12 Dec) |
| Bundle ID | `com.vijay.thozha3` |
| Signing authority | `Thozha 3.0 Local Code Signing` |
| Running process | Launched cleanly; ~10% CPU, ~120 MB RSS after ~4 min |
| Crash reports | None newer than 11 Dec 22:20 (before this build) |
| 5.5 live desktop acceptance | 10/10, accepted by Vijay |
| 5.5.1 measured acceptance | 14/14 independently verified (`docs/verification/5.5.1-*.json`) |

## What is in this release

- **5.0** Ambient Dynamic Island (notch geometry, Rim glow, horizontal activity, single agent icon, in-island navigation).
- **5.1** Multiple persistent conversations, global memory and instructions, conflict resolution with version history, Activity ownership labels.
- **5.4 / 5.4.1** Speech gate, in-app Microphone settings and meter, audio diagnostics tool; unified configurable identity (`core/identity.py`); Codex jobs visible in the task store.
- **5.5** Generalized desktop intelligence: menu-bar commands, objective state and trace, recovery rules, per-conversation follow-ups, background objectives.
- **5.5.1** Stage profiling, bounded multi-step plans with fresh rebinding, native postconditions, adaptive planner effort. ~29% less total time; ~0.2 s between steps planned together.
- Android companion source and conversation-sync endpoints are preserved but deferred.

## Installation

```bash
cd ~/Projects/Thozha-3.0
git checkout v5.5.1          # or: git checkout release/5.5
./tools/run_tests.sh         # expect: modules passed=107 failed=0
./tools/install_thozha_app.sh
```

The installer signs with the existing `Thozha 3.0 Local Code Signing` identity and keeps bundle ID `com.vijay.thozha3`, so macOS permissions (Accessibility, Microphone, Screen Recording) carry over. It does not touch `config/api_keys.json`, `memory/`, conversations, learned workflows or pairings; these live outside the bundle and are git-ignored.

## Rollback

To 5.5 (user-accepted baseline):

```bash
cd ~/Projects/Thozha-3.0
git stash -u                 # only if you have uncommitted work
git checkout 4750063
./tools/install_thozha_app.sh
```

Back to the release afterwards: `git checkout release/5.5 && ./tools/install_thozha_app.sh`.

User data is not versioned with the code, so rolling back code does not roll back conversations or memory. 5.5 reads the same data formats as 5.5.1.

## Known limitations

- Single-action desktop objectives still wait ~7 s before the first action (GPT planner latency).
- "Do that again" can take ~35 s and may report `unverified` even though it worked.
- Finder "new folder" and some TextEdit toggles report `unverified` despite succeeding (few native signals to check).
- Refusing risky objectives (e.g. Move to Trash) can take ~100 s of exploration before refusing; nothing is changed.
- Browser page actions run through the separate browser tool, not the 5.5 objective loop.
- Speech gate is energy-based: keyboard bursts can open it. Tamil/Tanglish accuracy with your voice is not yet verified.
- Not yet verified by voice in the installed app: chat-switch identity persistence, island display during live agent work, results filed into the originating chat.
- No extended (multi-hour) stability run has been performed.

## Branching model from this release

- `release/5.5`: stable. Only verified fixes, each followed by the full suite and a patch tag (`v5.5.2`, ...).
- `develop`: all new features (Thozha Pointer, Teach Mode, ...). Merged into a new `release/x.y` branch only after acceptance.
- Local `main` is the upstream Mark-LVIII mirror (`87ae1c6`, checked out in `~/Projects/Mark-LVIII`) and was deliberately left untouched.
