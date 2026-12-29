using System.Runtime.InteropServices;
using Nagi.Configuration;
using Nagi.Neovim;
using Nagi.Rendering;

namespace Nagi;

static unsafe partial class Program
{
    [DllImport("MacView")] static extern int openView(delegate* unmanaged<byte*, int, int, void> callback,
        delegate* unmanaged<int, int, int, double, double, void> mouse,
        delegate* unmanaged<double, double, int, double, void> trackpad, int w, int h, int background, int borderless,
        int top, int bottom, int right, int left);
    [DllImport("MacView")] static extern void trackMouseMoves(int enabled);
    [DllImport("MacView")] static extern void setHeadingScales(double h1, double h2, double h3, double h4, double h5, double h6);
    internal static void ApplyHeadingScale(HeadingScale scale) =>
        setHeadingScales(scale.H1, scale.H2, scale.H3, scale.H4, scale.H5, scale.H6);
    [LibraryImport("MacView", StringMarshalling = StringMarshalling.Utf8)]
    static partial void configureMermaid(string script, string defaults, string common, string dark, string light,
        int optimizeSize);

    static string ReadResource(string name)
    {
        using var reader = new StreamReader(typeof(Program).Assembly.GetManifestResourceStream(name)!);
        return reader.ReadToEnd();
    }

    [DllImport("MacView")] static extern void runView();
    [DllImport("MacView")] static extern void stopView();

    static Rpc rpc = null!;
    const int InitialColumns = 90, InitialRows = 30;
    static int columns = InitialColumns, rows = InitialRows;
    static volatile bool acceptingInput;
    static Exception? failure;

    [UnmanagedCallersOnly]
    static void Input(byte* key, int width, int height)
    {
        try
        {
            if (!acceptingInput) return;
            if (key != null) rpc.Send("nvim_input", Marshal.PtrToStringUTF8((nint)key));
            else if (width > 0)
            {
                if (columns == width && rows == height) return;
                (columns, rows) = (width, height);
                rpc.Send("nvim_ui_try_resize", width:width, height:height);
            }
            else rpc.Send("nvim_command", "confirm qall");
        }
        catch (IOException ex) when (ex.InnerException is System.Net.Sockets.SocketException { NativeErrorCode: 32 })
        {
            // AppKit can deliver a final resize after Neovim closes stdin.
            // Let the RPC reader drain stdout and report the child exit status.
            acceptingInput = false;
        }
        catch (Exception ex) { failure = ex; stopView(); }
    }

    static readonly string[] Buttons = ["left", "right", "middle", "x1", "x2", "wheel", "move"];
    static readonly string[] Actions = ["press", "drag", "release", "up", "down", "left", "right", ""];
    static readonly string[] Modifiers = Enumerable.Range(0, 16).Select(mask =>
        string.Concat("SCAD".Where((_, bit) => (mask & (1 << bit)) != 0))).ToArray();

    [UnmanagedCallersOnly]
    static void Trackpad(double x, double y, int steps, double remainder)
    {
        rpc?.Trackpad(x, y, steps, remainder);
    }

    [UnmanagedCallersOnly]
    static void Mouse(int button, int action, int modifiers, double x, double y)
    {
        try
        {
            rpc.Mouse(Buttons[button], Actions[action], Modifiers[modifiers], x, y);
        }
        catch (IOException ex) when (ex.InnerException is System.Net.Sockets.SocketException { NativeErrorCode: 32 }) { }
        catch (Exception ex) { failure = ex; stopView(); }
    }

    [UnmanagedCallersOnly]
    internal static void PreviewReady(int token, double width, double height, double labelSize)
    {
        // The renderer completes on AppKit's thread. Keep pipe writes off it.
        _ = Task.Run(() => SendPreviewReady(token, width, height, labelSize));
    }

    internal static void SendPreviewReady(int token, double width, double height, double labelSize = 0)
    {
        SendPreviewCommand(FormattableString.Invariant(
            $"lua nagi._preview_ready({token},{width},{height},{labelSize})"));
    }

