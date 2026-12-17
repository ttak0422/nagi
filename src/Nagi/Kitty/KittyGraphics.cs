using System.Buffers.Binary;
using System.Runtime.InteropServices;
using System.Text;
using Nagi.Neovim;

namespace Nagi.Kitty;

sealed partial class KittyGraphics : IDisposable
{
    [DllImport("MacView")] static extern nint decodeImage(byte[] data, int length, int format, int width, int height);
    [DllImport("MacView")] static extern void releaseImage(nint image);
    [DllImport("MacView")] static extern void drawImage(nint image, int x, int y, int columns, int rows, int left, int row, int count);

    const int MaxPayload = 24 * 1024 * 1024;
    const int MaxBytes = 128 * 1024 * 1024;
    readonly record struct Placement(uint Id, uint P, int X, int Y, int Columns, int Rows, bool Virtual);
    readonly Dictionary<uint, Image> images = [];
    readonly List<Placement> placements = [];
    readonly StringBuilder packet = new();
    readonly StringBuilder payload = new();
    Dictionary<char,string>? pending;
    int state, bytes;
    (int X, int Y)? imageCursor;
    bool savedCursor;
    uint anonymous = uint.MaxValue;
    public Action<string>? Reply;

    // APC framing and Kitty chunking are independent of MessagePack boundaries.
    public void Receive(string text, Grid grid)
    {
        foreach (char ch in text)
        {
            if (ch == '\x1b')
            {
                state = state switch { 3 => 4, 6 => 7, _ => 1 };
                continue;
            }
            switch (state)
            {
                case 1:
                    state = ch switch { '_' => 2, '[' => 5, ']' => 6, _ => 0 };
                    if (ch is '7' or '8')
                    {
                        savedCursor = ch == '7';
                        imageCursor = null;
                    }
                    if (state is 5 or 6) packet.Clear();
                    break;
                case 6: // OSC terminated by BEL or ST
                case 7:
                    if (state == 6 && ch != '\a')
                    {
                        if (packet.Length < 24) packet.Append(ch);
                        else state = 0;
                        break;
                    }
                    if ((ch == '\a' || ch == '\\') && packet.Equals("11;?".AsSpan()))
                    {
                        int bg = grid.Background;
                        Reply?.Invoke($"\x1b]11;rgb:{bg >> 16 & 255:x2}/{bg >> 8 & 255:x2}/{bg & 255:x2}");
                    }
                    state = 0;
                    break;
                case 5:
                    if (ch == 'n' && packet.Equals("5".AsSpan())) Reply?.Invoke("\x1b[0n");
                    // vim.ui.img wraps a one-based CUP and placement in ESC 7 ... ESC 8.
                    // This cursor is temporary; grid_cursor_goto owns the editor cursor.
                    if (savedCursor && ch == 'H')
                    {
                        var parts = packet.ToString().Split(';');
                        if (parts.Length == 2 && int.TryParse(parts[0], out int row) &&
                            int.TryParse(parts[1], out int col) &&
                            row > 0 && row <= grid.Height && col > 0 && col <= grid.Width)
                            imageCursor = (col - 1, row - 1);
                    }
                    if (ch is >= '@' and <= '~' || packet.Length >= 24) state = 0;
                    else packet.Append(ch);
                    break;
                case 2:
                    packet.Clear();
                    state = ch == 'G' ? 3 : 0;
                    break;
                case 3:
                    if (packet.Length < 8192) packet.Append(ch);
                    else { state = 0; Reset(); }
                    break;
                case 4:
                    state = 0;
                    if (ch == '\\') Command(packet.ToString(), grid);
                    else Reset();
                    break;
            }
        }
    }

    void Reset() { pending = null; payload.Clear(); }

    static uint Number(Dictionary<char,string> keys, char key, uint fallback = 0)
        => !keys.TryGetValue(key, out var value) ? fallback :
            uint.TryParse(value, System.Globalization.NumberStyles.None, null, out var n) ? n : throw new FormatException();

