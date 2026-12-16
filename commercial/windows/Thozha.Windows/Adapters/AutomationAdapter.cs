using System.Text;
using System.Windows.Automation;

namespace Thozha.Adapters;

/// <summary>Microsoft UI Automation (managed UIAutomationClient): semantic discovery and activation.
/// Password fields are never read; their values are replaced by a marker.</summary>
public sealed class AutomationAdapter
{
    private static readonly HashSet<string> Interesting = new() { "Button", "MenuItem", "Edit", "CheckBox", "RadioButton", "ComboBox", "Hyperlink", "TabItem", "ListItem", "TreeItem", "Text", "Document" };
    private readonly int _ownPid = Environment.ProcessId;

    private AutomationElement ForegroundRoot()
    {
        var h = Win32Foreground();
        return h == IntPtr.Zero ? null : AutomationElement.FromHandle(h);
    }
    private static IntPtr Win32Foreground() => Win32.GetForegroundWindow();

    /// <summary>Compact text tree of the foreground window (bounded depth and size) for planning.</summary>
    public string Snapshot(int maxNodes = 220)
    {
        var root = ForegroundRoot();
        if (root == null) return "(no foreground window)";
        if (root.Current.ProcessId == _ownPid) return "(Thozha is foreground)";
        var sb = new StringBuilder();
        sb.AppendLine($"Window: {root.Current.Name} [{TryProcessName(root.Current.ProcessId)}]");
        int n = 0;
        void Walk(AutomationElement e, int depth)
        {
            if (n >= maxNodes || depth > 14) return;
            AutomationElement c;
            try { c = TreeWalker.ControlViewWalker.GetFirstChild(e); } catch { return; }
            while (c != null && n < maxNodes)
            {
                try
                {
                    var t = c.Current.ControlType.ProgrammaticName.Replace("ControlType.", "");
                    var name = c.Current.Name ?? "";
                    if (!c.Current.IsOffscreen && (Interesting.Contains(t) && (name.Length > 0 || t == "Edit")))
                    {
                        string val = "";
                        if (t == "Edit") val = c.Current.IsPassword ? " value=<password hidden>" : ValueOf(c);
                        sb.AppendLine($"{new string(' ', depth)}{t} \"{Trim(name)}\"{val}");
                        n++;
                    }
                    Walk(c, depth + 1);
                    c = TreeWalker.ControlViewWalker.GetNextSibling(c);
                }
                catch { break; }
            }
        }
        Walk(root, 0);
        return sb.ToString();
    }
    private static string Trim(string s) => s.Length > 80 ? s[..80] : s;
    private static string ValueOf(AutomationElement e)
    {
        try { if (e.TryGetCurrentPattern(ValuePattern.Pattern, out var p)) { var v = ((ValuePattern)p).Current.Value ?? ""; return v.Length == 0 ? "" : $" value=\"{Trim(v)}\""; } } catch { }
        return "";
    }
    private static string TryProcessName(int pid) { try { return System.Diagnostics.Process.GetProcessById(pid).ProcessName; } catch { return "?"; } }

    /// <summary>Finds the best element whose name contains the description tokens.</summary>
    public AutomationElement Find(string description)
    {
        var root = ForegroundRoot();
        if (root == null || root.Current.ProcessId == _ownPid) return null;
        var tokens = description.ToLowerInvariant().Split(' ', StringSplitOptions.RemoveEmptyEntries).Where(t => t.Length > 1 && t is not ("the" or "button" or "field" or "click")).ToArray();
        if (tokens.Length == 0) return null;
        AutomationElement best = null; int bestScore = 0;
        foreach (AutomationElement e in root.FindAll(TreeScope.Descendants, Condition.TrueCondition))
        {
            try
            {
                if (e.Current.IsOffscreen || !e.Current.IsEnabled) continue;
                var name = (e.Current.Name ?? "").ToLowerInvariant();
                if (name.Length == 0) continue;
                int score = tokens.Count(t => name.Contains(t)) * 10 - Math.Abs(name.Length - description.Length) / 8;
                if (tokens.All(t => name.Contains(t))) score += 20;
                if (score > bestScore) { bestScore = score; best = e; }
            }
            catch { }
        }
        return bestScore >= 10 ? best : null;
    }

    public bool IsPassword(AutomationElement e) { try { return e.Current.IsPassword; } catch { return true; } }
    public AutomationElement Focused() { try { return AutomationElement.FocusedElement; } catch { return null; } }

    /// <summary>Activates semantically (Invoke/Toggle/Select/Focus). Returns false if no pattern is available.</summary>
    public bool Activate(AutomationElement e)
    {
        try
        {
            if (e.TryGetCurrentPattern(InvokePattern.Pattern, out var inv)) { ((InvokePattern)inv).Invoke(); return true; }
            if (e.TryGetCurrentPattern(TogglePattern.Pattern, out var tg)) { ((TogglePattern)tg).Toggle(); return true; }
            if (e.TryGetCurrentPattern(SelectionItemPattern.Pattern, out var sel)) { ((SelectionItemPattern)sel).Select(); return true; }
            if (e.TryGetCurrentPattern(ExpandCollapsePattern.Pattern, out var ec)) { ((ExpandCollapsePattern)ec).Expand(); return true; }
        }
        catch { }
        return false;
    }
    public bool SetText(AutomationElement e, string text)
    {
        try { if (!IsPassword(e) && e.TryGetCurrentPattern(ValuePattern.Pattern, out var p) && !((ValuePattern)p).Current.IsReadOnly) { ((ValuePattern)p).SetValue(text); return true; } } catch { }
        return false;
    }
    public bool Focus(AutomationElement e) { try { e.SetFocus(); return true; } catch { return false; } }
    public (int X, int Y)? Center(AutomationElement e)
    {
        try { var r = e.Current.BoundingRectangle; if (r.IsEmpty || double.IsInfinity(r.X)) return null; return ((int)(r.X + r.Width / 2), (int)(r.Y + r.Height / 2)); } catch { return null; }
    }
}
