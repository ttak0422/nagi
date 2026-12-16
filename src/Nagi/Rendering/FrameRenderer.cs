using System.Runtime.InteropServices;
using Nagi.Neovim;
using Nagi.Rendering.Text;

namespace Nagi.Rendering;

static unsafe class FrameRenderer
{
    [DllImport("MacView")] static extern int beginFrame(int width, int height);
    [DllImport("MacView")] static extern void upload(int row);
    [DllImport("MacView")] static extern int present(int background);
    [DllImport("MacView")] static extern void frame(delegate* unmanaged<void> draw);

    [DllImport("MacView")] static extern int setGuiFont([MarshalAs(UnmanagedType.LPUTF8Str)] string family, double size, int snapWindow);
    static string requestedFont = "";
    static double? requestedSize;

    static void UpdateFont(string value, double? points)
    {
        int snapWindow = requestedFont != value ? 1 : 0;
        requestedFont = value;
        requestedSize = points;
        if (value == "")
        {
            setGuiFont("", points ?? 16, snapWindow);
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
            if (!spec.IsEmpty && setGuiFont(spec.ToString(), points ?? size, snapWindow) != 0) return;
        }
        Console.Error.WriteLine($"Nagi: cannot apply guifont '{value}', keeping current font");
    }

    static readonly RowRenderer renderer = new();
    // The native frame callback is synchronous and scopes the autorelease pool.
    static Grid grid = null!;
    static Exception? failure;

    public static void Present(Grid source)
    {
        grid = source;
        failure = null;
        frame(&Draw);
        if (failure != null) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Throw(failure);
    }

    [UnmanagedCallersOnly]
    static void Draw()
    {
        try
        {
            if (grid.GuiFont != requestedFont || grid.FontSizeOverride != requestedSize)
                UpdateFont(grid.GuiFont, grid.FontSizeOverride);
            if (beginFrame(grid.Width,grid.Height) == 0) throw new IOException("Failed to allocate Metal texture");
            for (int y = 0; y < grid.Height; y++)
            {
                if (!grid.Dirty[y]) continue;
                var line = grid[y];
                renderer.Draw(grid, y, line);
                grid.Graphics.Paint(grid, y, line);
                upload(y);
            }
            if (present(grid.Background) == 0) throw new IOException("Metal presentation failed");
        }
        catch (Exception ex) { failure = ex; }
    }
}
