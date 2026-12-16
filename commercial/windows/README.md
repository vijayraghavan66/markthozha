# Thozha for Windows (Beta 2) — build on a Windows 11 x64 machine

Source only; **never compiled yet** (no .NET SDK on the authoring Mac). Expect to fix compile errors on first build.

## Prerequisites (install manually)
Rust + MSVC target, Visual Studio Build Tools (C++), .NET 8 SDK, Inno Setup 6.

## Build
```powershell
powershell -ExecutionPolicy Bypass -File commercial\windows\build.ps1
```
Output: `commercial\windows\dist\Thozha-Beta2-Setup.exe` (unsigned). Quick dev loop:
```powershell
cd commercial\core-rs; cargo build --release --target x86_64-pc-windows-msvc
copy target\x86_64-pc-windows-msvc\release\thozha_core.dll ..\windows\Thozha.Windows\native\
cd ..\windows\Thozha.Windows; dotnet run -c Release
```

## Architecture
All planning, routing, authorization, memory, scheduling, voice state, tasks and verification are in the shared Rust core
(`thozha_core.dll`, JSON ABI v1). C# only does: UI Automation, screen capture + OCR, SendInput + takeover hooks, WASAPI audio,
window/app/file/process ops, DPAPI, tray/hotkeys/startup, Gemini Live socket, MCP/Codex/browser launch.

## Known gaps (see BETA2_COMPLETION_MATRIX.md)
- Screen capture uses GDI `CopyFromScreen`, not Windows Graphics Capture (WGC); swap in `Windows.Graphics.Capture` for per-window / DRM-safe capture.
- Browser DOM companion (Chrome extension + native host) is macOS-only today; Windows opens URLs and uses UI Automation/visual.
- No app icon (`Assets\thozha.ico`) supplied; the csproj tolerates its absence.
- Windows has no public thermal API; "thermal" derives from battery-saver state.
