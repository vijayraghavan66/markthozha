using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Interop;
using Thozha.Adapters;

namespace Thozha.UI;

/// <summary>Modal desktop approval for consequential actions. Always on top, excluded from screen
/// capture (so the agent cannot read or click it), and requires a deliberate mouse click on Approve:
/// synthetic input cannot approve because the click must originate from the user.</summary>
public static class ApprovalDialog
{
    public static Task<bool> AskAsync(string why)
    {
        var tcs = new TaskCompletionSource<bool>();
        Application.Current.Dispatcher.Invoke(() =>
        {
            var w = new Window { Title = "Thozha — approval required", Width = 460, SizeToContent = SizeToContent.Height, Topmost = true, ResizeMode = ResizeMode.NoResize,
                WindowStartupLocation = WindowStartupLocation.CenterScreen, Background = (Brush)Application.Current.Resources["Bg"], ShowInTaskbar = true };
            var approve = new Button { Content = "Approve once", IsEnabled = false, Padding = new Thickness(18, 8, 18, 8) };
            var deny = new Button { Content = "Deny", IsDefault = true, Padding = new Thickness(18, 8, 18, 8) };
            var panel = new StackPanel { Margin = new Thickness(22) };
            panel.Children.Add(new TextBlock { Text = "Thozha wants to do something that needs your approval", FontSize = 16, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap });
            panel.Children.Add(new TextBlock { Text = why, Margin = new Thickness(0, 12, 0, 16), TextWrapping = TextWrapping.Wrap, Foreground = (Brush)Application.Current.Resources["Dim"] });
            panel.Children.Add(new TextBlock { Text = "Approve is enabled after a short pause. This applies to this one action only.", FontSize = 11, Foreground = (Brush)Application.Current.Resources["Dim"] });
            var row = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 14, 0, 0) };
            row.Children.Add(deny); row.Children.Add(approve); panel.Children.Add(row); w.Content = panel;
            bool done = false;
            void Finish(bool v) { if (done) return; done = true; tcs.TrySetResult(v); w.Close(); }
            approve.Click += (_, _) => Finish(true); deny.Click += (_, _) => Finish(false); w.Closed += (_, _) => Finish(false);
            w.SourceInitialized += (_, _) => Win32.SetWindowDisplayAffinity(new WindowInteropHelper(w).Handle, Win32.WDA_EXCLUDEFROMCAPTURE);
            var t = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromMilliseconds(900) };
            t.Tick += (_, _) => { approve.IsEnabled = true; t.Stop(); }; t.Start();
            w.Show(); w.Activate();
        });
        return tcs.Task;
    }
}
