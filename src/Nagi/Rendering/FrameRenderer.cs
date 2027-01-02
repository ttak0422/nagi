using System.Runtime.InteropServices;
using Nagi.Neovim;
using Nagi.Rendering.Text;

namespace Nagi.Rendering;

static unsafe class FrameRenderer
{
    [DllImport("MacView")] static extern int beginFrame(int width, int height);
    [DllImport("MacView")] static extern void drawBackground(int first, int end, int background);
    [DllImport("MacView")] static extern int waitForPresentation();
    [DllImport("MacView")] static extern void placeInlineHtml(InlineHtmlFrame* frames, int count);
    [StructLayout(LayoutKind.Sequential)]
    struct CursorSmear
    {
        public double X, Y, Width;
        public int TargetX, TargetY, TargetWidth, Shape, Percentage, Background;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct CrtOptions
    {
        public int Color, Background, FadeMs;
        public float Bloom, BurnIn, Curvature, Scanlines, Noise, Flickering, Jitter, Vignette, RgbShift, Chroma;
    }
    [DllImport("MacView")] static extern int frame(int background, delegate* unmanaged<int> draw,
        CursorSmear* smear, CrtOptions* crt);

    [DllImport("MacView")] static extern int setGuiFont([MarshalAs(UnmanagedType.LPUTF8Str)] string family, double size, int snapWindow);
    [DllImport("/System/Library/Frameworks/QuartzCore.framework/QuartzCore")]
    static extern double CACurrentMediaTime();
    static string requestedFont = "";
    static double baseSize = 16;
    [DllImport("MacView")] static extern void getCellSize(out int width, out int height);
    public static (int Width, int Height, double Points) Metrics { get; private set; }
    [StructLayout(LayoutKind.Sequential)]
    struct WindowPaint
    {
        public int Width, Height;
        public FrameKind Kind;
        public int Foreground, Background, Blend;
    }
    [DllImport("MacView")] static extern void beginWindow(int left, int top, int columns,
        double scale, int first, int end, WindowPaint* paint);
    [DllImport("MacView")] static extern void endWindow();
    [DllImport("MacView")] static extern void beginViewport(int left, int top, int right, int bottom, double offset);

    static void UpdateFont(string value)
    {
        int snapWindow = requestedFont != value ? 1 : 0;
        requestedFont = value;

        if (value == "")
        {
            if (setGuiFont("", 16, snapWindow) != 0) baseSize = 16;
            return;
        }
        foreach (var candidate in value.AsSpan().Split(','))
        {
            var spec = value.AsSpan()[candidate].Trim();
            int separator = spec.IndexOf(":h");
            double size = 16;
            if (separator >= 0)
            {
                if (!double.TryParse(spec[(separator + 2)..], System.Globalization.NumberStyles.AllowDecimalPoint,
                    System.Globalization.CultureInfo.InvariantCulture, out size) || !(size is >= 1 and <= 128)) continue;
                spec = spec[..separator];
            }
            if (!spec.IsEmpty && setGuiFont(spec.ToString(), size, snapWindow) != 0)
            {
                baseSize = size;
                return;
            }
        }
        Console.Error.WriteLine($"Nagi: cannot apply guifont '{value}', keeping current font");
    }

    static readonly RowRenderer renderer = new();
    static readonly InlineHtmlLayout inlineHtml = new();
    // The native frame callback is synchronous and scopes the autorelease pool.
    static Grid grid = null!;
    static Exception? failure;

    public static void Present(Grid source, bool repaint, bool waitForCompletion)
    {
        grid = source;
        failure = null;
        var motion = source.Motion;
        CursorSmear smear = default;
        if (motion.Active)
        {
            var style = source.Cursor.Style;
            smear = new() { X = motion.Tail.X, Y = motion.Tail.Y, Width = motion.Tail.Width,
                TargetX = motion.Target.X, TargetY = motion.Target.Y, TargetWidth = motion.Target.Width,
                Shape = (int)style.Shape, Percentage = style.Percentage, Background = source.CursorBackground };
        }
        // The base bitmap includes the ordinary cursor and survives a smear
        // tick unchanged, including the final presentation that clears it.
        var crt = source.Crt;
        CrtOptions options = default;
        if (crt.Enabled)
            options = new() { Color = crt.Color, Background = crt.Background, FadeMs = source.CrtFadeMs,
                Bloom = (float)crt.Bloom, BurnIn = (float)crt.BurnIn, Curvature = (float)crt.Curvature,
                Scanlines = (float)crt.Scanlines, Noise = (float)crt.Noise,
                Flickering = (float)crt.Flickering, Jitter = (float)crt.Jitter,
                Vignette = (float)crt.Vignette, RgbShift = (float)crt.RgbShift, Chroma = (float)crt.Chroma };
        int submitted = frame(source.Background, repaint ? &Draw : null, motion.Active ? &smear : null,
            crt.Enabled ? &options : null);
        if (submitted < 0) source.SuspendCrtAnimation();
        if (failure != null) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Throw(failure);
        if (submitted == 0 || (waitForCompletion && waitForPresentation() == 0))
            throw new IOException("Metal presentation failed");
        if (inlineHtml.Update(source, repaint))
        {
            var frames = inlineHtml.Frames;
            fixed (InlineHtmlFrame* data = frames) placeInlineHtml(data, frames.Length);
        }
    }

