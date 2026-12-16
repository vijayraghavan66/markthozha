using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Win32;
using static Thozha.Adapters.Win32;

namespace Thozha.Adapters;

public sealed record WindowInfo(long Handle, string Title, string Process, int Pid, int X, int Y, int W, int H);

/// <summary>Window management, application discovery/launch, files, processes, credential storage,
/// startup registration and capability detection.</summary>
public sealed class SystemAdapter
{
    public List<WindowInfo> Windows()
    {
        var r = new List<WindowInfo>(); var own = Environment.ProcessId;
        EnumWindows((h, _) =>
        {
            if (!IsWindowVisible(h)) return true;
            int len = GetWindowTextLength(h); if (len == 0) return true;
            var sb = new StringBuilder(len + 1); GetWindowText(h, sb, sb.Capacity);
            GetWindowThreadProcessId(h, out var pid); if (pid == own) return true;
            GetWindowRect(h, out var rc);
            string name = "?"; try { name = Process.GetProcessById((int)pid).ProcessName; } catch { }
            r.Add(new WindowInfo(h.ToInt64(), sb.ToString(), name, (int)pid, rc.Left, rc.Top, rc.Right - rc.Left, rc.Bottom - rc.Top));
            return true;
        }, IntPtr.Zero);
        return r;
    }
    public bool Focus(string titleOrProcess)
    {
        var w = Windows().FirstOrDefault(x => x.Title.Contains(titleOrProcess, StringComparison.OrdinalIgnoreCase) || x.Process.Equals(titleOrProcess, StringComparison.OrdinalIgnoreCase));
        if (w == null) return false;
        var h = new IntPtr(w.Handle); if (IsIconic(h)) ShowWindow(h, 9);
        return SetForegroundWindow(h);
    }
    public bool Minimize(string t) { var w = Find(t); return w != null && ShowWindow(new IntPtr(w.Handle), 6); }
    public bool Maximize(string t) { var w = Find(t); return w != null && ShowWindow(new IntPtr(w.Handle), 3); }
    public bool Close(string t) { var w = Find(t); return w != null && PostMessage(new IntPtr(w.Handle), 0x10, IntPtr.Zero, IntPtr.Zero); }
    public bool Move(string t, int x, int y, int w, int h) { var f = Find(t); return f != null && MoveWindow(new IntPtr(f.Handle), x, y, w, h, true); }
    private WindowInfo Find(string t) => Windows().FirstOrDefault(x => x.Title.Contains(t, StringComparison.OrdinalIgnoreCase) || x.Process.Equals(t, StringComparison.OrdinalIgnoreCase));

