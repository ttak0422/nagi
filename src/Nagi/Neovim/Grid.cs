using MessagePack;
using Nagi.Configuration;
using Nagi.Kitty;

namespace Nagi.Neovim;

readonly record struct Cell(string? Text, int Style);
enum FloatRole { None, Border, Shadow, ShadowThrough }
readonly record struct Style(int Foreground, int Background, bool Reverse, bool Bold, bool Italic, bool Underline,
    bool Strikethrough = false, int Decoration = 0, int Selection = -1, FloatRole Float = FloatRole.None, int Blend = 0,
    int MarkColor = -1, List<int>? Anchors = null);

sealed partial class Grid(Action<Grid, bool> present)
{
    public readonly SplitViews Views = new();
    public readonly ArrowLayout Arrows = new();
    public readonly KittyGraphics Graphics = new();
    public int Width { get; private set; }
    public int Height { get; private set; }
    public int X, Y;
    public Cell[] Cells = [];
    public Span<Cell> this[int row] => Cells.AsSpan(row * Width, Width);
    public bool[] Dirty = [];
    public string GuiFont { get; private set; } = "";
    public int Background = 0x181818;
    public BackgroundSettings Wallpaper { get; internal set; } = BackgroundSettings.Default;
    int foreground = 0xeeeeee;
    readonly Dictionary<int, Style> styles = new();
    public void LayoutArrows() => Arrows.Layout(VisibleLayers, styles, Background);

    public (int selection, int mark) HeadingOverlay(int id, int level) =>
        styles.TryGetValue(id, out var s) && s.Decoration == level ? (s.Selection, s.MarkColor) : (-1, -1);

    public int Blend(int id) => styles.TryGetValue(id, out var s) ? s.Blend : 0;

    public (int fg, int bg, int flags) Colors(int id, bool cursor, int? defaultBackground = null) =>
        Colors(id, cursor, defaultBackground, out _);

    public (int fg, int bg, int flags) Colors(int id, bool cursor, int? defaultBackground, out int markColor)
    {
        if (!styles.TryGetValue(id, out var s)) s = new(-1, -1, false, false, false, false);
        markColor = s.MarkColor;
        int fg = s.Foreground < 0 ? foreground : s.Foreground;
        int bg = s.Background;
        // Reversed text and cursors need the actual Normal color for their ink.
        if (bg < 0) bg = s.Reverse || cursor ? Background : defaultBackground ?? Background;
        if (s.Reverse) (fg, bg) = (bg, fg);
        if (cursor)
        {
            int attr = Cursor.Style.Attribute;
            if (attr == 0 || !styles.TryGetValue(attr, out var highlight))
                (fg, bg) = (bg, fg);
            else
            {
                int cursorFg = highlight.Foreground < 0 ? foreground : highlight.Foreground;
                int cursorBg = highlight.Background < 0 ? Background : highlight.Background;
                if (highlight.Reverse) (cursorFg, cursorBg) = (cursorBg, cursorFg);
                (fg, bg) = (cursorFg, cursorBg);
            }
        }
        return (fg, bg, (s.Bold ? 1 : 0) | (s.Italic ? 2 : 0) | (s.Underline ? 4 : 0) | (s.Strikethrough ? 8 : 0) | (s.Decoration << 8));
    }

    public readonly MouseLayout Mouse = new();
    public ScrollSettings Scroll { get; private set; }
    public CrtSettings Crt { get; private set; } = CrtSettings.Default;
    public int CrtFadeMs { get; private set; }
    long nextCrt = long.MaxValue, fadeUntil;
    (int Width, int Height) crtSize;

    public void SetCrt(CrtSettings settings)
    {
        if (settings == Crt) return;
        if (Width > 0 && (settings.Enabled || Crt.Enabled)) nextCrt = 0;
        Crt = settings;
        CrtFadeMs = 0;
        crtSize = default;
        fadeUntil = 0;
    }

    // A failed optional Metal pass should not keep an idle editor awake.
    // A later edit or settings change can retry with a new drawable.
    public void SuspendCrtAnimation() => nextCrt = long.MaxValue;

