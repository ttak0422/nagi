using Nagi.Rendering.Text;
using Nagi.Configuration;
using MessagePack;
using Nagi.Neovim;

static void Check(bool ok, string description)
{
    if (!ok) throw new InvalidOperationException(description);
    Console.WriteLine($"PASS {description}");
}

Check(RowRenderer.IconColumns("\uE615", true) == 2 && RowRenderer.IconColumns("\U000F0219", true) == 2,
    "icons in both private-use ranges can use a spare column");
Check(RowRenderer.IconColumns("\uE615", false) == 1, "icon fits one column when space is unavailable");
Check(RowRenderer.IconColumns("\uE0B0", true) == 0 && RowRenderer.IconColumns("│", true) == 0,
    "separators keep their original shape");

int frames = 0;
var grid = new Grid(_ => frames++);
using var graphics = grid.Graphics;
Check(grid.Tick() == Timeout.Infinite && frames == 0, "idle grid does not draw");

// Feed actual linegrid wire events, split across notifications before flush.
void Redraw(string name, params ReadOnlySpan<int> args)
{
    using var writer = new MessagePackWriter();
    writer.WriteArrayHeader(1);
    writer.WriteArrayHeader(2);
    writer.WriteString(name);
    writer.WriteArrayHeader(args.Length);
    foreach (int value in args) writer.WriteInt32(value);
    using var bytes = new MemoryStream();
    writer.WriteTo(bytes);
    var reader = new MessagePackReader(bytes.ToArray());
    try { grid.Redraw(ref reader); }
    finally { reader.Dispose(); }
}

Redraw("grid_resize", 1, 4, 3);
Check(grid.Tick() == Timeout.Infinite && frames == 0, "resize waits for flush");
Redraw("flush");
grid.Tick();
Check(frames == 1 && !grid.Dirty.Contains(true), "flush draws once and clears damage");

grid.SetFontSize(16.5);
Check(frames == 2 && grid.FontSizeOverride == 16.5, "font zoom redraws the grid without a new editor event");
grid.SetFontSize(16.5);
grid.SetFontSize(null);
grid.SetFontSize(0);
grid.SetFontSize(double.NaN);
grid.Tick();
Check(frames == 3 && grid.FontSizeOverride is null, "reset restores the base size and invalid sizes do not redraw");

grid[0].Fill(new("a", 1));
grid[1].Fill(new("b", 2));
grid[2].Fill(new("c", 3));
grid.Scroll(0, 3, 1, 3, -1);
Check(grid[0][1] == default && grid[1][1].Text == "a" && grid[2][1].Text == "b"
    && grid[2][0].Text == "c" && grid[2][3].Text == "c", "overlapping downward scroll respects bounds");
grid.Scroll(0, 3, 1, 3, 1);
Check(grid[0][1].Text == "a" && grid[1][1].Text == "b" && grid[2][1] == default, "upward scroll clears exposed cells");

grid.Background = 0x19a7d3;
List<string> replies = [];
graphics.Reply = replies.Add;
graphics.Receive("\u001b]11;", grid);
graphics.Receive("?\u001b", grid);
graphics.Receive("\\\u001b[5n", grid);
Check(replies is ["\u001b]11;rgb:19/a7/d3", "\u001b[0n"], "fragmented OSC and DSR replies");

var temp = Directory.CreateTempSubdirectory("nagi-settings-");
try
{
    var path = Path.Combine(temp.FullName, "config.toml");
    using var errors = new StringWriter();
    Check(Settings.Load(path, errors).Frame == WindowFrame.Full && errors.ToString() == "", "missing config keeps native frame");
    foreach (var (text, expected) in new[] {
        ("", WindowFrame.Full), ("# defaults", WindowFrame.Full),
        ("Frame = 'none'", WindowFrame.Full), ("future = 1\nframe = 'none'", WindowFrame.None),
        ("frame = 'full'", WindowFrame.Full),
        ("frame = \"none\" # borderless", WindowFrame.None) })
    {
        File.WriteAllText(path, text);
        Check(Settings.Load(path, errors).Frame == expected && errors.ToString() == "",
            text.Length == 0 ? "empty config keeps defaults" : text.Replace('\n', ' '));
    }
    File.WriteAllText(path, "frame = 'none'\n[window_padding]\ntop = 5\nright = 7");
    var padded = Settings.Load(path, errors);
    Check(padded.Frame == WindowFrame.None && padded.WindowPadding == new WindowPadding { Top = 5, Right = 7 }
        && errors.ToString() == "", "missing padding sides default to zero");
    foreach (var value in new[] { "-1", "'5'", "1.5" })
    {
        errors.GetStringBuilder().Clear();
        File.WriteAllText(path, $"[window_padding]\nleft = {value}");
        Check(Settings.Load(path, errors) == default && errors.ToString().Contains(path),
            $"invalid padding {value} warns and restores defaults");
    }
    foreach (var value in new[] { "none", "'invalid'", "'None'", "false", "1", "['none']" })
    {
        errors.GetStringBuilder().Clear();
        File.WriteAllText(path, $"frame = {value}");
        Check(Settings.Load(path, errors).Frame == WindowFrame.Full && errors.ToString().Contains(path),
            $"invalid frame {value} warns and restores defaults");
    }
}
finally { temp.Delete(recursive: true); }