    void Command(ReadOnlySpan<char> body, Grid grid)
    {
        int split = body.IndexOf(';');
        var header = split < 0 ? body : body[..split];
        var data = split < 0 ? default : body[(split+1)..];
        Dictionary<char, string> keys = pending ?? [with(capacity: 8)];
        bool more = false;
        uint id = 0, placement = 0, quiet = 0;
        string response = "OK";
        try
        {
            foreach (var range in header.Split(','))
            {
                var part = header[range];
                if (part.IsEmpty) continue;
                if (part.Length < 3 || part[1] != '=') throw new FormatException();
                if (part[0] == 'm')
                {
                    if (part is not ("m=0" or "m=1")) throw new FormatException();
                    more = part is "m=1";
                    continue;
                }
                if (pending != null && part[0] != 'q' &&
                    !(part is "a=f" && keys.GetValueOrDefault('a') == "f")) throw new FormatException();
                keys[part[0]] = part[2..].ToString();
            }
            id = Number(keys,'i'); placement = Number(keys,'p'); quiet = Number(keys,'q');
            if (data.Length > 4096 || payload.Length + data.Length > MaxPayload) throw new FormatException();
            payload.Append(data);
            if (more)
            {
                if (data.Length == 0 || data.Length % 4 != 0 || keys.GetValueOrDefault('t',"d") != "d")
                    throw new FormatException();
                pending = keys;
                return;
            }
            response = Execute(keys, id, placement, grid);
        }
        catch (InvalidDataException) { response = "EINVAL:compressed data"; }
        catch (FormatException) { response = "EINVAL:invalid image command"; }
        Reset();
        if (id == 0 || quiet >= 2 || (quiet == 1 && response == "OK")) return;
        string p = placement == 0 ? "" : $",p={placement}";
        // nvim_ui_term_event takes APC content without the terminal ST suffix.
        Reply?.Invoke($"\x1b_Gi={id}{p};{response}");
    }

    string Execute(Dictionary<char,string> keys, uint id, uint p, Grid g)
    {
        string action = keys.GetValueOrDefault('a', "t");
        if (action == "d")
        {
            string mode = keys.GetValueOrDefault('d',"a");
            if (mode is "i" or "I" && id != 0) Remove(id, p, mode == "I", g);
            else if (mode is "a" or "A")
            {
                foreach (var item in placements.Where(x => !x.Virtual).ToArray())
                    Remove(item.Id, item.P, mode == "A", g, physicalOnly:true);
            }
            else return "ENOTSUP:delete mode";
            return "OK";
        }
        if (action == "a") return Control(keys,id,g);
        if (action == "c") return Compose(keys,id,g);
        if (action == "f" && !images.ContainsKey(id)) return "ENOENT:image";
        string medium = keys.GetValueOrDefault('t',"d");
        if (action is not ("t" or "T" or "p" or "q" or "f") || medium is not ("d" or "f" or "t" or "s") ||
            keys.GetValueOrDefault('o',"z") != "z" || keys.ContainsKey('I') || keys.ContainsKey('e')) return "ENOTSUP:transfer";
        uint cols = Number(keys,'c'), rows = Number(keys,'r');
        bool virt = Number(keys,'U') == 1;
        if (cols > 16384 || rows > 16384 || (virt && (id == 0 || cols == 0 || rows == 0)))
            return "EINVAL:placement";
        if (action == "p" && !images.ContainsKey(id)) return "ENOENT:unknown image";
        if (action is "p" or "T" && placements.Count >= 1024) return "ENOSPC:placements";
        if (action != "p")
        {
            uint fmt = Number(keys,'f',32);
            if (fmt is not (24 or 32 or 100)) return "ENOTSUP:format";
            // Neovim 0.13 probes Kitty support without pixel data.
            if (action == "q" && medium == "d" && payload.Length == 0 && id != 0) return "OK";
            uint w = Number(keys,'s'), h = Number(keys,'v');
            if (fmt != 100 && (w is 0 or > 8192 || h is 0 or > 8192 || w*h > 16_777_216))
                return "EINVAL:image dimensions";
            byte[]? data = ReadPixels(keys,medium,fmt,w,h);
            if (data == null) return "EBADF:Failed to read image file";
            if (fmt == 100)
            {
                if (data.Length < 33 || data is not [137, 80, 78, 71, 13, 10, 26, 10, ..] ||
                    !data.AsSpan(12,4).SequenceEqual("IHDR"u8)) return "EINVAL:PNG header";
                w = BinaryPrimitives.ReadUInt32BigEndian(data.AsSpan(16));
                h = BinaryPrimitives.ReadUInt32BigEndian(data.AsSpan(20));
            }
            if (w is 0 or > 8192 || h is 0 or > 8192 || w*h > 16_777_216 ||
                (fmt != 100 && w*h*(fmt/8) != data.Length)) return "EINVAL:image dimensions";
            int cost = (int)(w*h*4) + data.Length;
            if (id == 0)
            {
                if (action == "t") return "EINVAL:missing id";
                while (images.ContainsKey(anonymous)) anonymous--;
                id = anonymous--;
            }
            if (bytes - (images.GetValueOrDefault(id)?.Cost ?? 0) + cost > MaxBytes ||
                (!images.ContainsKey(id) && images.Count >= 256)) return "ENOSPC:images";
            nint handle = decodeImage(data, data.Length, (int)fmt, (int)w, (int)h);
            if (handle == 0) return "EINVAL:decode failed";
            if (action == "f")
            {
                try { return Compose(keys,id,g,handle,w,h); }
                finally { releaseImage(handle); }
            }
            if (action == "q") { releaseImage(handle); return "OK"; }
            Remove(id,0,true,g);
            images.Add(id,new(handle,cost,(int)w,(int)h));
            bytes += cost;
        }
        if (action is "p" or "T")
        {
            if (p != 0) Remove(id, p, false, g);
            var (x, y) = imageCursor ?? (g.X, g.Y);
            var placement = new Placement(id,p,x,y,(int)cols,(int)rows,virt);
            placements.Add(placement);
            Invalidate(placement,g);
        }
        return "OK";
    }

