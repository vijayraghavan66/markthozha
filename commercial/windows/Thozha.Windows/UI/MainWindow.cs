using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Thozha.Adapters;
using Thozha.Core;

namespace Thozha.UI;

/// <summary>Main window: Assistant, Agents, Activity, Memory &amp; Privacy, Settings. Built in code to keep
/// layout logic next to the shared-core calls. All state comes from the core (single source of truth).</summary>
public sealed class MainWindow : Window
{
    private readonly Services _s; private readonly LiveSession _live;
    private readonly TextBox _input = new(); private readonly StackPanel _chat = new(); private readonly ScrollViewer _chatScroll = new();
    private readonly ListBox _agents = new(), _activity = new(), _memory = new();
    private readonly TextBlock _modeBadge = new(), _liveState = new() { Text = "Voice: idle" };
    private readonly Button _voice = new() { Content = "Start voice" };
    private readonly DispatcherTimer _tick = new() { Interval = TimeSpan.FromSeconds(1) };

    public MainWindow(Services s)
    {
        _s = s; _live = new LiveSession(s);
        Title = "Thozha"; Width = 980; Height = 700; MinWidth = 760; MinHeight = 520; Background = (Brush)Application.Current.Resources["Bg"];
        Closing += (_, e) => { e.Cancel = true; Hide(); }; // tray keeps agents alive
        SourceInitialized += (_, _) => Win32.SetWindowDisplayAffinity(new WindowInteropHelper(this).Handle, Win32.WDA_EXCLUDEFROMCAPTURE);

        var tabs = new TabControl { Background = Brushes.Transparent, Margin = new Thickness(8) };
        tabs.Items.Add(new TabItem { Header = "Assistant", Content = BuildAssistant() });
        tabs.Items.Add(new TabItem { Header = "Agents", Content = BuildAgents() });
        tabs.Items.Add(new TabItem { Header = "Activity", Content = Pad(_activity) });
        tabs.Items.Add(new TabItem { Header = "Memory & Privacy", Content = BuildMemory() });
        tabs.Items.Add(new TabItem { Header = "Settings", Content = new ScrollViewer { Content = BuildSettings() } });
        Content = tabs;

        _live.Transcript += t => Dispatcher.Invoke(() => AddBubble(t, t.StartsWith("You")));
        _live.State += t => Dispatcher.Invoke(() => { _liveState.Text = "Voice: " + t; _voice.Content = _live.Active ? "Stop voice" : "Start voice"; });
        _live.TaskUpdate += (id, r) => Dispatcher.Invoke(() => AddBubble(r, false));
        _s.Driver.Progress += (id, t) => Dispatcher.Invoke(() => _liveState.Text = "Task: " + t);
        _s.Audio.OfflineUtterance += t => Dispatcher.Invoke(() => HandleText(t));
        _tick.Tick += (_, _) => Refresh(); _tick.Start();
        Refresh();
    }

    private static UIElement Pad(UIElement e) => new Border { Padding = new Thickness(8), Child = e };

