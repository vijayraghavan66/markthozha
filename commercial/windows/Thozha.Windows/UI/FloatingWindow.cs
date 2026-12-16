using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Threading;
using Thozha.Adapters;
using Thozha.Core;

namespace Thozha.UI;

/// <summary>Windows counterpart of the Dynamic Island: a compact always-on-top pill at the top-center
/// of the primary display showing the current task, progress, agent count and quick controls. Click to
/// open the main window; the ✕ button is the emergency stop. Excluded from screen capture.</summary>
public sealed class FloatingWindow : Window
{
    private readonly Services _s; private readonly TextBlock _line = new(); private readonly ProgressBar _bar = new() { Height = 3, Minimum = 0, Maximum = 100, Background = Brushes.Transparent, BorderThickness = new Thickness(0), Foreground = (Brush)Application.Current.Resources["Accent"] };
    private readonly Ellipse _dot = new() { Width = 10, Height = 10, Margin = new Thickness(0, 0, 10, 0), Fill = Brushes.Gray };
    private readonly DispatcherTimer _t = new() { Interval = TimeSpan.FromMilliseconds(700) };

    public FloatingWindow(Services s, Action open)
    {
        _s = s; WindowStyle = WindowStyle.None; AllowsTransparency = true; Background = Brushes.Transparent; Topmost = true; ShowInTaskbar = false; ShowActivated = false;
        Width = 380; Height = 44; ResizeMode = ResizeMode.NoResize;
        Left = (SystemParameters.PrimaryScreenWidth - Width) / 2; Top = 8;
        var stop = new Button { Content = "✕", ToolTip = "Stop everything", Padding = new Thickness(8, 2, 8, 2), Margin = new Thickness(6, 0, 0, 0), Foreground = Brushes.White, Background = (Brush)Application.Current.Resources["Warn"], BorderThickness = new Thickness(0) };
        stop.Click += (_, _) => _s.EmergencyStop();
        var row = new DockPanel { LastChildFill = true, Margin = new Thickness(14, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center };
        DockPanel.SetDock(stop, Dock.Right); DockPanel.SetDock(_dot, Dock.Left);
        _line.TextTrimming = TextTrimming.CharacterEllipsis; _line.VerticalAlignment = VerticalAlignment.Center;
        row.Children.Add(stop); row.Children.Add(_dot); row.Children.Add(_line);
        var grid = new Grid(); grid.Children.Add(row); _bar.VerticalAlignment = VerticalAlignment.Bottom; _bar.Margin = new Thickness(18, 0, 18, 2); grid.Children.Add(_bar);
        Content = new Border { CornerRadius = new CornerRadius(22), Background = new SolidColorBrush(Color.FromArgb(235, 14, 17, 22)), BorderBrush = (Brush)Application.Current.Resources["Line"], BorderThickness = new Thickness(1), Child = grid };
        MouseLeftButtonUp += (_, e) => { if (e.OriginalSource is not Button) open(); };
        SourceInitialized += (_, _) => { var h = new WindowInteropHelper(this).Handle; Win32.SetWindowDisplayAffinity(h, Win32.WDA_EXCLUDEFROMCAPTURE); };
        _t.Tick += (_, _) => Update(); _t.Start();
    }

    private void Update()
    {
        try
        {
            var tasks = CoreBridge.Call("taskList")["tasks"]!.AsArray();
            var active = tasks.Where(t => t!["status"]!.ToString() is "running" or "paused" or "queued").ToList();
            if (_s.Input.Owner != null || active.Count > 0)
            {
                var t = active.FirstOrDefault(); bool paused = t?["status"]?.ToString() == "paused";
                _dot.Fill = paused ? Brushes.Orange : (Brush)Application.Current.Resources["Accent"];
                _line.Text = t == null ? "Working…" : $"{(paused ? "Paused · " : "")}{t["detail"]}" + (active.Count > 1 ? $"  (+{active.Count - 1} agents)" : "");
                _bar.Value = (t?["progress"]?.GetValue<double>() ?? 0) * 100;
            }
            else { _dot.Fill = Brushes.Gray; _line.Text = $"Thozha · {_s.Mode} · idle"; _bar.Value = 0; }
        }
        catch { }
    }
}
