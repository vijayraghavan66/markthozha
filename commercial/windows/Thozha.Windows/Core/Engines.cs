using System.Diagnostics;
using System.Text;
using System.Text.Json.Nodes;
using Thozha.Adapters;

namespace Thozha.Core;

/// <summary>Browser: opens http(s) URLs in the default browser. DOM-level automation requires the
/// browser companion extension (macOS native-messaging host today); on Windows the router reports
/// browserCompanion as unavailable, so page interaction falls to UI Automation / visual.</summary>
public sealed class BrowserEngine
{
    public string Navigate(string url)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var u) || (u.Scheme != "https" && u.Scheme != "http")) throw new Exception("only http(s) URLs may be opened");
        Process.Start(new ProcessStartInfo(u.ToString()) { UseShellExecute = true });
        return "opened " + u.Host;
    }
}

/// <summary>File operations. Every path is confined by the shared core (symlink/traversal safe) first.</summary>
public sealed class FileEngine
{
    private readonly SystemAdapter _sys; private readonly Func<string[]> _roots;
    public FileEngine(SystemAdapter sys, Func<string[]> roots) { _sys = sys; _roots = roots; }
    private string Confine(string p)
    {
        var arr = new JsonArray(_roots().Select(r => (JsonNode)r).ToArray());
        var r = CoreBridge.Call("confine", CoreBridge.Obj(("path", p), ("roots", arr)));
        if (r["allowed"]?.GetValue<bool>() != true) throw new Exception("path denied: " + r["why"]?.GetValue<string>());
        return r["path"]!.GetValue<string>();
    }
    /// <summary>target: "read|list|write|move|trash|reveal|open &lt;path&gt; [-> &lt;dest&gt;]"; text: write content.</summary>
    public string Run(string target, string text)
    {
        var parts = target.Split(' ', 2, StringSplitOptions.RemoveEmptyEntries); if (parts.Length < 2) throw new Exception("file target needs: <verb> <path>");
        var verb = parts[0].ToLowerInvariant(); var arg = parts[1];
        switch (verb)
        {
            case "read": return _sys.ReadText(Confine(arg));
            case "list": return string.Join("\n", _sys.List(Confine(arg)));
            case "write": _sys.WriteText(Confine(arg), text); return "written";
            case "trash": _sys.Trash(Confine(arg)); return "moved to Recycle Bin";
            case "reveal": _sys.Reveal(Confine(arg)); return "revealed";
            case "open": Process.Start(new ProcessStartInfo(Confine(arg)) { UseShellExecute = true }); return "opened";
            case "move":
                var sp = arg.Split("->", 2, StringSplitOptions.TrimEntries); if (sp.Length != 2) throw new Exception("move needs 'src -> dest'");
                _sys.Move(Confine(sp[0]), Confine(sp[1])); return "moved";
            default: throw new Exception("unknown file verb " + verb);
        }
    }
}