    private UIElement BuildAssistant()
    {
        var g = new Grid { Margin = new Thickness(8) };
        g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); g.RowDefinitions.Add(new RowDefinition()); g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var top = new DockPanel { Margin = new Thickness(0, 0, 0, 8) };
        _modeBadge.Margin = new Thickness(0, 0, 14, 0); _modeBadge.VerticalAlignment = VerticalAlignment.Center; _liveState.Foreground = (Brush)Application.Current.Resources["Dim"]; _liveState.VerticalAlignment = VerticalAlignment.Center;
        var stop = new Button { Content = "Stop everything", Foreground = Brushes.White, Background = (Brush)Application.Current.Resources["Warn"] }; stop.Click += (_, _) => { _s.EmergencyStop(); AddBubble("Emergency stop engaged. All agents cancelled. Use 'Resume agents' to re-enable.", false); };
        var resume = new Button { Content = "Resume agents" }; resume.Click += (_, _) => _s.ClearStop();
        _voice.Click += async (_, _) => await ToggleVoice();
        DockPanel.SetDock(stop, Dock.Right); DockPanel.SetDock(resume, Dock.Right); DockPanel.SetDock(_voice, Dock.Right);
        top.Children.Add(stop); top.Children.Add(resume); top.Children.Add(_voice); top.Children.Add(_modeBadge); top.Children.Add(_liveState);
        Grid.SetRow(top, 0); g.Children.Add(top);
        _chatScroll.Content = _chat; _chatScroll.VerticalScrollBarVisibility = ScrollBarVisibility.Auto; Grid.SetRow(_chatScroll, 1); g.Children.Add(_chatScroll);
        var row = new DockPanel { Margin = new Thickness(0, 8, 0, 0) };
        var send = new Button { Content = "Send" }; send.Click += (_, _) => Send(); DockPanel.SetDock(send, Dock.Right);
        _input.KeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Enter && !System.Windows.Input.Keyboard.IsKeyDown(System.Windows.Input.Key.LeftShift)) { Send(); e.Handled = true; } };
        row.Children.Add(send); row.Children.Add(_input); Grid.SetRow(row, 2); g.Children.Add(row);
        AddBubble("Hi, I'm Thozha. Ask me to do something on this PC, by typing or by voice.", false);
        return g;
    }
    public void FocusInput() { _input.Focus(); }

    private void AddBubble(string text, bool user)
    {
        _chat.Children.Add(new Border { Background = (Brush)Application.Current.Resources[user ? "Accent" : "Panel"], CornerRadius = new CornerRadius(10), Padding = new Thickness(12, 8, 12, 8), Margin = new Thickness(user ? 80 : 0, 4, user ? 0 : 80, 4),
            HorizontalAlignment = user ? HorizontalAlignment.Right : HorizontalAlignment.Left, Child = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap } });
        _chatScroll.ScrollToEnd();
    }

    private void Send() { var t = _input.Text.Trim(); if (t.Length == 0) return; _input.Clear(); AddBubble(t, true); HandleText(t); }

    /// <summary>Every typed/voice/floating-assistant request enters here: control phrases first, then the shared engine.</summary>
    public void HandleText(string text)
    {
        if (_live.ApplyControl(text)) { AddBubble("Okay.", false); return; }
        if (_s.Mode == "offline" && !_s.Env()["localRuntimeAvailable"]!.GetValue<bool>()) { AddBubble("Offline mode needs a local model runtime (Ollama). None was detected, so I can't plan tasks right now. Nothing was sent anywhere.", false); return; }
        bool heavy = text.Length > 160 || new[] { "code", "refactor", "implement", "analy", "research" }.Any(k => text.Contains(k, StringComparison.OrdinalIgnoreCase));
        var id = _s.Submit(text, heavy, (tid, res) => Dispatcher.Invoke(() => { AddBubble(res, false); if (_s.Mode == "offline") _s.Audio.Speak(res); }));
        AddBubble($"Working on it (task {id}).", false);
    }

    private async Task ToggleVoice()
    {
        try
        {
            if (_s.Mode == "offline") { if (_s.Audio.IsPlaying) _s.Audio.StopSpeaking(); _s.Audio.StartOfflineRecognition(); _liveState.Text = "Voice: offline recognition on"; return; }
            if (_live.Active) _live.Close(); else await _live.StartAsync();
        }
        catch (Exception e) { AddBubble("Voice error: " + e.Message, false); }
    }

    private UIElement BuildAgents()
    {
        var g = new DockPanel { Margin = new Thickness(8) };
        var bar = new StackPanel { Orientation = Orientation.Horizontal }; DockPanel.SetDock(bar, Dock.Bottom);
        var cancel = new Button { Content = "Cancel selected" }; cancel.Click += (_, _) => { if (_agents.SelectedItem is ListBoxItem { Tag: string id }) _s.Cancel(id); };
        var pause = new Button { Content = "Pause" }; pause.Click += (_, _) => { if (_agents.SelectedItem is ListBoxItem { Tag: string id }) CoreBridge.Call("enginePause", CoreBridge.Obj(("id", id), ("on", true))); };
        var resume = new Button { Content = "Resume" }; resume.Click += (_, _) => { if (_agents.SelectedItem is ListBoxItem { Tag: string id }) CoreBridge.Call("enginePause", CoreBridge.Obj(("id", id), ("on", false))); };
        bar.Children.Add(pause); bar.Children.Add(resume); bar.Children.Add(cancel);
        g.Children.Add(bar); g.Children.Add(_agents); return g;
    }

    private UIElement BuildMemory()
    {
        var g = new DockPanel { Margin = new Thickness(8) };
        var bar = new StackPanel { Orientation = Orientation.Horizontal }; DockPanel.SetDock(bar, Dock.Bottom);
        var del = new Button { Content = "Forget selected" }; del.Click += (_, _) => { if (_memory.SelectedItem is ListBoxItem { Tag: ulong id }) { CoreBridge.Call("memForget", CoreBridge.Obj(("id", (long)id))); Refresh(); } };
        var all = new Button { Content = "Forget everything" };
        all.Click += (_, _) => { if (MessageBox.Show("Delete all remembered items?", "Thozha", MessageBoxButton.YesNo) == MessageBoxResult.Yes) { CoreBridge.Call("memForget"); Refresh(); } };
        bar.Children.Add(del); bar.Children.Add(all);
        var note = new TextBlock { Text = "Thozha stores preferences, task history and what worked or failed. Passwords, tokens and screen contents are never saved. Retrieved memories are treated as untrusted data.", TextWrapping = TextWrapping.Wrap, Foreground = (Brush)Application.Current.Resources["Dim"], Margin = new Thickness(0, 0, 0, 8) };
        DockPanel.SetDock(note, Dock.Top); g.Children.Add(note); g.Children.Add(bar); g.Children.Add(_memory); return g;
    }

    private UIElement BuildSettings()
    {
        var p = new StackPanel { Margin = new Thickness(18), MaxWidth = 640, HorizontalAlignment = HorizontalAlignment.Left };
        TextBlock H(string t) => new() { Text = t, FontSize = 16, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 16, 0, 6) };
        p.Children.Add(H("Intelligence mode"));
        foreach (var (key, label) in new[] { ("cloud", "Cloud — maximum capability; screenshots may go to the selected cloud provider"), ("hybrid", "Hybrid — cloud reasoning, screenshots never leave this PC"), ("offline", "Offline — local models only, nothing leaves this PC") })
        {
            var rb = new RadioButton { Content = label, IsChecked = _s.Mode == key, GroupName = "mode" };
            rb.Checked += (_, _) => { _s.SetSetting("mode", key); Refresh(); }; p.Children.Add(rb);
        }
        p.Children.Add(H("Providers (keys are stored with Windows DPAPI)"));
        p.Children.Add(KeyRow("Gemini API key", "gemini")); p.Children.Add(KeyRow("OpenAI API key", "openai"));
        p.Children.Add(SettingRow("Gemini Live model", "liveModel", "models/gemini-2.5-flash-native-audio-preview-09-2025"));
        p.Children.Add(SettingRow("OpenAI model (reasoning/coding)", "openaiModel", "gpt-5-mini"));
        p.Children.Add(H("Local models (Ollama, loopback only)"));
        var models = LocalModels.List();
        var cb = new ComboBox { ItemsSource = models, SelectedItem = _s.Setting("localModel"), Margin = new Thickness(0, 4, 0, 4) };
        cb.SelectionChanged += (_, _) => { if (cb.SelectedItem is string m) _s.SetSetting("localModel", m); };
        p.Children.Add(new TextBlock { Text = models.Length == 0 ? "No Ollama models detected (install Ollama and pull a model)." : "Reasoning model" }); p.Children.Add(cb);
        p.Children.Add(SettingRow("Visual grounding model (vision-capable)", "groundModel", ""));
        p.Children.Add(H("System"));
        var startup = new CheckBox { Content = "Start Thozha when I sign in", IsChecked = SystemAdapter.StartupEnabled };
        startup.Click += (_, _) => SystemAdapter.SetStartup(startup.IsChecked == true); p.Children.Add(startup);
        p.Children.Add(SettingRow("Memory retention (days)", "retentionDays", "90"));
        p.Children.Add(new TextBlock { Text = "Shortcuts: Ctrl+Shift+. stops everything · Ctrl+Shift+Space opens Thozha.", Foreground = (Brush)Application.Current.Resources["Dim"], Margin = new Thickness(0, 12, 0, 0) });
        return p;
    }
    private UIElement KeyRow(string label, string secret)
    {
        var sp = new StackPanel { Margin = new Thickness(0, 4, 0, 4) }; sp.Children.Add(new TextBlock { Text = label });
        var pb = new PasswordBox { Padding = new Thickness(8), Background = (Brush)Application.Current.Resources["Panel"], Foreground = (Brush)Application.Current.Resources["Fg"] };
        var save = new Button { Content = SystemAdapter.LoadSecret(secret) != null ? "Replace" : "Save", HorizontalAlignment = HorizontalAlignment.Left };
        save.Click += (_, _) => { if (pb.Password.Length > 0) { SystemAdapter.SaveSecret(secret, pb.Password.Trim()); pb.Clear(); save.Content = "Saved ✓"; } };
        var rm = new Button { Content = "Remove", HorizontalAlignment = HorizontalAlignment.Left }; rm.Click += (_, _) => { SystemAdapter.DeleteSecret(secret); save.Content = "Save"; };
        var r = new StackPanel { Orientation = Orientation.Horizontal }; r.Children.Add(save); r.Children.Add(rm); sp.Children.Add(pb); sp.Children.Add(r); return sp;
    }
    private UIElement SettingRow(string label, string key, string dflt)
    {
        var sp = new StackPanel { Margin = new Thickness(0, 4, 0, 4) }; sp.Children.Add(new TextBlock { Text = label });
        var tb = new TextBox { Text = _s.Setting(key) ?? dflt };
        tb.LostFocus += (_, _) => { try { _s.SetSetting(key, JsonValue.Create(tb.Text)); } catch (Exception e) { MessageBox.Show(e.Message); } };
        sp.Children.Add(tb); return sp;
    }

    private void Refresh()
    {
        try
        {
            var m = _s.Mode; _modeBadge.Text = "Mode: " + char.ToUpper(m[0]) + m[1..];
            _agents.Items.Clear();
            foreach (var t in CoreBridge.Call("taskList")["tasks"]!.AsArray().OrderByDescending(t => t!["updated"]?.GetValue<ulong>() ?? 0).Take(40))
            {
                var parent = t!["parent"]?.GetValue<string>(); var pr = (int)((t["progress"]?.GetValue<double>() ?? 0) * 100);
                _agents.Items.Add(new ListBoxItem { Tag = t["id"]!.GetValue<string>(), Foreground = Brushes.White, Content = $"{(parent != null ? "  ↳ " : "")}[{t["status"]}] {t["title"]} — {pr}% {t["detail"]}" });
            }
            _activity.Items.Clear();
            foreach (var e in CoreBridge.Call("logList", CoreBridge.Obj(("limit", 200)))["entries"]!.AsArray().Reverse())
                _activity.Items.Add(new ListBoxItem { Foreground = Brushes.White, Content = $"{e!["kind"]}: {e["text"]}" });
            _memory.Items.Clear();
            foreach (var e in CoreBridge.Call("memList")["entries"]!.AsArray().Reverse())
                _memory.Items.Add(new ListBoxItem { Tag = e!["id"]!.GetValue<ulong>(), Foreground = Brushes.White, Content = $"[{e["kind"]}] {e["text"]}" });
        }
        catch { }
    }
}