    // ---- application discovery / launch (Start Menu shortcuts + App Paths) ----
    public Dictionary<string, string> Apps()
    {
        var d = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var root in new[] { Environment.GetFolderPath(Environment.SpecialFolder.CommonStartMenu), Environment.GetFolderPath(Environment.SpecialFolder.StartMenu) })
        {
            if (!Directory.Exists(root)) continue;
            foreach (var f in Directory.EnumerateFiles(Path.Combine(root, "Programs"), "*.lnk", SearchOption.AllDirectories))
                d[Path.GetFileNameWithoutExtension(f)] = f;
        }
        return d;
    }
    public bool Launch(string name)
    {
        var apps = Apps();
        var hit = apps.FirstOrDefault(a => a.Key.Equals(name, StringComparison.OrdinalIgnoreCase));
        if (hit.Key == null) hit = apps.FirstOrDefault(a => a.Key.Contains(name, StringComparison.OrdinalIgnoreCase));
        if (hit.Key != null) { Process.Start(new ProcessStartInfo(hit.Value) { UseShellExecute = true }); return true; }
        try { Process.Start(new ProcessStartInfo(name) { UseShellExecute = true }); return true; } catch { return false; }
    }
    public bool CloseProcess(string name)
    {
        bool any = false; var own = Environment.ProcessId;
        foreach (var p in Process.GetProcessesByName(name)) { if (p.Id == own) continue; try { any |= p.CloseMainWindow(); } catch { } }
        return any;
    }

    // ---- files (confinement is decided by the core `confine` op before these are called) ----
    public string ReadText(string path, int max = 20000) { using var s = File.OpenText(path); var b = new char[max]; int n = s.Read(b, 0, max); return new string(b, 0, n); }
    public void WriteText(string path, string text) { Directory.CreateDirectory(Path.GetDirectoryName(path)!); File.WriteAllText(path, text); }
    public void Move(string from, string to) { if (Directory.Exists(from)) Directory.Move(from, to); else File.Move(from, to, false); }
    public void Trash(string path)
    {
        // Recycle Bin (recoverable) rather than permanent delete.
        if (Directory.Exists(path)) Microsoft.VisualBasic.FileIO.FileSystem.DeleteDirectory(path, Microsoft.VisualBasic.FileIO.UIOption.OnlyErrorDialogs, Microsoft.VisualBasic.FileIO.RecycleOption.SendToRecycleBin);
        else Microsoft.VisualBasic.FileIO.FileSystem.DeleteFile(path, Microsoft.VisualBasic.FileIO.UIOption.OnlyErrorDialogs, Microsoft.VisualBasic.FileIO.RecycleOption.SendToRecycleBin);
    }
    public void Reveal(string path) => Process.Start("explorer.exe", $"/select,\"{path}\"");
    public string[] List(string dir) => Directory.EnumerateFileSystemEntries(dir).Take(200).ToArray();

    /// <summary>Runs a command via PowerShell without a profile. Output is bounded. Caller has passed the core shell policy.</summary>
    public (int Code, string Output) Shell(string command, string cwd, int timeoutMs = 60000)
    {
        var psi = new ProcessStartInfo("powershell.exe", "-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command -")
        { RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = cwd };
        using var p = Process.Start(psi)!;
        p.StandardInput.WriteLine(command); p.StandardInput.Close();
        var o = p.StandardOutput.ReadToEndAsync(); var e = p.StandardError.ReadToEndAsync();
        if (!p.WaitForExit(timeoutMs)) { try { p.Kill(true); } catch { } return (-1, "timed out"); }
        var text = (o.Result + e.Result); if (text.Length > 8000) text = text[..8000];
        return (p.ExitCode, text);
    }

    // ---- credentials: DPAPI (current user) in %LOCALAPPDATA%\Thozha\secrets ----
    private static string SecretsDir => Directory.CreateDirectory(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Thozha", "secrets")).FullName;
    public static void SaveSecret(string name, string value) => File.WriteAllBytes(Path.Combine(SecretsDir, Safe(name)), ProtectedData.Protect(Encoding.UTF8.GetBytes(value), Encoding.UTF8.GetBytes("thozha.v1"), DataProtectionScope.CurrentUser));
    public static string LoadSecret(string name)
    {
        var p = Path.Combine(SecretsDir, Safe(name)); if (!File.Exists(p)) return null;
        try { return Encoding.UTF8.GetString(ProtectedData.Unprotect(File.ReadAllBytes(p), Encoding.UTF8.GetBytes("thozha.v1"), DataProtectionScope.CurrentUser)); } catch { return null; }
    }
    public static void DeleteSecret(string name) { var p = Path.Combine(SecretsDir, Safe(name)); if (File.Exists(p)) File.Delete(p); }
    private static string Safe(string n) => string.Concat(n.Where(char.IsLetterOrDigit)) + ".bin";

    // ---- startup (HKCU Run: per-user, no elevation) ----
    public static bool StartupEnabled { get { using var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run"); return k?.GetValue("Thozha") != null; } }
    public static void SetStartup(bool on)
    {
        using var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run", true)!;
        if (on) k.SetValue("Thozha", $"\"{Environment.ProcessPath}\" --background"); else k.DeleteValue("Thozha", false);
    }

    // ---- resources for the core scheduler/router ----
    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential, CharSet = System.Runtime.InteropServices.CharSet.Auto)]
    private struct MEMSTATUS { public uint len, load; public ulong totalPhys, availPhys, totalPage, availPage, totalVirt, availVirt; }
    [System.Runtime.InteropServices.DllImport("kernel32.dll")] private static extern bool GlobalMemoryStatusEx(ref MEMSTATUS m);
    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)] private struct PWR { public byte ac, flag, pct, saver, rsv; public uint life, full; }
    [System.Runtime.InteropServices.DllImport("kernel32.dll")] private static extern bool GetSystemPowerStatus(out PWR p);
    public static (double PhysicalGB, double FreeGB) Memory()
    {
        var m = new MEMSTATUS { len = (uint)System.Runtime.InteropServices.Marshal.SizeOf<MEMSTATUS>() }; GlobalMemoryStatusEx(ref m);
        return (m.totalPhys / 1073741824.0, m.availPhys / 1073741824.0);
    }
    /// <summary>0 nominal, 1 fair (battery saver), 2 serious (battery saver on low charge). Windows exposes no thermal API without elevation.</summary>
    public static byte Thermal()
    {
        if (!GetSystemPowerStatus(out var p)) return 0;
        if (p.saver == 1 && p.ac == 0 && p.pct < 20) return 2;
        return (byte)(p.saver == 1 ? 1 : 0);
    }
}