    static void Invalidate(Placement item, Grid g)
    {
        // A virtual image can be present on disconnected rows, even after a scroll.
        if (item.Virtual)
        {
            for (int y = 0; y < g.Height; y++)
                foreach (var cell in g[y])
                    if (Placeholder(cell.Text)) { g.Dirty[y] = true; break; }
            foreach (var layer in g.VisibleLayers)
            {
                if (!layer.Separate) continue;
                for (int y = 0; y < layer.Height; y++)
                    foreach (var cell in layer[y])
                        if (Placeholder(cell.Text)) { layer.Damage(g.Dirty, y, y + 1); break; }
            }
            return;
        }
        int end = item.Rows == 0 ? g.Height : Math.Min(g.Height, item.Y + item.Rows);
        for (int y = item.Y; y < end; y++) g.Dirty[y] = true;
    }

    void Remove(uint id, uint p, bool free, Grid g, bool physicalOnly = false)
    {
        for (int i = placements.Count - 1; i >= 0; i--)
        {
            var item = placements[i];
            if (item.Id != id || (p != 0 && p != item.P) || (physicalOnly && item.Virtual)) continue;
            Invalidate(item,g);
            placements.RemoveAt(i);
        }
        if (free && !placements.Exists(x => x.Id == id) && images.Remove(id, out var image))
        {
            bytes -= image.Cost;
            image.Dispose();
        }
    }

    public void Dispose()
    {
        foreach (var image in images.Values) image.Dispose();
        images.Clear();
        placements.Clear();
        bytes = 0;
    }