    void PresentCrt(bool repaint, bool changed, long now)
    {
        // A new surface has no previous image to fade. Timer-only frames
        // decay the existing image without extending its lifetime.
        bool history = crtSize == (Width, Height);
        CrtFadeMs = history && (changed || now < fadeUntil) ? (int)Math.Ceiling(Crt.BurnIn * 400) : 0;
        nextCrt = 0;
        present(this, repaint);
        if (nextCrt == long.MaxValue) return; // The presenter suspended the effect.
        crtSize = (Width, Height);

        // Start the timer after submitting the frame. Painting or waiting for
        // the GPU can consume an entire interval while input is already queued.
        long submitted = Environment.TickCount64;
        if (changed || !history) fadeUntil = submitted + CrtFadeMs;
        if (CrtFadeMs > 0) nextCrt = Math.Min(submitted + 16, fadeUntil);
        else if (Crt.Noise > 0 || Crt.Flickering > 0 || Crt.Jitter > 0)
            nextCrt = submitted + 33;
        else nextCrt = long.MaxValue;
    }

    public void SetScroll(ScrollSettings settings)
    {
        if (settings == Scroll) return;
        if (CursorSettings.Easing == null && settings.Easing != Scroll.Easing) StopSmear();
        Scroll = settings;
        // Finish the old motion on the next presentation. Don't discard
        // uncommitted win_viewport deltas or present a partial redraw here.
        foreach (var layer in layers)
        {
            if (layer.ScrollOffset == 0) continue;
            layer.DamageViewport(Dirty);
            layer.Viewport.Stop();
        }
    }

    public volatile bool MouseEnabled;
    public Action<bool>? TrackMouseMoves;
    bool updating;
    long[] deadlines = [];
    long nextPreview = long.MaxValue;

    public void SchedulePreview(int row, long stamp, int delay, bool overlay = false)
    {
        if (deadlines.Length != Height)
        {
            if (delay == 0 && deadlines.Length == 0) return;
            deadlines = new long[Height];
            nextPreview = long.MaxValue;
        }
        long due = delay > 0 ? stamp + delay : 0;
        if (overlay && deadlines[row] != 0 && deadlines[row] < due) return;
        deadlines[row] = due;
        if (due > 0) nextPreview = Math.Min(nextPreview, due);
    }

    public int Tick()
    {
        if (updating) return Timeout.Infinite;
        int delay = Graphics.Tick(this);
        long now = Environment.TickCount64;
        if ((uint)Y < Height && (uint)X < Width)
        {
            bool visible = Cursor.Visible;
            int blink = Cursor.Tick(now);
            if (visible != Cursor.Visible) DamageCursor();
            if (blink != Timeout.Infinite && (delay == Timeout.Infinite || blink < delay)) delay = blink;
        }
        long nextScroll = long.MaxValue;
        foreach (var layer in layers)
        {
            if (layer.ScrollOffset == 0) continue;
            double previous = layer.ScrollOffset;
            int wait = layer.Viewport.Advance(now, Mouse.Trackpad);
            if (previous != layer.ScrollOffset) layer.DamageViewport(Dirty);
            if (wait != Timeout.Infinite) nextScroll = Math.Min(nextScroll, now + wait);
        }
        if (nextPreview <= now)
        {
            nextPreview = long.MaxValue;
            for (int y = 0; y < Math.Min(deadlines.Length, Height); y++)
            {
                long due = deadlines[y];
                if (due == 0) continue;
                if (due <= now) { Dirty[y] = true; deadlines[y] = 0; }
                else nextPreview = Math.Min(nextPreview, due);
            }
        }
        Flush();
        long dueFrame = Math.Min(Math.Min(Motion.Next, nextCrt), Math.Min(nextPreview, nextScroll));
        if (dueFrame != long.MaxValue)
        {
            int wait = (int)Math.Max(1, dueFrame - Environment.TickCount64);
            if (delay == Timeout.Infinite || wait < delay) delay = wait;
        }
        return delay;
    }

    void Flush()
    {
        if (Width == 0) return;
        long now = Environment.TickCount64;
        CommitCursor(now);
        bool repaint = Dirty.Contains(true);
        if (repaint)
        {
            foreach (var layer in layers)
            {
                layer.CommitViewport(now, Mouse.Trackpad, Scroll);
                // Even a single changed row can straddle two rows on screen.
                if (layer.ScrollOffset != 0) layer.DamageViewport(Dirty);
            }
            UpdateSmear(now);
        }
        else if (!clearSmear && now < Motion.Next && now < nextCrt) return;
        bool changed = repaint || clearSmear || Motion.Active;
        if (now >= Motion.Next) Motion.Advance(now);
        if (Crt.Enabled) PresentCrt(repaint, changed, now);
        else
        {
            nextCrt = long.MaxValue;
            present(this, repaint);
        }
        clearSmear = false;
        if (repaint) Array.Clear(Dirty);
    }

