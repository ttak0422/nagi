using System.Runtime.InteropServices;
using MessagePack;
using Nagi.Configuration;

namespace Nagi.Neovim;

sealed partial class UiEvents
{
    [LibraryImport("MacView")]
    private static partial void setWindowPadding(int top, int bottom, int right, int left);

    [LibraryImport("MacView", StringMarshalling = StringMarshalling.Utf8)]
    private static partial int setBackgroundImage(string? path, double opacity, BackgroundFit fit, double x, double y);

    // Only a change of file needs a decode. Keep both the old pixels and
    // the Lua value if the replacement cannot be read.
    internal bool ApplyBackground(BackgroundSettings next)
    {
        var current = grid.Wallpaper;
        if (next == current) return true;
        next.Validate();
        if (next.Image.Length != 0 && !Path.IsPathFullyQualified(next.Image)) return false;
        if (next.Image != current.Image || next.Visible || current.Visible)
        {
            // Validate a replacement even at zero opacity. Hiding the image
            // drops the scaled copy but keeps the decoded file for reuse.
            string? path = next.Image == current.Image ? null : next.Image;
            var (x, y) = next.Anchor;
            if (setBackgroundImage(path, next.Opacity, next.Mode, x, y) == 0) return false;
            if (next.Visible || current.Visible) Array.Fill(grid.Dirty, true);
        }
        grid.Wallpaper = next;
        return true;
    }

    bool SetBackgroundOption(string name, ref MessagePackReader r)
    {
        var current = grid.Wallpaper;
        if (name == "background_opacity") return ApplyBackground(current with { Opacity = Number(ref r) });
        if (r.NextMessagePackType != MessagePackType.String) return false;
        var value = r.ReadString()!;
        return name switch
        {
            "background_image" => ApplyBackground(current with { Image = value }),
            "background_fit" => ApplyBackground(current with { Fit = value }),
            "background_position" => ApplyBackground(current with { Position = value }),
            _ => false
        };
    }

    static double Number(ref MessagePackReader r) =>
        r.NextMessagePackType is MessagePackType.Integer or MessagePackType.Float
            ? r.ReadDouble() : throw new FormatException();

    static int Count(ref MessagePackReader r)
    {
        double value = Number(ref r);
        if (!(value is >= 0 and <= int.MaxValue) || value != (int)value) throw new FormatException();
        return (int)value;
    }

    static void ArrayOf(ref MessagePackReader r, int length)
    {
        if (r.NextMessagePackType != MessagePackType.Array || r.ReadArrayHeader() != length)
            throw new FormatException();
    }

    static bool Auto(ref MessagePackReader r)
    {
        if (r.NextMessagePackType != MessagePackType.String) return false;
        if (r.ReadString() != "auto") throw new FormatException();
        return true;
    }

    static ScrollEasing? Easing(string section, ref MessagePackReader r)
    {
        if (r.NextMessagePackType == MessagePackType.String)
            return ScrollEasing.Resolve(section, r.ReadString(), null);
        ArrayOf(ref r, 4);
        return ScrollEasing.Bezier(Number(ref r), Number(ref r), Number(ref r), Number(ref r));
    }

    static WindowPadding ReadPadding(ref MessagePackReader r)
    {
        ArrayOf(ref r, 4);
        return new() { Top = Count(ref r), Bottom = Count(ref r), Right = Count(ref r), Left = Count(ref r) };
    }

    void ApplyDisplaySettings(CrtSettings crt, WindowPadding normal)
    {
        var previous = grid.Crt.ResolvePadding(windowPadding);
        windowPadding = normal;
        grid.SetCrt(crt);
        var active = crt.ResolvePadding(normal);
        if (active != previous)
            setWindowPadding(active.Top, active.Bottom, active.Right, active.Left);
    }

