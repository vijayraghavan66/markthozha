using System.Collections.Concurrent;
using System.Text.Json.Nodes;
using Thozha.Adapters;

namespace Thozha.Core;

/// <summary>Composition root: adapters + engines + persisted state paths. Settings, memory, tasks and
/// the activity log persist in the shared core under %APPDATA%\Thozha.</summary>
public sealed class Services
{
    public readonly string Data = Directory.CreateDirectory(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Thozha")).FullName;
    public readonly InputAdapter Input = new();
    public readonly ScreenAdapter Screen = new();
    public readonly AutomationAdapter Automation = new();
    public readonly SystemAdapter System = new();
    public readonly AudioAdapter Audio = new();
    public readonly BrowserEngine Browser = new();
    public readonly McpEngine Mcp = new();
    public readonly CodexEngine Codex = new();
    public readonly FileEngine Files;
    public readonly TaskDriver Driver;
    public readonly ConcurrentDictionary<string, CancellationTokenSource> Running = new();
    public string WorkDir;
    public string Mode => Setting("mode") ?? "hybrid";

    public Services()
    {
        WorkDir = Directory.CreateDirectory(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "Thozha Workspace")).FullName;
        Files = new FileEngine(System, () => new[] { WorkDir, Environment.GetFolderPath(Environment.SpecialFolder.Desktop), Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads") });
        CoreBridge.EnsureCompatible();
        CoreBridge.Call("settingsLoad", CoreBridge.Obj(("path", Path.Combine(Data, "settings.json")), ("logPath", Path.Combine(Data, "activity.jsonl"))));
        CoreBridge.Call("memLoad", CoreBridge.Obj(("path", Path.Combine(Data, "memory.json")), ("days", Int(Setting("retentionDays"), 90))));
        CoreBridge.Call("taskLoad", CoreBridge.Obj(("path", Path.Combine(Data, "tasks.json"))));
        Driver = new TaskDriver(this);
    }
    private static int Int(string s, int d) => int.TryParse(s, out var v) ? v : d;

    public string Setting(string key) { try { return CoreBridge.Call("settingsGet")["settings"]?[key]?.ToString(); } catch { return null; } }
    public void SetSetting(string key, JsonNode v) => CoreBridge.Call("settingsSet", CoreBridge.Obj(("key", key), ("value", v)));
    public void Log(string kind, string text) { try { CoreBridge.Call("logAppend", CoreBridge.Obj(("kind", kind), ("text", text))); } catch { } }

    /// <summary>Provider credentials come from DPAPI-protected storage, never settings.</summary>
    public JsonObject ProviderConfig() => CoreBridge.Obj(
        ("geminiKey", SystemAdapter.LoadSecret("gemini")), ("openaiKey", SystemAdapter.LoadSecret("openai")),
        ("geminiModel", Setting("geminiModel") ?? "gemini-2.5-flash"), ("openaiModel", Setting("openaiModel") ?? "gpt-5-mini"),
        ("localModel", Setting("localModel")), ("groundModel", Setting("groundModel") ?? Setting("localModel")), ("ollamaHost", Setting("ollamaHost") ?? "http://127.0.0.1:11434"));

    public JsonObject Env()
    {
        var (phys, free) = SystemAdapter.Memory();
        var cfg = ProviderConfig();
        bool local = LocalModels.List().Length > 0;
        return CoreBridge.Obj(("mode", Mode), ("accessibilityGranted", true), ("screenRecordingGranted", true),
            ("browserCompanionConnected", false), ("localRuntimeAvailable", local), ("localGrounderAvailable", local && cfg["groundModel"] != null),
            ("cloudReasoningAvailable", cfg["geminiKey"] != null || cfg["openaiKey"] != null),
            ("codexAvailable", Codex.Available), ("shellAvailable", false),
            ("mcpToolCount", Mcp.ToolCount), ("freeMemoryGb", free));
    }

    /// <summary>Starts a task through the core scheduler (≤ capacity concurrent by memory/power). Returns the task id.</summary>
    public string Submit(string objective, bool heavy, Action<string, string> onDone)
    {
        var id = "t" + Guid.NewGuid().ToString("N")[..10];
        CoreBridge.Call("taskCreate", CoreBridge.Obj(("id", id), ("title", objective.Length > 80 ? objective[..80] : objective)));
        CoreBridge.Call("schedEnqueue", CoreBridge.Obj(("id", id), ("priority", 0)));
        var cts = new CancellationTokenSource(); Running[id] = cts; pending[id] = (objective, heavy, onDone);
        Pump();
        return id;
    }
    private readonly ConcurrentDictionary<string, (string Obj, bool Heavy, Action<string, string> Done)> pending = new();
    private readonly object _pumpLock = new();
    public void Pump()
    {
        lock (_pumpLock)
        {
            var (phys, free) = SystemAdapter.Memory();
            var r = CoreBridge.Call("schedNext", CoreBridge.Obj(("physicalGB", phys), ("freeGB", free), ("thermal", (int)SystemAdapter.Thermal())));
            foreach (var n in r["start"]!.AsArray())
            {
                var id = n!.GetValue<string>(); var p = pending[id]; var cts = Running[id];
                _ = Task.Run(async () =>
                {
                    string result;
                    try { result = await Driver.RunAsync(id, p.Obj, p.Heavy, null, cts.Token); }
                    catch (Exception e) { result = "Failed: " + e.Message; }
                    finally { try { CoreBridge.Call("schedDone", CoreBridge.Obj(("id", id))); } catch (Exception e) { Log("task", $"{id}: scheduler cleanup failed: {e.Message}"); } }
                    try { Log("task", $"{id}: {result}"); p.Done?.Invoke(id, result); }
                    finally
                    {
                        Running.TryRemove(id, out _);
                        pending.TryRemove(id, out _);
                        cts.Dispose();
                        Pump();
                    }
                });
            }
        }
    }
    public void Cancel(string id) { CoreBridge.Call("taskCancel", CoreBridge.Obj(("id", id))); if (Running.TryGetValue(id, out var c)) { try { c.Cancel(); } catch (ObjectDisposedException) { } } }
    public void EmergencyStop() { CoreBridge.Call("stop", CoreBridge.Obj(("on", true))); foreach (var c in Running.Values) { try { c.Cancel(); } catch (ObjectDisposedException) { } } Audio.StopSpeaking(); Audio.FlushPlayback(); Log("security", "Emergency stop"); }
    public void ClearStop() => CoreBridge.Call("stop", CoreBridge.Obj(("on", false)));
}