    public void Redraw(ref MessagePackReader r)
    {
        for (int groups = r.ReadArrayHeader(); groups > 0; groups--)
        {
            int calls = r.ReadArrayHeader() - 1;
            var name = r.ReadString();
            for (; calls > 0; calls--)
            {
                int n = r.ReadArrayHeader();
                updating = true;
                switch (name)
                {
                    case "mouse_on":
                    case "mouse_off":
                        MouseEnabled = name == "mouse_on";
                        break;
                    case "option_set":
                        string? option = r.ReadString();
                        if (option == "mousemoveevent")
                        {
                            bool track = r.ReadBoolean();
                            TrackMouseMoves?.Invoke(track);
                            n--;
                        }
                        else if (option == "guifont")
                        {
                            var font = r.ReadString() ?? "";
                            if (font != GuiFont)
                            {
                                GuiFont = font;
                                StopSmear(reset: true);
                                foreach (var layer in layers) layer.Viewport.Reset();
                                Array.Fill(Dirty, true);
                            }
                            n--;
                        }
                        n--;
                        break;
                    case "ui_send":
                        Graphics.Receive(r.ReadString() ?? "", this);
                        n--;
                        break;
                    case "grid_resize":
                        Resize(r.ReadInt32(), r.ReadInt32(), r.ReadInt32());
                        n -= 3;
                        break;
                    case "win_pos":
                        Position(ref r, false);
                        n -= 6;
                        break;
                    case "win_float_pos":
                        Position(ref r, true);
                        n -= 11;
                        break;
                    case "win_viewport" when n >= 8:
                        var viewport = Get(r.ReadInt32());
                        r.Skip(); // Window handle
                        int topLine = r.ReadInt32();
                        for (int i = 0; i < 3; i++) r.Skip();
                        bool scrolling = viewport.ScrollOffset != 0;
                        int delta = viewport.Viewport.Move(r.ReadInt32(), r.ReadInt32(), topLine);
                        if (delta != 0) ResetSmear(viewport);
                        if (delta != 0 || scrolling) viewport.DamageViewport(Dirty);
                        n -= 8;
                        break;
                    case "win_viewport_margins":
                        var window = Get(r.ReadInt32());
                        r.Skip(); // Window handle. Margins can arrive before win_float_pos.
                        var margins = window.Viewport.Margins;
                        window.SetMargins(r.ReadInt32(), r.ReadInt32(), r.ReadInt32(), r.ReadInt32(), Dirty);
                        if (margins != window.Viewport.Margins && window.Id == Motion.Target.Grid)
                            resetLocalSmear = true;
                        n -= 6;
                        break;
                    case "msg_set_pos":
                        MessagePosition(ref r);
                        n -= 6;
                        break;
                    case "win_hide":
                    case "win_close":
                    case "grid_destroy":
                        Hide(r.ReadInt32(), name);
                        n--;
                        break;
                    case "default_colors_set":
                        int fg = r.ReadInt32(), bg = r.ReadInt32();
                        if (fg >= 0) foreground = fg;
                        if (bg >= 0) Background = bg;
                        Array.Fill(Dirty, true);
                        n -= 2;
                        break;
                    case "hl_attr_define":
                        int id = r.ReadInt32();
                        var style = ReadStyle(ref r, out int special);
                        n -= 2;
                        if (n >= 2)
                        {
                            r.Skip(); // cterm attributes
                            style = ReadDecoration(ref r, style, special);
                            n -= 2;
                        }
                        styles[id] = style;
                        if (id == Cursor.Style.Attribute) DamageCursor();
                        break;
                    case "grid_clear":
                        var cleared = Get(r.ReadInt32());
                        ResetSmear(cleared);
                        cleared.Clear();
                        cleared.Damage(Dirty);
                        n--;
                        break;
                    case "grid_line":
                        Get(r.ReadInt32()).Line(ref r, Dirty, styles);
                        n -= 4;
                        break;
                    case "grid_scroll":
                        var scrolled = Get(r.ReadInt32());
                        ResetSmear(scrolled);
                        int top = r.ReadInt32(), bottom = r.ReadInt32();
                        scrolled.Scroll(top, bottom, r.ReadInt32(), r.ReadInt32(), r.ReadInt32());
                        scrolled.Damage(Dirty, top, bottom);
                        n -= 6;
                        break;
                    case "mode_info_set":
                        StopSmear(reset: true);
                        Cursor.ReadModes(ref r);
                        RestartCursor();
                        n -= 2;
                        break;
                    case "mode_change":
                        resetLocalSmear = true;
                        r.Skip();
                        Cursor.Select(r.ReadInt32());
                        RestartCursor();
                        n -= 2;
                        break;
                    case "busy_start":
                    case "busy_stop":
                        StopSmear(reset: true);
                        Cursor.Busy = name == "busy_start";
                        RestartCursor();
                        break;
                    case "grid_cursor_goto":
                        pendingCursor = (r.ReadInt32(), r.ReadInt32(), r.ReadInt32());
                        n -= 3;
                        break;
                    case "flush":
                        if (Arrows.Active)
                            foreach (var layer in layers) layer.ChangingBuffer = false;
                        updating = false;
                        Flush();
                        tableGrid = 0;
                        break;
                }
                while (n-- > 0) r.Skip();
            }
        }
    }

