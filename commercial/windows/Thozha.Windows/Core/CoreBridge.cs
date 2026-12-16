using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Thozha.Core;

/// <summary>Stable C ABI (protocol v1) to the shared Rust core. One JSON envelope in, one out.
/// All planning, routing, authorization, memory, scheduling, voice state and task lifecycle live in
/// the core; this class only marshals.</summary>
public static class CoreBridge
{
    [DllImport("thozha_core", CallingConvention = CallingConvention.Cdecl)] private static extern uint thozha_core_protocol_version();
    [DllImport("thozha_core", CallingConvention = CallingConvention.Cdecl)] private static extern IntPtr thozha_core_call(byte[] request);
    [DllImport("thozha_core", CallingConvention = CallingConvention.Cdecl)] private static extern void thozha_core_free(IntPtr p);

    public const uint ExpectedProtocol = 1;
    public static void EnsureCompatible()
    {
        var v = thozha_core_protocol_version();
        if (v != ExpectedProtocol) throw new InvalidOperationException($"Core protocol {v} != expected {ExpectedProtocol}");
    }

    /// <summary>Calls an op. Throws CoreException when the core reports ok:false.</summary>
    public static JsonObject Call(string op, JsonObject args = null)
    {
        var req = args ?? new JsonObject();
        req["v"] = 1; req["op"] = op;
        var bytes = Encoding.UTF8.GetBytes(req.ToJsonString() + "\0");
        var p = thozha_core_call(bytes);
        try
        {
            var s = Marshal.PtrToStringUTF8(p) ?? "{}";
            var o = JsonNode.Parse(s)!.AsObject();
            if (o["ok"]?.GetValue<bool>() != true) throw new CoreException(o["error"]?.GetValue<string>() ?? "core error");
            return o;
        }
        finally { thozha_core_free(p); }
    }

    public static JsonObject Obj(params (string, JsonNode)[] kv)
    {
        var o = new JsonObject();
        foreach (var (k, v) in kv) o[k] = v;
        return o;
    }
}

public sealed class CoreException : Exception { public CoreException(string m) : base(m) { } }
