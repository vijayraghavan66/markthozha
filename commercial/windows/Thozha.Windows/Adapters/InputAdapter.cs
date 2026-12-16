using System.Runtime.InteropServices;
using static Thozha.Adapters.Win32;

namespace Thozha.Adapters;

/// <summary>SendInput mouse/keyboard with an exclusive foreground lease and user-takeover detection.
/// Genuine (non-injected) user mouse/keyboard events seen by low-level hooks pause the agent.
/// Callers must already have passed the core's authorization gate.</summary>
public sealed class InputAdapter : IDisposable
{
    public event Action UserTakeover;
    private readonly object _lease = new();
    private string _owner;
    private IntPtr _mouseHook, _keyHook;
    private readonly HookProc _mouseProc, _keyProc; // keep delegates alive
    private DateTime _ignoreUntil = DateTime.MinValue;
    private POINT _lastPos;
    public volatile bool Enabled;

    public InputAdapter()
    {
        _mouseProc = MouseHook; _keyProc = KeyHook;
        var mod = GetModuleHandle(null);
        _mouseHook = SetWindowsHookEx(14, _mouseProc, mod, 0);
        _keyHook = SetWindowsHookEx(13, _keyProc, mod, 0);
    }

    public bool TryAcquire(string owner) { lock (_lease) { if (_owner != null && _owner != owner) return false; _owner = owner; Enabled = true; return true; } }
    public void Release(string owner) { lock (_lease) { if (_owner == owner) { _owner = null; Enabled = false; } } }
    public string Owner { get { lock (_lease) return _owner; } }

    private IntPtr MouseHook(int code, IntPtr w, IntPtr l)
    {
        if (code >= 0 && Enabled)
        {
            var d = Marshal.PtrToStructure<MSLLHOOK>(l);
            bool injected = (d.flags & LLMHF_INJECTED) != 0;
            bool move = w.ToInt32() == 0x200;
            if (!injected && DateTime.UtcNow > _ignoreUntil)
            {
                // Real movement beyond jitter, or any real click/wheel, is a takeover.
                if (!move || Math.Abs(d.pt.X - _lastPos.X) + Math.Abs(d.pt.Y - _lastPos.Y) > 12) UserTakeover?.Invoke();
            }
            if (!injected) _lastPos = d.pt;
        }
        return CallNextHookEx(_mouseHook, code, w, l);
    }
    private IntPtr KeyHook(int code, IntPtr w, IntPtr l)
    {
        if (code >= 0 && Enabled)
        {
            var d = Marshal.PtrToStructure<KBLLHOOK>(l);
            if ((d.flags & 0x10) == 0 && DateTime.UtcNow > _ignoreUntil) UserTakeover?.Invoke(); // LLKHF_INJECTED = 0x10
        }
        return CallNextHookEx(_keyHook, code, w, l);
    }

    private void Send(params INPUT[] i)
    {
        _ignoreUntil = DateTime.UtcNow.AddMilliseconds(80);
        if (SendInput((uint)i.Length, i, Marshal.SizeOf<INPUT>()) == 0)
            throw new InvalidOperationException($"SendInput blocked (error {Marshal.GetLastWin32Error()}). The target may be elevated or a secure desktop.");
    }
    private static INPUT Mouse(uint flags, int dx = 0, int dy = 0, uint data = 0) => new() { type = INPUT_MOUSE, u = new InputUnion { mi = new MOUSEINPUT { dx = dx, dy = dy, mouseData = data, dwFlags = flags } } };
    private static INPUT Key(ushort vk, bool up, bool unicode = false, ushort scan = 0) => new() { type = INPUT_KEYBOARD, u = new InputUnion { ki = new KEYBDINPUT { wVk = vk, wScan = scan, dwFlags = (up ? KEYEVENTF_KEYUP : 0) | (unicode ? KEYEVENTF_UNICODE : 0) } } };