    // ext_hlstate preserves group names even when all headings use the same color.
    Style ReadDecoration(ref MessagePackReader r, Style style, int special)
    {
        int heading = 0, selection = -1;
        int count = r.ReadArrayHeader();
        for (int i = count; i > 0; i--)
        {
            int id = -1;
            bool visual = false, top = false, border = false, mark = false;
            var role = FloatRole.Border;
            for (int j = r.ReadMapHeader(); j > 0; j--)
            {
                switch (r.ReadString())
                {
                    case "id": id = r.ReadInt32(); continue;
                    case "ui_name":
                        var ui = r.ReadString();
                        visual = ui == "Visual";
                        border = ui == "FloatBorder";
                        continue;
                    case "hi_name": break;
                    default: r.Skip(); continue;
                }
                var name = r.ReadString().AsSpan();
                if (name.StartsWith("NagiAnchor") && int.TryParse(name[10..], out int anchor) && anchor > 0)
                {
                    if (style.Anchors == null) style = style with { Anchors = [] };
                    style.Anchors.Add(anchor);
                }
                if (name.StartsWith("NagiMark") &&
                    (name.Length == 8 || (int.TryParse(name[8..], out int group) && group > 0)))
                    mark = true;
                if (name.SequenceEqual("FloatShadow")) role = FloatRole.Shadow;
                if (name.SequenceEqual("FloatShadowThrough")) role = FloatRole.ShadowThrough;
                if (name.StartsWith("NagiSvg") && int.TryParse(name[7..], out int slot) && slot is >= 1 and <= 64)
                    heading = 16 + slot;
                if (name.StartsWith("NagiTag") && int.TryParse(name[7..], out int key) && key is >= 128 and < 0x800000)
                    heading = key;
                if (name.SequenceEqual("NagiPreview")) heading = 16;
                if (name.SequenceEqual("NagiInlineCode")) heading = 81;
                if (name.SequenceEqual("NagiCodeTop")) heading = 82;
                if (name.SequenceEqual("NagiCodeBottom")) heading = 83;
                if (name is not [.. var prefix, >= '1' and <= '6']) continue;
                int level = name[^1] - '0';
                if (prefix.SequenceEqual("NagiHeadingTop")) { heading = level; top = true; }
                if (prefix.SequenceEqual("NagiHeadingBottom")) heading = 8 + level;
            }
            if (border) style = style with { Float = role };
            // A diagnostic underline can have its own special color. Recover
            // the outline from the original group in a combined highlight.
            if (mark)
            {
                int color = count > 1 && styles.TryGetValue(id, out var source) ? source.MarkColor : special;
                style = style with { MarkColor = color };
            }
            // A combined overlay includes the source line's background. Keep
            // the title's own colors and paint Visual at the scaled offsets.
            if (count == 1) continue;
            if (visual) selection = Colors(id, false).bg;
            if (top && styles.TryGetValue(id, out var title))
                style = style with { Foreground = title.Foreground, Background = title.Background };
        }
        return style with { Decoration = heading, Selection = selection };
    }

    static Style ReadStyle(ref MessagePackReader r, out int special)
    {
        int fg = -1, bg = -1, blend = 0;
        special = -1;
        bool reverse = false, bold = false, italic = false, underline = false, strike = false;
        for (int i = r.ReadMapHeader(); i > 0; i--)
        {
            switch (r.ReadString())
            {
                case "foreground": fg = r.ReadInt32(); break;
                case "background": bg = r.ReadInt32(); break;
                case "special": special = r.ReadInt32(); break;
                case "blend": blend = r.ReadInt32(); break;
                case "reverse": reverse = r.ReadBoolean(); break;
                case "bold": bold = r.ReadBoolean(); break;
                case "italic": italic = r.ReadBoolean(); break;
                case "strikethrough": strike = r.ReadBoolean(); break;
                case "underline": case "undercurl": underline = r.ReadBoolean(); break;
                default: r.Skip(); break;
            }
        }
        return new(fg, bg, reverse, bold, italic, underline, strike, Blend: blend);
    }
}
