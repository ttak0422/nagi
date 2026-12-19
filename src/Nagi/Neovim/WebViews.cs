using System.Runtime.InteropServices;

namespace Nagi.Neovim;

// The RPC reader owns the buffer-to-window mapping. WebKit owns page state.
sealed unsafe partial class WebViews
{
    [LibraryImport("MacView", StringMarshalling = StringMarshalling.Utf8)]
    private static partial int openWeb(int buffer, string url, int persistent, delegate* unmanaged<int, void> activate);
    [LibraryImport("MacView")]
    private static partial void reloadWeb(int buffer);
    [LibraryImport("MacView")]
    private static partial void closeWeb(int buffer);
    [LibraryImport("MacView")]
    private static partial void placeWeb(int buffer, int left, int top, int width, int height);

    sealed class Page
    {
        public int Window, Bar;
        public (int Left, int Top, int Width, int Height) Bounds;
    }

    readonly Dictionary<int, Page> pages = [];
    public bool Persistent { get; set; } = true;

    public bool TryOpen(int buffer, string url)
    {
        if (buffer <= 0 || pages.ContainsKey(buffer) || !Uri.TryCreate(url, UriKind.Absolute, out var uri) ||
            uri.Scheme is not ("http" or "https" or "file")) return false;
        if (openWeb(buffer, uri.AbsoluteUri, Persistent ? 1 : 0, &Program.ActivateWeb) == 0) return false;
        pages.Add(buffer, new());
        return true;
    }

    public void Reload(int buffer)
    {
        if (pages.ContainsKey(buffer)) reloadWeb(buffer);
    }

    public void Close(int buffer)
    {
        if (pages.Remove(buffer)) closeWeb(buffer);
    }

    public void Attach(int buffer, int window, int bar, ReadOnlySpan<WindowGrid> layers)
    {
        if (!pages.TryGetValue(buffer, out var page)) return;
        page.Window = window;
        page.Bar = bar;
        Layout(layers);
    }

    public void Layout(ReadOnlySpan<WindowGrid> layers)
    {
        if (pages.Count == 0) return;
        foreach (var (buffer, page) in pages)
        {
            var bounds = Bounds(page, layers);
            if (bounds == page.Bounds) continue;
            page.Bounds = bounds;
            placeWeb(buffer, bounds.Left, bounds.Top, bounds.Width, bounds.Height);
        }
    }

    static (int Left, int Top, int Width, int Height) Bounds(Page page, ReadOnlySpan<WindowGrid> layers)
    {
        if (page.Window == 0) return default;
        foreach (var win in layers)
        {
            if (win.Window != page.Window || win.Floating) continue;
            int bar = (int)Math.Ceiling(page.Bar * win.Scale);
            // AppKit subviews sit above Metal. Yield to overlapping editor popups.
            foreach (var other in layers)
                if (other.Floating && other.Left < win.Left + win.Columns && other.Left + other.Columns > win.Left &&
                    other.Top < win.Top + win.Rows && other.Top + other.Rows > win.Top + bar)
                    return default;
            return (win.Left, win.Top + bar, win.Columns, win.Rows - bar);
        }
        return default;
    }
}
