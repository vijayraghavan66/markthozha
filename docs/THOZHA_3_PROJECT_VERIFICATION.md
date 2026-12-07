# Project generation and independent verification

Thozha keeps project generation separate from acceptance. Codex writes only to
a new approved project workspace. A separate verifier turn copies the candidate
files into a fresh temporary workspace and runs only a fixed profile command.
The verifier records the actual `command_execution` event from Codex JSONL; it
does not trust the model's final prose as proof of success. A candidate is
rejected if any source hash changes during verification.

## Supported checks

| Profile | Acceptance command | What a pass means | Limits |
|---|---|---|---|
| Static HTML/CSS/JS | Local preview server and source checks | The files are served over loopback; browser behavior still needs explicit browser acceptance | No package install, server-side code, external APIs, or publish |
| Python + pytest | Fixed `pytest` command, using an already-installed interpreter | Candidate tests completed with exit code 0 in the Codex workspace-only sandbox | Requires test files and pytest already installed; no dependencies are installed |
| Node.js | Node's built-in `node --test` | Built-in test suite completed with exit code 0 in the Codex workspace-only sandbox | No npm dependency installation; tests requiring packages not in the source are expected to fail |
| TypeScript | Existing global `tsc --noEmit --project tsconfig.json` | The compiler type-check completed with exit code 0 | No emitted build, runtime test, or React application acceptance |

React, full-stack, Java, and Android projects remain source drafts unless a
separate profile with controlled dependencies and real build acceptance is
added. `node_modules`, virtual environments, repository metadata, environment
files, and credential-like files are not copied into the verifier workspace.

## Sandbox boundary

Both executable test profiles use a separate authenticated Codex CLI invocation
with `workspace-write`, explicit `workspace_only` filesystem permission, and
network access disabled. Only the staged temporary workspace is writable.
Thozha adds CPU-time, file-size, open-file, timeout, candidate-size, file-count,
and output limits. Node also has a 1 GiB V8 heap cap. macOS has no hard process
memory cap in this implementation; therefore, Python/Node execution is limited
to generated code that has already been reviewed by the user and remains
marked as sandbox-verified, not security-proof. The app fails closed if the CLI,
the requested test toolchain, or tests are unavailable.

The host does not directly run generated project code. No package manager
install command is part of the verifier. The user's signed-in Codex CLI
authenticates the verifier request; no API key is added to project files.

## Acceptance evidence

Disposable projects were independently checked on the development Mac:

- Python: `pytest` command event completed with exit code 0; 2 candidate files
  staged; source SHA-256 remained unchanged; verifier took about 14.5 seconds.
- Node: built-in `node --test` command event completed with exit code 0; 2
  candidate files staged; source SHA-256 remained unchanged; verifier took
  about 12.4 seconds.

These are verifier backend integration checks, not a complete application
build, full dependency-resolution test, or a claim that the user's next project
has passed. For each generated project, the running Thozha app must report the
actual outcome and provide its preview/artifacts.