    static void DrawLayer(WindowGrid layer, int start, int stop, double now, long stamp)
    {
        int from = Math.Max(0, (int)Math.Floor((start - layer.Top) / layer.Scale));
        int to = Math.Min(layer.Height, (int)Math.Ceiling((stop - layer.Top) / layer.Scale));
        int x = layer.Id == grid.CursorGrid ? grid.LocalX : -1;
        var m = layer.Viewport.Margins;
        double offset = layer.ScrollOffset;
        int bottom = layer.Height - m.Bottom;
        for (int y = from; y < to; y++)
        {
            if (offset != 0 && y >= m.Top && y < bottom && m.Left == 0 && m.Right == 0) continue;
            int delay = renderer.Draw(now, grid, y, x, grid.LocalY, layer);
            if (delay > 0)
                for (int row = Math.Max(start, layer.ScreenRow(y));
                     row < Math.Min(stop, layer.Top + (int)Math.Ceiling((y+1)*layer.Scale)); row++)
                    grid.SchedulePreview(row, stamp, delay, overlay: true);
            grid.Graphics.Paint(grid, y, layer[y], virtualOnly: true);
        }
        if (offset == 0 || to <= m.Top || from >= bottom) return;
        beginViewport(m.Left, m.Top, layer.Width - m.Right, bottom, offset);
        try
        {
            int first = (int)Math.Floor(Math.Max(from, m.Top) - offset);
            int end = (int)Math.Ceiling(Math.Min(to, bottom) - offset);
            for (int y = first; y < end; y++)
            {
                // Animation ticks repaint the entire viewport until it settles.
                renderer.Draw(now, grid, y, x, grid.LocalY, layer, scrolling: true);
                grid.Graphics.Paint(grid, y, layer.Viewport.Row(y), virtualOnly: true);
            }
        }
        finally { endWindow(); }
    }

    [UnmanagedCallersOnly]
    static int Draw()
    {
        try
        {
            if (grid.GuiFont != requestedFont || Metrics.Width == 0)
            {
                if (grid.GuiFont != requestedFont) UpdateFont(grid.GuiFont);
                getCellSize(out int width, out int height);
                Metrics = (width, height, baseSize);
            }
            grid.Compose(baseSize);
            if (beginFrame(grid.Width,grid.Height) == 0) throw new IOException("Failed to allocate Metal texture");
            double now = CACurrentMediaTime();
            long stamp = Environment.TickCount64;
            // Retain the fast, merged root rows at rest. During split motion
            // paint each window at its own offset, below all floating windows.
            WindowGrid? root = null;
            int coveredTop = 0, coveredBottom = 0;
            bool rootCursor = grid.CursorGrid == 1;
            foreach (var layer in grid.VisibleLayers)
            {
                if (!layer.Separate && layer.ScrollOffset != 0)
                {
                    root = grid.Root;
                    // A full-width split paints every pixel, including the
                    // exposed portion of the incoming row at either edge.
                    if (layer.Left == 0 && layer.Columns == grid.Width && layer.Width == grid.Width)
                    {
                        coveredTop = layer.Top;
                        coveredBottom = layer.Top + Math.Min(layer.Height, layer.Rows);
                    }
                }
                if (layer.Id == grid.CursorGrid) rootCursor = !layer.Separate;
            }
            if (root != null) rootCursor = grid.CursorGrid == 1;
            for (int first = 0; first < grid.Height;)
            {
                if (!grid.Dirty[first]) { first++; continue; }
                int end = first + 1;
                while (end < grid.Height && grid.Dirty[end]) end++;
                for (int y = first; y < end; y++)
                    grid.SchedulePreview(y, stamp, y >= coveredTop && y < coveredBottom
                        ? 0 : renderer.Draw(now, grid, y, rootCursor ? grid.X : -1, grid.Y, root));
                foreach (var layer in grid.VisibleLayers)
                {
                    if (root == null && !layer.Separate) continue;
                    int start = Math.Max(first, layer.Top - layer.FrameOutset);
                    int stop = Math.Min(end, layer.Top + layer.Rows + layer.FrameOutset);
                    if (start >= stop || layer.Columns == 0) continue;
                    var frame = layer.Frame;
                    WindowPaint paint = new() { Width = layer.Width, Height = layer.Height,
                        Kind = frame.Kind, Background = RowRenderer.DefaultBackground(grid, layer) };
                    if (frame.Kind != FrameKind.Cells)
                    {
                        (paint.Foreground, paint.Background, _) = grid.Colors(frame.Style, false);
                        if (frame.Kind == FrameKind.Shadow) paint.Blend = grid.Blend(frame.Style);
                    }
                    beginWindow(layer.Left, layer.Top, layer.Columns, layer.Scale, start, stop, &paint);
                    try { DrawLayer(layer, start, stop, now, stamp); }
                    finally { endWindow(); }
                }
                for (int y = first; y < end; y++)
                    grid.Graphics.Paint(grid, y, root == null ? grid[y] : root[y]);
                if (grid.Wallpaper.Visible) drawBackground(first, end, grid.Background);
                first = end;
            }
            return 1;
        }
        catch (Exception ex) { failure = ex; return 0; }
    }
}
