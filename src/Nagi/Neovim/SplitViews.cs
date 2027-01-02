using System.Runtime.InteropServices;

namespace Nagi.Neovim;

// Native views occupy AppKit subviews above a Neovim split.
// Keep their grid attachment and popup handling identical.
sealed unsafe partial class SplitViews
{
    [LibraryImport("MacView", StringMarshalling = StringMarshalling.Utf8)]
    private static partial int openWeb(int token, string url, int persistent, delegate* unmanaged<int, void> activate);
    [LibraryImport("MacView")]
    private static partial void reloadWeb(int token);
    [LibraryImport("MacView")]
    private static partial void closeWeb(int token);
    [LibraryImport("MacView")]
    private static partial void placeWeb(int token, int left, int top, int width, int height);

    [LibraryImport("MacView")]
    private static partial void openMirror(int token, delegate* unmanaged<int, void> activate);
    [LibraryImport("MacView")]
    private static partial void closeMirror(int token);
    [LibraryImport("MacView")]
    private static partial void placeMirror(int token, int left, int top, int width, int height, int attached);

    [LibraryImport("MacView", StringMarshalling = StringMarshalling.Utf8)]
    private static partial void openPdf(int token, string path, delegate* unmanaged<int, byte*, byte*, void> ready,
        delegate* unmanaged<int, int, int, void> click);
    [LibraryImport("MacView")]
    private static partial void closePdf(int token);
    [LibraryImport("MacView")]
    private static partial void placePdf(int token, int left, int top, int width, int height);
    [LibraryImport("MacView", EntryPoint = "setPdfCursor")]
    public static partial void SetPdfCursor([MarshalAs(UnmanagedType.Bool)] bool visible);
    [LibraryImport("MacView", EntryPoint = "setPdfScrollbars")]
    public static partial void SetPdfScrollbars([MarshalAs(UnmanagedType.Bool)] bool visible);
    [LibraryImport("MacView")]
    private static partial void zoomPdf(int token, double factor);
    [LibraryImport("MacView")]
    private static partial void selectPdf(int token, int row, int column,
        int firstRow, int firstColumn, int lastRow, int lastColumn, int matchEnd);

    [LibraryImport("MacView", StringMarshalling = StringMarshalling.Utf8)]
    private static partial void openImage(int token, string path, delegate* unmanaged<int, byte*, byte*, void> ready,
        delegate* unmanaged<int, void> activate);
    [LibraryImport("MacView")]
    private static partial void closeImage(int token);
    [LibraryImport("MacView")]
    private static partial void placeImage(int token, int left, int top, int width, int height);

    enum Kind { Web, Mirror, Pdf, Image }

    sealed class Page(Kind kind)
    {
        public readonly Kind Kind = kind;
        public int Window, Bar;
        public bool Attached;
        public (int Left, int Top, int Width, int Height) Bounds;
    }

    readonly Dictionary<int, Page> pages = [];
    public bool PersistentWeb { get; set; } = true;

    public bool TryOpenWeb(int token, string url)
    {
        if (token <= 0 || pages.ContainsKey(token) || !Uri.TryCreate(url, UriKind.Absolute, out var uri) ||
            uri.Scheme is not ("http" or "https" or "file")) return false;
        if (openWeb(token, uri.AbsoluteUri, PersistentWeb ? 1 : 0, &Program.ActivateView) == 0) return false;
        pages.Add(token, new(Kind.Web));
        return true;
    }

    public bool TryOpenMirror(int token)
    {
        if (token <= 0 || pages.ContainsKey(token) || pages.Values.Any(page => page.Kind == Kind.Mirror)) return false;
        openMirror(token, &Program.ActivateView);
        pages.Add(token, new(Kind.Mirror));
        return true;
    }

    public bool TryOpenMedia(int token, string path, bool pdf)
    {
        if (token <= 0 || pages.ContainsKey(token) || !Path.IsPathFullyQualified(path) || !File.Exists(path))
            return false;
        pages.Add(token, new(pdf ? Kind.Pdf : Kind.Image));
        if (pdf) openPdf(token, path, &Program.MediaReady, &Program.ClickPdf);
        else openImage(token, path, &Program.MediaReady, &Program.ActivateView);
        return true;
    }

    public void SelectPdf(int token, int row, int column, int firstRow, int firstColumn, int lastRow, int lastColumn, int matchEnd)
    {
        if (pages.TryGetValue(token, out var page) && page.Kind == Kind.Pdf)
            selectPdf(token, row, column, firstRow, firstColumn, lastRow, lastColumn, matchEnd);
    }

    public void ZoomPdf(int token, double factor)
    {
        if (pages.TryGetValue(token, out var page) && page.Kind == Kind.Pdf)
            zoomPdf(token, factor);
    }

    public void Reload(int token)
    {
        if (pages.TryGetValue(token, out var page) && page.Kind == Kind.Web) reloadWeb(token);
    }

    public void Close(int token)
    {
        if (!pages.Remove(token, out var page)) return;
        switch (page.Kind)
        {
            case Kind.Web: closeWeb(token); break;
            case Kind.Mirror: closeMirror(token); break;
            case Kind.Pdf: closePdf(token); break;
            case Kind.Image: closeImage(token); break;
        }
    }

    public void Attach(int token, int window, int bar, ReadOnlySpan<WindowGrid> layers)
    {
        if (!pages.TryGetValue(token, out var page)) return;
        page.Window = window;
        page.Bar = bar;
        Layout(layers);
    }

    public void Layout(ReadOnlySpan<WindowGrid> layers)
    {
        if (pages.Count == 0) return;
        foreach (var (token, page) in pages)
        {
            var bounds = Bounds(page, layers);
            // Leaving the tab must stop a mirror even when a popup already covers it.
            bool attached = page.Window != 0;
            if (bounds == page.Bounds && (page.Kind != Kind.Mirror || attached == page.Attached)) continue;
            page.Bounds = bounds;
            page.Attached = attached;
            var (left, top, width, height) = bounds;
            switch (page.Kind)
            {
                case Kind.Web: placeWeb(token, left, top, width, height); break;
                case Kind.Mirror: placeMirror(token, left, top, width, height, attached ? 1 : 0); break;
                case Kind.Pdf: placePdf(token, left, top, width, height); break;
                case Kind.Image: placeImage(token, left, top, width, height); break;
            }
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