    bool SetCrtOption(string name, ref MessagePackReader r)
    {
        var crt = grid.Crt;
        var next = name switch
        {
            "crt_enabled" when r.NextMessagePackType == MessagePackType.Boolean => crt with { Enabled = r.ReadBoolean() },
            "crt_padding" => crt with { Padding = ReadPadding(ref r) },
            "crt_color" when r.NextMessagePackType == MessagePackType.String => crt with { HexColor = r.ReadString()! },
            "crt_background" when r.NextMessagePackType == MessagePackType.String => crt with { HexBackground = r.ReadString()! },
            "crt_bloom" => crt with { Bloom = Number(ref r) },
            "crt_burn_in" => crt with { BurnIn = Number(ref r) },
            "crt_curvature" => crt with { Curvature = Number(ref r) },
            "crt_scanlines" => crt with { Scanlines = Number(ref r) },
            "crt_noise" => crt with { Noise = Number(ref r) },
            "crt_flickering" => crt with { Flickering = Number(ref r) },
            "crt_jitter" => crt with { Jitter = Number(ref r) },
            "crt_vignette" => crt with { Vignette = Number(ref r) },
            "crt_rgb_shift" => crt with { RgbShift = Number(ref r) },
            "crt_chroma" => crt with { Chroma = Number(ref r) },
            _ => null
        };
        if (next == null) return false;
        next.Validate();
        ApplyDisplaySettings(next, windowPadding);
        return true;
    }

    // Acknowledge only complete, validated changes. Rendering happens after
    // the reply, on the normal RPC tick or Neovim's next flush.
    bool SetOption(string name, ref MessagePackReader r)
    {
        try
        {
            if (name.StartsWith("background_", StringComparison.Ordinal)) return SetBackgroundOption(name, ref r);
            if (name.StartsWith("crt_", StringComparison.Ordinal)) return SetCrtOption(name, ref r);
            var scroll = grid.Scroll;
            switch (name)
            {
                case "scroll_easing":
                    scroll = scroll with { Easing = Easing("scroll", ref r) ?? default };
                    break;
                case "scroll_duration":
                    scroll = scroll with { Duration = Auto(ref r) ? null : Number(ref r) };
                    break;
                case "scroll_max_lines":
                    scroll = scroll with { MaxLines = Auto(ref r) ? null : Count(ref r) };
                    break;
                case "cursor_smear" when r.NextMessagePackType == MessagePackType.Boolean:
                    grid.SetCursorSettings(grid.CursorSettings with { Smear = r.ReadBoolean() });
                    return true;
                case "cursor_duration":
                    grid.SetCursorSettings(grid.CursorSettings with { Duration = Number(ref r) });
                    return true;
                case "cursor_easing":
                    grid.SetCursorSettings(grid.CursorSettings with { Easing = Easing("cursor", ref r) });
                    return true;
                case "web_persistent" when r.NextMessagePackType == MessagePackType.Boolean:
                    grid.Views.PersistentWeb = r.ReadBoolean();
                    return true;
                case "pdf_cursor" when r.NextMessagePackType == MessagePackType.Boolean:
                    SplitViews.SetPdfCursor(r.ReadBoolean());
                    return true;
                case "pdf_scrollbars" when r.NextMessagePackType == MessagePackType.Boolean:
                    SplitViews.SetPdfScrollbars(r.ReadBoolean());
                    return true;
                case "window_padding":
                    ApplyDisplaySettings(grid.Crt, ReadPadding(ref r));
                    return true;
                case "markdown_heading_scale":
                    ArrayOf(ref r, 6);
                    var scale = new HeadingScale
                    {
                        H1 = Number(ref r), H2 = Number(ref r), H3 = Number(ref r),
                        H4 = Number(ref r), H5 = Number(ref r), H6 = Number(ref r)
                    };
                    scale.Validate();
                    Program.ApplyHeadingScale(scale);
                    Array.Fill(grid.Dirty, true);
                    return true;
                default:
                    return false;
            }
            grid.SetScroll(scroll.Validate());
            return true;
        }
        catch (FormatException) { return false; }
    }
}
