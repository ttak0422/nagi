using System.Runtime.InteropServices;
using MessagePack;

namespace Nagi.Neovim;

// Runs on the RPC reader. Each call receives one complete frame, so unknown
// methods and unused arguments can be ignored without consuming the next event.
sealed partial class UiEvents(Grid grid, bool remoteImages)
{
    // null denotes an unsupported request, false a rejected URL.
    public bool? Request(ref MessagePackReader r)
    {
        if (r.ReadString() != "nagi_web_open" || r.NextMessagePackType != MessagePackType.Array ||
            r.ReadArrayHeader() != 2 || r.NextMessagePackType != MessagePackType.Integer) return null;
        int buffer = r.ReadInt32();
        return r.NextMessagePackType == MessagePackType.String && grid.Web.TryOpen(buffer, r.ReadString()!);
    }

    public void Notify(ref MessagePackReader r)
    {
        string? method = r.ReadString();
        if (method == "redraw")
        {
            grid.Redraw(ref r);
            return;
        }
        if (r.NextMessagePackType != MessagePackType.Array) return;
        int count = r.ReadArrayHeader();
        switch (method)
        {
            case "nagi_toggle_fullscreen" when count == 0:
                toggleFullScreen();
                break;
            case "nagi_web_window" when count == 3:
                grid.Web.Attach(r.ReadInt32(), r.ReadInt32(), r.ReadInt32(), grid.VisibleLayers);
                break;
            case "nagi_web_reload" when count == 1:
                grid.Web.Reload(r.ReadInt32());
                break;
            case "nagi_web_close" when count == 1:
                grid.Web.Close(r.ReadInt32());
                break;
            case "nagi_preview" when count == 6:
                Preview(ref r);
                break;
            case "nagi_preview_release" when count == 1:
                releasePreview(r.ReadInt32());
                break;
            case "nagi_preview_zoom" when count == 1 && r.NextMessagePackType == MessagePackType.Integer:
                ZoomPreview(r.ReadInt32());
                break;
            case "nagi_preview_width" when count == 2 && r.NextMessagePackType == MessagePackType.Integer:
                int token = r.ReadInt32();
                if (token <= 0 || r.NextMessagePackType is not (MessagePackType.Float or MessagePackType.Integer)) break;
                double width = r.ReadDouble();
                if (double.IsFinite(width) && width >= 0 && setPreviewWidth(token, width) != 0)
                    grid.DamagePreview(token);
                break;
            case "nagi_window_closed" when count == 1 && r.NextMessagePackType == MessagePackType.Integer:
                grid.ForgetWindow(r.ReadInt32());
                break;
            case "nagi_set_font_size" when count == 2 && r.NextMessagePackType == MessagePackType.Integer:
                int window = r.ReadInt32();
                if (r.TryReadNil()) grid.SetFontSize(window, null);
                else if (r.NextMessagePackType is MessagePackType.Float or MessagePackType.Integer)
                    grid.SetFontSize(window, r.ReadDouble());
                break;
        }
    }

    [LibraryImport("MacView")]
    private static partial void toggleFullScreen();
    [LibraryImport("MacView", StringMarshalling = StringMarshalling.Utf8)]
    private static unsafe partial void renderPreview(int token, int type, string source, int dark, int background,
        int limit, delegate* unmanaged<int, double, double, double, void> completed);
    [LibraryImport("MacView")]
    private static partial void releasePreview(int token);
    [LibraryImport("MacView", EntryPoint = "zoomPreview")]
    internal static partial void ZoomPreview(int token);
    [LibraryImport("MacView")]
    private static partial int setPreviewWidth(int token, double width);

    unsafe void Preview(ref MessagePackReader r)
    {
        int token = r.ReadInt32();
        string source = r.ReadString() ?? "";
        int dark = r.ReadBoolean() ? 1 : 0;
        int background = r.ReadInt32();
        int type = r.ReadString() switch { "math" => 1, "inline" => 2, "image" => 3, "svg" => 4, _ => 0 };
        int limit = r.ReadInt32();
        if (type == 3) _ = Task.Run(() => LoadImage(token, source, limit));
        else renderPreview(token, type, source, dark, background < 0 ? grid.Background : background, 0, &Program.PreviewReady);
    }

    async Task LoadImage(int token, string path, int limit)
    {
        var data = await MarkdownImage.Load(path, remoteImages);
        if (data is null)
        {
            Program.SendPreviewReady(token, 0, 0);
            return;
        }
        unsafe { renderPreview(token, 3, data, 0, 0, limit, &Program.PreviewReady); }
    }
}
