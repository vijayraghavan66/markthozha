using System.Drawing;
using System.Drawing.Imaging;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Windows.Storage.Streams;
using static Thozha.Adapters.Win32;

namespace Thozha.Adapters;

public sealed record DisplayInfo(int Index, int X, int Y, int Width, int Height, double Scale);

/// <summary>Virtual-desktop capture (per-monitor DPI aware), Windows.Media.Ocr text recognition, and
/// the coordinate mapping used by visual grounding. Thozha's own windows are excluded from capture
/// via SetWindowDisplayAffinity (see FloatingWindow/MainWindow).</summary>
public sealed class ScreenAdapter
{
    public List<DisplayInfo> Displays()
    {
        var list = new List<DisplayInfo>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr m, IntPtr dc, ref RECT r, IntPtr d) =>
        {
            GetDpiForMonitor(m, 0, out var dx, out _);
            list.Add(new DisplayInfo(list.Count, r.Left, r.Top, r.Right - r.Left, r.Bottom - r.Top, dx / 96.0));
            return true;
        }, IntPtr.Zero);
        return list;
    }

    /// <summary>Captures a display (or whole virtual desktop when index is null) as PNG bytes.</summary>
    public (byte[] Png, Rectangle Bounds) Capture(int? display = null)
    {
        Rectangle b;
        if (display is int i) { var d = Displays()[i]; b = new Rectangle(d.X, d.Y, d.Width, d.Height); }
        else b = new Rectangle(GetSystemMetrics(76), GetSystemMetrics(77), GetSystemMetrics(78), GetSystemMetrics(79));
        using var bmp = new Bitmap(b.Width, b.Height, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(b.X, b.Y, 0, 0, b.Size, CopyPixelOperation.SourceCopy);
        // Downscale very large captures to bound model latency; coordinates are normalized so no remap is needed.
        using var ms = new MemoryStream();
        if (bmp.Width > 1920)
        {
            int h = bmp.Height * 1920 / bmp.Width;
            using var small = new Bitmap(bmp, 1920, h); small.Save(ms, ImageFormat.Png);
        }
        else bmp.Save(ms, ImageFormat.Png);
        return (ms.ToArray(), b);
    }

    /// <summary>Maps normalized (0..1) coordinates in a capture to physical virtual-desktop pixels; null when invalid.</summary>
    public static (int X, int Y)? ToScreen(double nx, double ny, Rectangle captured)
    {
        if (nx is < 0 or > 1 || ny is < 0 or > 1) return null;
        int x = captured.X + (int)Math.Round(nx * (captured.Width - 1)), y = captured.Y + (int)Math.Round(ny * (captured.Height - 1));
        int vx = GetSystemMetrics(76), vy = GetSystemMetrics(77), vw = GetSystemMetrics(78), vh = GetSystemMetrics(79);
        return x >= vx && y >= vy && x < vx + vw && y < vy + vh ? (x, y) : null;
    }

    /// <summary>On-device OCR of a PNG; returns lines with normalized centers.</summary>
    public async Task<List<(string Text, double Cx, double Cy)>> OcrAsync(byte[] png)
    {
        var res = new List<(string, double, double)>();
        var engine = OcrEngine.TryCreateFromUserProfileLanguages();
        if (engine == null) return res;
        using var ras = new InMemoryRandomAccessStream();
        using (var w = new DataWriter(ras.GetOutputStreamAt(0))) { w.WriteBytes(png); await w.StoreAsync(); }
        var dec = await BitmapDecoder.CreateAsync(ras);
        using var sb = await dec.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied);
        var o = await engine.RecognizeAsync(sb);
        foreach (var l in o.Lines)
        {
            if (l.Words.Count == 0) continue;
            double x1 = l.Words.Min(w => w.BoundingRect.X), y1 = l.Words.Min(w => w.BoundingRect.Y);
            double x2 = l.Words.Max(w => w.BoundingRect.X + w.BoundingRect.Width), y2 = l.Words.Max(w => w.BoundingRect.Y + w.BoundingRect.Height);
            res.Add((l.Text, (x1 + x2) / 2 / sb.PixelWidth, (y1 + y2) / 2 / sb.PixelHeight));
        }
        return res;
    }

    /// <summary>True when the screen changed since the prior fingerprint (stale-screen detection).</summary>
    public static ulong Fingerprint(byte[] png)
    {
        using var ms = new MemoryStream(png); using var src = new Bitmap(ms); using var s = new Bitmap(src, 16, 16);
        ulong h = 1469598103934665603UL;
        for (int y = 0; y < 16; y++) for (int x = 0; x < 16; x++) { var c = s.GetPixel(x, y); h = (h ^ (ulong)((c.R >> 3) << 10 | (c.G >> 3) << 5 | (c.B >> 3))) * 1099511628211UL; }
        return h;
    }
}
