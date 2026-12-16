using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Thozha.Adapters;
using Thozha.Core;

namespace Thozha.UI;

/// <summary>First-run flow: what Thozha can do, privacy mode choice, optional provider keys, capability check.</summary>
public sealed class OnboardingWindow : Window
{
    public OnboardingWindow(Services s)
    {
        Title = "Welcome to Thozha"; Width = 560; SizeToContent = SizeToContent.Height; WindowStartupLocation = WindowStartupLocation.CenterScreen; ResizeMode = ResizeMode.NoResize;
        Background = (Brush)Application.Current.Resources["Bg"];
        var p = new StackPanel { Margin = new Thickness(28) };
        p.Children.Add(new TextBlock { Text = "Welcome to Thozha", FontSize = 24, FontWeight = FontWeights.SemiBold });
        p.Children.Add(new TextBlock { Text = "I can see and operate apps on this PC, talk with you in real time, and keep working in the background. I ask before anything sensitive or irreversible, and you can stop me any time with Ctrl+Shift+. or by moving the mouse.", TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 10, 0, 16), Foreground = (Brush)Application.Current.Resources["Dim"] });
        p.Children.Add(new TextBlock { Text = "Where may my thinking happen?", FontWeight = FontWeights.SemiBold });
        string mode = "hybrid";
        foreach (var (k, t) in new[] { ("cloud", "Cloud — most capable"), ("hybrid", "Hybrid (recommended) — screenshots stay on this PC"), ("offline", "Offline — everything stays on this PC (needs Ollama)") })
        { var rb = new RadioButton { Content = t, IsChecked = k == mode, GroupName = "m" }; rb.Checked += (_, _) => mode = k; p.Children.Add(rb); }
        p.Children.Add(new TextBlock { Text = "API keys (optional now, add later in Settings). Stored with Windows DPAPI.", Margin = new Thickness(0, 16, 0, 4), TextWrapping = TextWrapping.Wrap });
        var g = new PasswordBox { Padding = new Thickness(8) }; var o = new PasswordBox { Padding = new Thickness(8), Margin = new Thickness(0, 6, 0, 0) };
        p.Children.Add(new TextBlock { Text = "Gemini" }); p.Children.Add(g); p.Children.Add(new TextBlock { Text = "OpenAI", Margin = new Thickness(0, 6, 0, 0) }); p.Children.Add(o);
        var caps = Directory.Exists(s.WorkDir) ? "" : "";
        p.Children.Add(new TextBlock { Text = $"Detected: {SystemAdapter.Memory().PhysicalGB:0.#} GB RAM · {s.System.Windows().Count} windows · Ollama models: {LocalModels.List().Length} · Codex CLI: {(s.Codex.Available ? "yes" : "no")}", Margin = new Thickness(0, 14, 0, 0), Foreground = (Brush)Application.Current.Resources["Dim"], TextWrapping = TextWrapping.Wrap });
        var go = new Button { Content = "Get started", HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 18, 0, 0) };
        go.Click += (_, _) =>
        {
            s.SetSetting("mode", mode);
            if (g.Password.Length > 0) SystemAdapter.SaveSecret("gemini", g.Password.Trim());
            if (o.Password.Length > 0) SystemAdapter.SaveSecret("openai", o.Password.Trim());
            s.SetSetting("onboarded", JsonValue.Create(true)); Close();
        };
        p.Children.Add(go); Content = p;
    }
}