    /// <summary>Moves in virtual-desktop absolute coordinates (physical pixels, multi-monitor safe).</summary>
    public void MoveTo(int px, int py)
    {
        int vx = GetSystemMetrics(76), vy = GetSystemMetrics(77), vw = GetSystemMetrics(78), vh = GetSystemMetrics(79);
        if (px < vx || py < vy || px >= vx + vw || py >= vy + vh) throw new ArgumentOutOfRangeException("point", "Coordinate is outside the virtual desktop.");
        int ax = (int)Math.Round((px - vx) * 65535.0 / Math.Max(1, vw - 1)), ay = (int)Math.Round((py - vy) * 65535.0 / Math.Max(1, vh - 1));
        Send(Mouse(MOUSEEVENTF_MOVE | ABSOLUTE | VIRTUALDESK, ax, ay));
        _lastPos = new POINT { X = px, Y = py };
    }
    public void Click(int x, int y, bool right = false, int count = 1)
    {
        MoveTo(x, y); Thread.Sleep(30);
        for (int n = 0; n < count; n++) { Send(Mouse(right ? RIGHTDOWN : LEFTDOWN)); Send(Mouse(right ? RIGHTUP : LEFTUP)); if (n + 1 < count) Thread.Sleep(60); }
    }
    public void Drag(int x1, int y1, int x2, int y2)
    {
        MoveTo(x1, y1); Thread.Sleep(40); Send(Mouse(LEFTDOWN));
        for (int i = 1; i <= 12; i++) { MoveTo(x1 + (x2 - x1) * i / 12, y1 + (y2 - y1) * i / 12); Thread.Sleep(15); }
        Send(Mouse(LEFTUP));
    }
    public void Scroll(int notches) => Send(Mouse(WHEEL, 0, 0, unchecked((uint)(notches * 120))));
    public void TypeText(string text)
    {
        foreach (var ch in text) { Send(Key(0, false, true, ch), Key(0, true, true, ch)); Thread.Sleep(4); }
    }
    static readonly Dictionary<string, ushort> Named = new(StringComparer.OrdinalIgnoreCase)
    {
        ["ctrl"] = 0x11, ["control"] = 0x11, ["shift"] = 0x10, ["alt"] = 0x12, ["win"] = 0x5B, ["enter"] = 0x0D, ["return"] = 0x0D, ["tab"] = 0x09,
        ["esc"] = 0x1B, ["escape"] = 0x1B, ["space"] = 0x20, ["backspace"] = 0x08, ["delete"] = 0x2E, ["up"] = 0x26, ["down"] = 0x28, ["left"] = 0x25,
        ["right"] = 0x27, ["home"] = 0x24, ["end"] = 0x23, ["pageup"] = 0x21, ["pagedown"] = 0x22,
    };
    /// <summary>Chord like "ctrl+shift+s" or "alt+f4".</summary>
    public void Chord(string chord)
    {
        var vks = new List<ushort>();
        foreach (var part in chord.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            if (Named.TryGetValue(part, out var v)) vks.Add(v);
            else if (part.Length == 2 && part[0] is 'f' or 'F' && char.IsDigit(part[1])) vks.Add((ushort)(0x6F + (part[1] - '0')));
            else if (part.Length == 3 && part[0] is 'f' or 'F' && int.TryParse(part[1..], out var f) && f is >= 10 and <= 12) vks.Add((ushort)(0x6F + f));
            else if (part.Length == 1) vks.Add((ushort)char.ToUpperInvariant(part[0]));
            else throw new ArgumentException($"Unknown key '{part}'");
        }
        var down = vks.Select(v => Key(v, false)).ToArray();
        var up = vks.AsEnumerable().Reverse().Select(v => Key(v, true)).ToArray();
        Send(down); Thread.Sleep(20); Send(up);
    }
    public void Dispose() { if (_mouseHook != IntPtr.Zero) UnhookWindowsHookEx(_mouseHook); if (_keyHook != IntPtr.Zero) UnhookWindowsHookEx(_keyHook); _mouseHook = _keyHook = IntPtr.Zero; }
}
