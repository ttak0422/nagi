using MessagePack;

namespace Nagi.Neovim;

enum CursorShape { Block, Vertical, Horizontal }

readonly record struct CursorStyle(CursorShape Shape, int Percentage, int Attribute,
    int BlinkWait, int BlinkOn, int BlinkOff)
{
    public static CursorStyle Read(ref MessagePackReader r)
    {
        CursorShape shape = CursorShape.Block;
        int percent = 0, attr = 0, wait = 0, on = 0, off = 0;
        for (int n = r.ReadMapHeader(); n > 0; n--)
        {
            switch (r.ReadString())
            {
                case "cursor_shape":
                    shape = r.ReadString() switch
                    {
                        "vertical" => CursorShape.Vertical,
                        "horizontal" => CursorShape.Horizontal,
                        _ => CursorShape.Block
                    };
                    break;
                case "cell_percentage": percent = Math.Clamp(r.ReadInt32(), 1, 100); break;
                case "attr_id": attr = r.ReadInt32(); break;
                case "blinkwait": wait = r.ReadInt32(); break;
                case "blinkon": on = r.ReadInt32(); break;
                case "blinkoff": off = r.ReadInt32(); break;
                default: r.Skip(); break;
            }
        }
        return new(shape, percent, attr, wait, on, off);
    }
}

sealed class Cursor
{
    CursorStyle[] modes = [];
    int index;
    long deadline = long.MaxValue;
    public bool Busy { get; set; }
    public bool Visible { get; private set; } = true;
    public CursorStyle Style => (uint)index < modes.Length ? modes[index] : default;

    public void ReadModes(ref MessagePackReader r)
    {
        if (!r.ReadBoolean())
        {
            r.Skip();
            modes = [];
            return;
        }
        int count = r.ReadArrayHeader();
        if (modes.Length != count) modes = new CursorStyle[count];
        for (int i = 0; i < count; i++) modes[i] = CursorStyle.Read(ref r);
    }

    public void Select(int modeIndex) => index = modeIndex;

    public void Restart(long now)
    {
        Visible = !Busy;
        var style = Style;
        deadline = Visible && style is { BlinkWait: > 0, BlinkOn: > 0, BlinkOff: > 0 }
            ? now + style.BlinkWait : long.MaxValue;
    }

    public int Tick(long now)
    {
        if (deadline == long.MaxValue) return Timeout.Infinite;
        if (now >= deadline)
        {
            Visible = !Visible;
            deadline = now + Math.Max(17, Visible ? Style.BlinkOn : Style.BlinkOff);
        }
        return (int)(deadline - now);
    }
}
