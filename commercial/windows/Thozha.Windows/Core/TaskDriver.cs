using System.Text.Json.Nodes;
using Thozha.Adapters;

namespace Thozha.Core;

/// <summary>Host side of the shared Rust task engine. The core plans, gates, routes, verifies and
/// recovers; this driver performs OS work (observe / execute with a named engine) and feeds results
/// back. No planning or policy logic lives here.</summary>
public sealed class TaskDriver
{
    private readonly Services _s;
    public TaskDriver(Services s) { _s = s; }
    public event Action<string, string> Progress; // taskId, text
    public Func<string, Task<bool>> RequestApproval; // why -> approved (secure desktop dialog)

    public async Task<string> RunAsync(string id, string objective, bool heavy, string resumeCheckpoint = null, CancellationToken ct = default)
    {
        if (!_s.Input.TryAcquire(id)) return "Another agent currently controls the mouse and keyboard.";
        _s.Input.UserTakeover += OnTakeover;
        void OnTakeover() { CoreBridge.Call("enginePause", CoreBridge.Obj(("id", id), ("on", true))); Progress?.Invoke(id, "Paused: you took over."); }
        try
        {
            var start = CoreBridge.Obj(("id", id), ("objective", objective), ("mode", _s.Mode), ("config", _s.ProviderConfig()), ("env", _s.Env()), ("heavy", heavy));
            if (resumeCheckpoint != null) start["resume"] = resumeCheckpoint;
            var cmd = await Task.Run(() => CoreBridge.Call("engineStart", start), ct);
            while (true)
            {
                ct.ThrowIfCancellationRequested();
                var c = cmd["cmd"]?.GetValue<string>();
                if (cmd["say"]?.GetValue<string>() is { Length: > 0 } say) Progress?.Invoke(id, say);
                JsonObject input;
                switch (c)
                {
                    case "observe": input = CoreBridge.Obj(("observation", await ObserveAsync())); break;
                    case "execute": input = CoreBridge.Obj(("result", await ExecuteAsync(cmd))); break;
                    case "approval":
                        var ok = RequestApproval != null && await RequestApproval(cmd["why"]?.GetValue<string>() ?? "Approve this action?");
                        input = CoreBridge.Obj(("approved", ok)); break;
                    case "ask": return cmd["say"]?.GetValue<string>() ?? "I need more information.";
                    case "paused": await Task.Delay(400, ct); input = new JsonObject(); break;
                    case "await": await Task.Delay(300, ct); input = new JsonObject(); break;
                    case "done": return "Done (verified): " + cmd["summary"]?.GetValue<string>();
                    case "unverified": return "I could not verify completion: " + cmd["summary"]?.GetValue<string>();
                    case "blocked": return "Blocked: " + cmd["summary"]?.GetValue<string>();
                    case "cancelled": return "Cancelled: " + cmd["summary"]?.GetValue<string>();
                    default: return "Stopped (" + c + ")";
                }
                cmd = await Task.Run(() => CoreBridge.Call("engineAdvance", CoreBridge.Obj(("id", id), ("input", input))), ct);
            }
        }
        catch (OperationCanceledException) { CoreBridge.Call("taskCancel", CoreBridge.Obj(("id", id))); return "Cancelled."; }
        catch (Exception e) { return "Failed: " + e.Message; }
        finally { _s.Input.UserTakeover -= OnTakeover; _s.Input.Release(id); try { CoreBridge.Call("engineDiscard", CoreBridge.Obj(("id", id))); } catch { } }
    }

    /// <summary>Observation = UI Automation tree + on-device OCR text of the foreground, with sensitive text scrubbed by the core.</summary>
    private async Task<string> ObserveAsync()
    {
        var tree = await Task.Run(() => _s.Automation.Snapshot());
        string ocr = "";
        try
        {
            var (png, _) = _s.Screen.Capture();
            var lines = await _s.Screen.OcrAsync(png);
            ocr = string.Join("\n", lines.Take(80).Select(l => l.Text));
        }
        catch { }
        var raw = $"Windows: {string.Join("; ", _s.System.Windows().Take(10).Select(w => w.Process + ":" + w.Title))}\n{tree}\nOCR:\n{ocr}";
        return CoreBridge.Call("scrub", CoreBridge.Obj(("text", raw)))["text"]!.GetValue<string>();
    }

    private async Task<JsonObject> ExecuteAsync(JsonObject cmd)
    {
        var engine = cmd["engine"]!.GetValue<string>(); var step = cmd["step"]!.AsObject();
        string Get(string k) => step[k]?.GetValue<string>() ?? "";
        try
        {
            var detail = await Task.Run(() => Dispatch(engine, Get("intent"), Get("target"), Get("app"), Get("text")));
            return CoreBridge.Obj(("ok", true), ("detail", detail));
        }
        catch (Exception e) { return CoreBridge.Obj(("ok", false), ("detail", e.Message)); }
    }

