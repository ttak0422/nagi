using System.Runtime.InteropServices;
using System.Text;
using MessagePack;

namespace Nagi.Neovim;

// Runs on the RPC reader. Each call receives one complete frame, so unknown
// methods and unused arguments can be ignored without consuming the next event.
sealed partial class UiEvents(Grid grid, bool remoteImages)
{
    // null denotes an unsupported request, false a rejected action.
    public bool? Request(ref MessagePackReader r)
    {
        string? method = r.ReadString();
        if (r.NextMessagePackType != MessagePackType.Array) return null;
        int count = r.ReadArrayHeader();
        if (method == "nagi_set_option" && count == 2 && r.NextMessagePackType == MessagePackType.String)
            return SetOption(r.ReadString()!, ref r);
        if (count == 0 || r.NextMessagePackType != MessagePackType.Integer) return null;
        if (method == "nagi_web_open" && count == 2)
        {
            int buffer = r.ReadInt32();
            return r.NextMessagePackType == MessagePackType.String && grid.Web.TryOpen(buffer, r.ReadString()!);
        }
        if (method == "nagi_preview_zoom_at" && count == 3)
        {
            int window = r.ReadInt32();
            if (window <= 0 || r.NextMessagePackType != MessagePackType.Integer) return false;
            int row = r.ReadInt32();
            if (r.NextMessagePackType != MessagePackType.Integer) return false;
            int token = grid.Mouse.PreviewAt(window, row, r.ReadInt32());
            if (token == 0) return false;
            ZoomPreview(token);
            return true;
        }
        return null;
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
            case "nagi_preview_cache" when count is >= 1 and <= 64:
                CachedPreviews(ref r, count);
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
            case "nagi_buffer_entered" when count == 1 && r.NextMessagePackType == MessagePackType.Integer:
                grid.ResetViewport(r.ReadInt32());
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
    private static partial void ZoomPreview(int token);
    [LibraryImport("MacView")]
    private static partial int setPreviewWidth(int token, double width);

    [LibraryImport("MacView", StringMarshalling = StringMarshalling.Utf8)]
    private static partial int reusePreview(int token, int type, string source, int dark, int background,
        out double width, out double height, out double labelSize);

    readonly record struct PreviewRequest(int Token, int Type, string Source, int Dark, int Background);

    PreviewRequest ReadPreview(ref MessagePackReader r)
    {
        int token = r.ReadInt32();
        string source = r.ReadString() ?? "";
        int dark = r.ReadBoolean() ? 1 : 0;
        int bg = r.ReadInt32();
        int type = r.ReadString() switch { "math" => 1, "inline" => 2, "image" => 3, "svg" => 4, _ => 0 };
        return new(token, type, source, dark, bg < 0 ? grid.Background : bg);
    }

    // A single reply lets Neovim install all cache hits in one redraw. Misses
    // stay in the normal queue, so a cold diagram never holds up a warm one.
    void CachedPreviews(ref MessagePackReader r, int count)
    {
        var batch = new PreviewRequest[count];
        for (int i = 0; i < count; i++)
        {
            if (r.NextMessagePackType != MessagePackType.Array || r.ReadArrayHeader() != 5) return;
            batch[i] = ReadPreview(ref r);
        }
        _ = Task.Run(() =>
        {
            var reply = new StringBuilder("lua nagi._preview_cached({");
            foreach (var v in batch)
            {
                if (v.Type > 2 || v.Token <= 0 || v.Source.Length > 32768) continue;
                if (reusePreview(v.Token, v.Type, v.Source, v.Dark, v.Background,
                        out var w, out var h, out var label) != 0)
                    reply.Append(FormattableString.Invariant($"{{{v.Token},{w},{h},{label}}},"));
            }
            Program.SendPreviewCommand(reply.Append("})").ToString());
        });
    }

    unsafe void Preview(ref MessagePackReader r)
    {
        var v = ReadPreview(ref r);
        int limit = r.ReadInt32();
        if (v.Type == 3) _ = Task.Run(() => LoadImage(v.Token, v.Source, limit));
        else renderPreview(v.Token, v.Type, v.Source, v.Dark, v.Background, 0, &Program.PreviewReady);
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
