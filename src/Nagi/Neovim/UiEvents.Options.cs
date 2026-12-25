using System.Runtime.InteropServices;
using MessagePack;
using Nagi.Configuration;

namespace Nagi.Neovim;

sealed partial class UiEvents
{
    [LibraryImport("MacView")]
    private static partial void setWindowPadding(int top, int bottom, int right, int left);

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

    // Acknowledge only complete, validated changes. Rendering happens after
    // the reply, on the normal RPC tick or Neovim's next flush.
    bool SetOption(string name, ref MessagePackReader r)
    {
        try
        {
            var scroll = grid.Scroll;
            switch (name)
            {
                case "scroll_easing":
                    if (r.NextMessagePackType == MessagePackType.String)
                        scroll = scroll with { Easing = ScrollEasing.Parse(r.ReadString()!) };
                    else
                    {
                        ArrayOf(ref r, 4);
                        scroll = scroll with { Easing = ScrollEasing.Bezier(
                            Number(ref r), Number(ref r), Number(ref r), Number(ref r)) };
                    }
                    break;
                case "scroll_duration":
                    scroll = scroll with { Duration = Auto(ref r) ? null : Number(ref r) };
                    break;
                case "scroll_max_lines":
                    scroll = scroll with { MaxLines = Auto(ref r) ? null : Count(ref r) };
                    break;
                case "web_persistent" when r.NextMessagePackType == MessagePackType.Boolean:
                    grid.Views.PersistentWeb = r.ReadBoolean();
                    return true;
                case "pdf_scrollbars" when r.NextMessagePackType == MessagePackType.Boolean:
                    SplitViews.SetPdfScrollbars(r.ReadBoolean());
                    return true;
                case "window_padding":
                    ArrayOf(ref r, 4);
                    setWindowPadding(Count(ref r), Count(ref r), Count(ref r), Count(ref r));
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