/// <summary>Minimal stdio MCP client (JSON-RPC 2.0, newline framing) for user-configured servers in
/// %APPDATA%\Thozha\mcp.json: {"servers":{"name":{"command":"...","args":[...]}}}. Target "server.tool".</summary>
public sealed class McpEngine
{
    private readonly string _cfg = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Thozha", "mcp.json");
    public int ToolCount => Servers().Count;
    private Dictionary<string, (string Cmd, string[] Args)> Servers()
    {
        var d = new Dictionary<string, (string, string[])>();
        try
        {
            if (!File.Exists(_cfg)) return d;
            var j = JsonNode.Parse(File.ReadAllText(_cfg))!["servers"]!.AsObject();
            foreach (var (k, v) in j) d[k] = (v!["command"]!.GetValue<string>(), v["args"]?.AsArray().Select(a => a!.GetValue<string>()).ToArray() ?? Array.Empty<string>());
        }
        catch { }
        return d;
    }
    public string Call(string target, string argsJson)
    {
        var t = target.Replace("mcp:", ""); var dot = t.IndexOf('.'); if (dot < 0) throw new Exception("mcp target must be server.tool");
        var srv = t[..dot]; var tool = t[(dot + 1)..];
        if (!Servers().TryGetValue(srv, out var s)) throw new Exception("MCP server not configured: " + srv);
        var psi = new ProcessStartInfo(s.Cmd) { RedirectStandardInput = true, RedirectStandardOutput = true, UseShellExecute = false, CreateNoWindow = true };
        foreach (var a in s.Args) psi.ArgumentList.Add(a);
        using var p = Process.Start(psi)!;
        string Rpc(int id, string method, JsonNode pr)
        {
            var req = new JsonObject { ["jsonrpc"] = "2.0", ["id"] = id, ["method"] = method, ["params"] = pr };
            p.StandardInput.WriteLine(req.ToJsonString()); p.StandardInput.Flush();
            var deadline = DateTime.UtcNow.AddSeconds(30);
            while (DateTime.UtcNow < deadline)
            {
                var lt = p.StandardOutput.ReadLineAsync(); if (!lt.Wait(30000)) break; var line = lt.Result; if (line == null) break;
                var o = JsonNode.Parse(line); if (o?["id"]?.GetValue<int>() != id) continue;
                if (o["error"] != null) throw new Exception(o["error"]!["message"]?.GetValue<string>() ?? "mcp error");
                return o["result"]?.ToJsonString() ?? "";
            }
            throw new Exception("mcp timeout");
        }
        try
        {
            Rpc(1, "initialize", new JsonObject { ["protocolVersion"] = "2024-11-05", ["capabilities"] = new JsonObject(), ["clientInfo"] = new JsonObject { ["name"] = "thozha", ["version"] = "0.2" } });
            p.StandardInput.WriteLine("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}");
            JsonNode args = string.IsNullOrWhiteSpace(argsJson) ? new JsonObject() : JsonNode.Parse(argsJson)!;
            var r = Rpc(2, "tools/call", new JsonObject { ["name"] = tool, ["arguments"] = args });
            return r.Length > 8000 ? r[..8000] : r;
        }
        finally { try { p.Kill(true); } catch { } }
    }
}

/// <summary>Codex delegation via the user's installed Codex CLI (`codex exec`), confined to the work dir.</summary>
public sealed class CodexEngine
{
    public static string Find()
    {
        foreach (var dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';'))
            foreach (var n in new[] { "codex.cmd", "codex.exe" }) { try { var p = Path.Combine(dir, n); if (File.Exists(p)) return p; } catch { } }
        return null;
    }
    public bool Available => Find() != null;
    public string Delegate(string prompt, string cwd)
    {
        var exe = Find() ?? throw new Exception("Codex CLI is not installed");
        var psi = new ProcessStartInfo(exe) { WorkingDirectory = cwd, RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false, CreateNoWindow = true };
        foreach (var a in new[] { "exec", "--sandbox", "workspace-write", prompt }) psi.ArgumentList.Add(a);
        using var p = Process.Start(psi)!;
        var o = p.StandardOutput.ReadToEndAsync(); p.StandardError.ReadToEndAsync();
        if (!p.WaitForExit(15 * 60_000)) { try { p.Kill(true); } catch { } throw new Exception("Codex timed out"); }
        if (p.ExitCode != 0) throw new Exception("Codex exited " + p.ExitCode);
        var t = o.Result; return t.Length > 6000 ? t[^6000..] : t;
    }
}

/// <summary>Local model discovery through Ollama (loopback only; enforced by the core).</summary>
public static class LocalModels
{
    public static string[] List()
    {
        try { var r = CoreBridge.Call("localModels"); return r["models"]!.AsArray().Select(m => m!.GetValue<string>()).ToArray(); } catch { return Array.Empty<string>(); }
    }
}