    private string Dispatch(string engine, string intent, string target, string app, string text)
    {
        if (!string.IsNullOrEmpty(app) && intent is not ("shell" or "file" or "mcp" or "code" or "wait" or "read")) _s.System.Focus(app);
        switch (intent)
        {
            case "wait": Thread.Sleep(1000); return "waited";
            case "read": return "read";
            case "key": _s.Input.Chord(string.IsNullOrEmpty(text) ? target : text); return "key sent";
            case "scroll": _s.Input.Scroll(target.Contains("up", StringComparison.OrdinalIgnoreCase) ? 5 : -5); return "scrolled";
            case "shell": { var (code, o) = _s.System.Shell(string.IsNullOrEmpty(text) ? target : text, _s.WorkDir); if (code != 0) throw new Exception($"exit {code}: {o}"); return o; }
            case "navigate": return _s.Browser.Navigate(string.IsNullOrEmpty(text) ? target : text);
            case "file": return _s.Files.Run(target, text);
            case "mcp": return _s.Mcp.Call(target, text);
            case "code": return _s.Codex.Delegate(string.IsNullOrEmpty(text) ? target : text, _s.WorkDir);
            case "window": return WindowOp(target, app, text);
            case "type":
                if (string.IsNullOrWhiteSpace(target)) throw new Exception("typing requires a specific, inspectable target");
                if (engine == "accessibility")
                {
                    var el = _s.Automation.Find(target) ?? throw new Exception("no matching accessibility input");
                    if (_s.Automation.IsPassword(el)) throw new Exception("credential field refused");
                    if (_s.Automation.SetText(el, text)) return "value set";
                    if (!_s.Automation.Focus(el)) throw new Exception("could not focus the verified input");
                }
                else FocusTarget(engine, target);
                var focused = _s.Automation.Focused();
                if (focused == null || _s.Automation.IsPassword(focused)) throw new Exception("could not verify a non-password focused input");
                _s.Input.TypeText(text); return "typed";
            default: return Activate(engine, intent, target);
        }
    }

    private string WindowOp(string target, string app, string text)
    {
        var t = (target + " " + text).ToLowerInvariant(); var a = string.IsNullOrEmpty(app) ? text : app;
        bool ok = t.Contains("minimi") ? _s.System.Minimize(a) : t.Contains("maximi") ? _s.System.Maximize(a) : t.Contains("close") ? _s.System.Close(a) : t.Contains("open") || t.Contains("launch") ? _s.System.Launch(a) : _s.System.Focus(a);
        if (!ok) throw new Exception("window operation found no matching window/app");
        return "window op ok";
    }

    private void FocusTarget(string engine, string target)
    {
        if (engine == "accessibility" && _s.Automation.Find(target) is { } e) { if (_s.Automation.Focus(e)) return; }
        ClickVisual(target);
    }

    private string Activate(string engine, string intent, string target)
    {
        bool right = target.Contains("right-click", StringComparison.OrdinalIgnoreCase) || target.Contains("context menu", StringComparison.OrdinalIgnoreCase);
        int count = target.Contains("double", StringComparison.OrdinalIgnoreCase) ? 2 : 1;
        if (engine == "accessibility")
        {
            var el = _s.Automation.Find(target) ?? throw new Exception("no matching accessibility element");
            if (_s.Automation.IsPassword(el)) throw new Exception("credential field refused");
            if (!right && count == 1 && _s.Automation.Activate(el)) return "invoked via UI Automation";
            var c = _s.Automation.Center(el) ?? throw new Exception("element has no on-screen bounds");
            _s.Input.Click(c.X, c.Y, right, count); return "clicked element center";
        }
        if (engine is "visual" or "localModel") { ClickVisual(target, right, count); return "clicked visually-grounded point"; }
        throw new Exception($"engine {engine} cannot perform {intent}");
    }

    // Visual grounding through the shared core; validates confidence, bounds and staleness before input.
    private void ClickVisual(string target, bool right = false, int count = 1)
    {
        var (png, bounds) = _s.Screen.Capture();
        var fp = ScreenAdapter.Fingerprint(png);
        var g = CoreBridge.Call("ground", CoreBridge.Obj(("mode", _s.Mode), ("config", _s.ProviderConfig()), ("png", Convert.ToBase64String(png)), ("target", target)));
        if (g["found"]?.GetValue<bool>() != true || (g["confidence"]?.GetValue<double>() ?? 0) < 0.5) throw new Exception("visual target not found with sufficient confidence");
        var (png2, _) = _s.Screen.Capture();
        if (ScreenAdapter.Fingerprint(png2) != fp) throw new Exception("screen changed during grounding (stale); re-observing");
        var pt = ScreenAdapter.ToScreen(g["x"]!.GetValue<double>(), g["y"]!.GetValue<double>(), bounds) ?? throw new Exception("coordinate outside display bounds");
        _s.Input.Click(pt.X, pt.Y, right, count);
    }
}