    internal static void SendPreviewCommand(string command)
    {
        try { rpc.Send("nvim_command", command); }
        catch (Exception ex) when (ex is IOException or ObjectDisposedException) { /* editor closed */ }
    }

    [UnmanagedCallersOnly]
    internal static void ActivateView(int token)
    {
        try { rpc.Send("nvim_command", $"lua nagi._view_activate({token})"); }
        catch (Exception ex) when (ex is IOException or ObjectDisposedException) { }
    }

    [UnmanagedCallersOnly]
    internal static void MediaReady(int token, byte* text, byte* error)
    {
        try { rpc.MediaReady(token, Marshal.PtrToStringUTF8((nint)text), Marshal.PtrToStringUTF8((nint)error)); }
        catch (Exception ex) when (ex is IOException or ObjectDisposedException) { /* editor closed */ }
    }

    [UnmanagedCallersOnly]
    internal static void ClickPdf(int token, int row, int column)
    {
        try { rpc.Send("nvim_command", $"lua nagi._pdf_click({token},{row},{column})"); }
        catch (Exception ex) when (ex is IOException or ObjectDisposedException) { }
    }

    static int Main(string[] args) => Run(args);

    // AppKit owns a single application loop. Run once on the process main thread.
    internal static int Run(string[] args, Action<Grid, Rpc>? afterPresent = null, bool background = false,
        bool waitForCompletion = true)
    {
        (int Width, int Height, double Points) lastMetrics = default;
        var grid = new Grid((g, repaint) =>
        {
            FrameRenderer.Present(g, repaint, waitForCompletion: afterPresent != null && waitForCompletion);
            if (repaint)
            {
                g.Views.Layout(g.VisibleLayers);
                g.LayoutArrows();
                var metrics = FrameRenderer.Metrics;
                if (metrics != lastMetrics)
                {
                    lastMetrics = metrics;
                    rpc.Send("nvim_command", FormattableString.Invariant(
                        $"lua nagi._cell_metrics({metrics.Width},{metrics.Height},{metrics.Points})"));
                }
                g.Mouse.Publish(g.VisibleLayers);
            }
            afterPresent?.Invoke(g, rpc);
        });
        try
        {
            var settings = Settings.Load();
            var mermaid = settings.Markdown.Mermaid;
            configureMermaid(ReadResource("Mermaid.js"), ReadResource("Mermaid.css"),
                mermaid.Css ?? "", mermaid.Dark.Css ?? "", mermaid.Light.Css ?? "", settings.Markdown.OptimizeSize ? 1 : 0);
            var padding = settings.Crt.ResolvePadding(settings.WindowPadding);
            ApplyHeadingScale(settings.HeadingScale);
            if (openView(&Input, &Mouse, &Trackpad, InitialColumns, InitialRows, background ? 1 : 0,
                    settings.Frame == WindowFrame.None ? 1 : 0,
                    padding.Top, padding.Bottom, padding.Right, padding.Left) == 0)
                throw new IOException("Metal unavailable");
            using var session = new Rpc(args, grid, settings);
            rpc = session;
            grid.TrackMouseMoves = enabled => trackMouseMoves(enabled ? 1 : 0);
            grid.ResizeGrid = session.ResizeGrid;
            grid.Graphics.Reply = value => rpc.Send("nvim_ui_term_event", value);
            rpc.Send("nvim_ui_attach", width:InitialColumns, height:InitialRows);
            acceptingInput = !background;
            var reader = Task.Run(() =>
            {
                try { using (grid.Graphics) session.Read(); }
                catch (Exception ex) { failure = ex; }
                finally { acceptingInput = false; stopView(); }
            });
            runView();
            if (failure != null) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Throw(failure);
            reader.GetAwaiter().GetResult();
            return 0;
        }
        catch (Exception ex) { Console.Error.WriteLine(ex); return 1; }
    }
}
