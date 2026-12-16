using System.Drawing;
using System.Windows;
using System.Windows.Interop;
using Thozha.Adapters;
using Thozha.Core;
using Thozha.UI;

namespace Thozha;

public partial class App : Application
{
    public static Services S;
    private System.Windows.Forms.NotifyIcon _tray;
    private MainWindow _main; private FloatingWindow _float;
    private static Mutex _single;
    private HwndSource _hotkeys;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        _single = new Mutex(true, "Thozha.Beta2.SingleInstance", out var first);
        if (!first) { Shutdown(); return; }
        try { S = new Services(); }
        catch (DllNotFoundException) { MessageBox.Show("thozha_core.dll is missing. Reinstall Thozha.", "Thozha"); Shutdown(); return; }
        S.Driver.RequestApproval = ApprovalDialog.AskAsync;
        _main = new MainWindow(S); _float = new FloatingWindow(S, () => ShowMain());
        BuildTray(); RegisterHotkeys();
        bool background = e.Args.Contains("--background");
        if (S.Setting("onboarded") != "True" && S.Setting("onboarded") != "true") new OnboardingWindow(S).ShowDialog();
        _float.Show();
        if (!background) ShowMain();
    }

    private void ShowMain() { _main.Show(); _main.WindowState = WindowState.Normal; _main.Activate(); }

    private void BuildTray()
    {
        _tray = new System.Windows.Forms.NotifyIcon { Icon = SystemIcons.Application, Visible = true, Text = "Thozha" };
        var m = new System.Windows.Forms.ContextMenuStrip();
        m.Items.Add("Open Thozha", null, (_, _) => Dispatcher.Invoke(ShowMain));
        m.Items.Add("Stop everything (Ctrl+Shift+.)", null, (_, _) => S.EmergencyStop());
        m.Items.Add("Resume agents", null, (_, _) => S.ClearStop());
        m.Items.Add("-");
        m.Items.Add("Quit", null, (_, _) => Dispatcher.Invoke(Quit));
        _tray.ContextMenuStrip = m; _tray.DoubleClick += (_, _) => Dispatcher.Invoke(ShowMain);
    }

    private void RegisterHotkeys()
    {
        var p = new HwndSourceParameters("ThozhaHotkeys") { Width = 0, Height = 0, WindowStyle = 0 };
        _hotkeys = new HwndSource(p);
        _hotkeys.AddHook((IntPtr h, int msg, IntPtr w, IntPtr l, ref bool handled) =>
        {
            if (msg == 0x0312) { handled = true; if (w.ToInt32() == 1) S.EmergencyStop(); else if (w.ToInt32() == 2) Dispatcher.Invoke(() => { ShowMain(); _main.FocusInput(); }); }
            return IntPtr.Zero;
        });
        // MOD_CONTROL|MOD_SHIFT|MOD_NOREPEAT ; VK_OEM_PERIOD / VK_SPACE
        Win32.RegisterHotKey(_hotkeys.Handle, 1, 0x4002 | 0x1, 0xBE);
        Win32.RegisterHotKey(_hotkeys.Handle, 2, 0x4002 | 0x1, 0x20);
    }

    private void Quit() { S.EmergencyStop(); _tray.Visible = false; _tray.Dispose(); S.Input.Dispose(); S.Audio.Dispose(); Shutdown(); }
}