    // First 256 entries of the Kitty protocol's rowcolumn-diacritics table.
    const string Marks =
        "\u0305\u030d\u030e\u0310\u0312\u033d\u033e\u033f\u0346\u034a\u034b\u034c\u0350\u0351\u0352\u0357" +
        "\u035b\u0363\u0364\u0365\u0366\u0367\u0368\u0369\u036a\u036b\u036c\u036d\u036e\u036f\u0483\u0484" +
        "\u0485\u0486\u0487\u0592\u0593\u0594\u0595\u0597\u0598\u0599\u059c\u059d\u059e\u059f\u05a0\u05a1" +
        "\u05a8\u05a9\u05ab\u05ac\u05af\u05c4\u0610\u0611\u0612\u0613\u0614\u0615\u0616\u0617\u0657\u0658" +
        "\u0659\u065a\u065b\u065d\u065e\u06d6\u06d7\u06d8\u06d9\u06da\u06db\u06dc\u06df\u06e0\u06e1\u06e2" +
        "\u06e4\u06e7\u06e8\u06eb\u06ec\u0730\u0732\u0733\u0735\u0736\u073a\u073d\u073f\u0740\u0741\u0743" +
        "\u0745\u0747\u0749\u074a\u07eb\u07ec\u07ed\u07ee\u07ef\u07f0\u07f1\u07f3\u0816\u0817\u0818\u0819" +
        "\u081b\u081c\u081d\u081e\u081f\u0820\u0821\u0822\u0823\u0825\u0826\u0827\u0829\u082a\u082b\u082c" +
        "\u082d\u0951\u0953\u0954\u0f82\u0f83\u0f86\u0f87\u135d\u135e\u135f\u17dd\u193a\u1a17\u1a75\u1a76" +
        "\u1a77\u1a78\u1a79\u1a7a\u1a7b\u1a7c\u1b6b\u1b6d\u1b6e\u1b6f\u1b70\u1b71\u1b72\u1b73\u1cd0\u1cd1" +
        "\u1cd2\u1cda\u1cdb\u1ce0\u1dc0\u1dc1\u1dc3\u1dc4\u1dc5\u1dc6\u1dc7\u1dc8\u1dc9\u1dcb\u1dcc\u1dd1" +
        "\u1dd2\u1dd3\u1dd4\u1dd5\u1dd6\u1dd7\u1dd8\u1dd9\u1dda\u1ddb\u1ddc\u1ddd\u1dde\u1ddf\u1de0\u1de1" +
        "\u1de2\u1de3\u1de4\u1de5\u1de6\u1dfe\u20d0\u20d1\u20d4\u20d5\u20d6\u20d7\u20db\u20dc\u20e1\u20e7" +
        "\u20e9\u20f0\u2cef\u2cf0\u2cf1\u2de0\u2de1\u2de2\u2de3\u2de4\u2de5\u2de6\u2de7\u2de8\u2de9\u2dea" +
        "\u2deb\u2dec\u2ded\u2dee\u2def\u2df0\u2df1\u2df2\u2df3\u2df4\u2df5\u2df6\u2df7\u2df8\u2df9\u2dfa" +
        "\u2dfb\u2dfc\u2dfd\u2dfe\u2dff\ua66f\ua67c\ua67d\ua6f0\ua6f1\ua8e0\ua8e1\ua8e2\ua8e3\ua8e4\ua8e5";
    public static bool Placeholder(string? text) => text != null && text.StartsWith("\U0010EEEE", StringComparison.Ordinal);

    public void Paint(Grid g, int row, ReadOnlySpan<Cell> line, bool virtualOnly = false)
    {
        if (placements.Count == 0) return;
        bool hasVirtual = false;
        foreach (var item in placements)
        {
            if (item.Virtual) { hasVirtual = true; continue; }
            if (virtualOnly) continue;
            drawImage(images[item.Id].Handle,item.X,item.Y,item.Columns,item.Rows,0,row,line.Length);
        }
        if (!hasVirtual) return;
        int prev = -1, y = 0, x = -1, high = 0;
        for (int col = 0; col < line.Length; col++)
        {
            string? text = line[col].Text;
            if (!Placeholder(text)) { prev = -1; continue; }
            int color = g.Colors(line[col].Style,false).fg;
            var marks = text.AsSpan(2);
            int dy = marks.Length > 0 ? Marks.IndexOf(marks[0]) : color == prev ? y : 0;
            int dx = marks.Length > 1 ? Marks.IndexOf(marks[1]) : color == prev && dy == y ? x+1 : 0;
            high = marks.Length > 2 ? Marks.IndexOf(marks[2]) : color == prev && dy == y && dx == x+1 ? high : 0;
            if (dx < 0 || dy < 0 || high < 0) { prev = -1; continue; }
            prev = color; x = dx; y = dy;
            uint id = (uint)(color | high << 24);
            foreach (var item in placements)
            {
                if (!item.Virtual || item.Id != id || x >= item.Columns || y >= item.Rows) continue;
                drawImage(images[id].Handle,col-x,row-y,item.Columns,item.Rows,col,row,1);
                break;
            }
        }
    }
}
