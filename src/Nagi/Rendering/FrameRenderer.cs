using System.Runtime.InteropServices;
using Nagi.Neovim;
using Nagi.Rendering.Text;

namespace Nagi.Rendering;

static unsafe class FrameRenderer
{
    [DllImport("MacView")] static extern int beginFrame(int width, int height);
    [DllImport("MacView")] static extern void upload(int row);
    [DllImport("MacView")] static extern int present();
    [DllImport("MacView")] static extern void frame(delegate* unmanaged<void> draw);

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
            if (beginFrame(grid.Width,grid.Height) == 0) throw new IOException("Failed to allocate Metal texture");
            for (int y = 0; y < grid.Height; y++)
            {
                if (!grid.Dirty[y]) continue;
                var line = grid[y];
                renderer.Draw(grid, y, line);
                grid.Graphics.Paint(grid, y, line);
                upload(y);
            }
            if (present() == 0) throw new IOException("Metal presentation failed");
        }
        catch (Exception ex) { failure = ex; }
    }
}
