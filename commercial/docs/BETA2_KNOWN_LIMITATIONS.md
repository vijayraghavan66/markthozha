# Thozha Beta 2 — Known limitations

1. **Not acceptance-tested.** Only unit tests (522 pass, 27 new) and an isolated build were run. No real app, model, browser or microphone was exercised.
2. **Cloud mode still uses the Beta 1 objective engine** for voice/chat desktop requests. The Beta 2 loop runs in Hybrid/Offline modes and from Activity › "Universal objective". Unifying Cloud onto the Beta 2 loop should follow Codex comparison.
3. **Offline voice is not implemented.** Offline mode stops Gemini Live; text input only.
4. **Browser, MCP, Shell and Codex engines** are router slots without Beta 2 executors (they report unavailable / unsupported and the router falls back).
5. **Voice cannot steer Beta 2 loops yet** (no Live tool for amend/pause/cancel). UI controls and Esc/mouse takeover work.
6. **Deixis weights licence unverified.** Do not ship Deixis as a commercial default until confirmed. Users install it themselves via Ollama.
7. **Verification uses the same planner model** (fresh observation, separate prompt). An independent verifier model would be stronger.
8. **Visual typing uses Cmd+A then type** to replace field contents; in non-text targets Cmd+A selects all.
9. **Keyboard events use ANSI key codes**; Freefall's layout-aware lookup was not vendored. Non-ANSI layouts may mistype shortcuts (Unicode text typing is layout-independent).
10. **Takeover monitor** needs Input Monitoring for global events on some macOS versions; without it only the "Stop everything" button and in-app Esc work.
11. **Android approval** is not connected to the Beta 2 gate.
12. Approval for a consequential step is stored for both `.user` and `.plan` origins and consumed on first use; the gate approval key is app|verb|label.
