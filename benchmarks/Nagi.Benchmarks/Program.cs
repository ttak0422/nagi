using System.Diagnostics;
using Nagi.Neovim;

if (args is ["--scroll"]) return Scroll(180, 60);
if (args is ["--scroll", var width, var height] &&
    int.TryParse(width, out int columns) && columns >= 4 &&
    int.TryParse(height, out int rows) && rows > 10)
    return Scroll(columns, rows);
if (args.Length != 0)
{
    Console.Error.WriteLine("Usage: Nagi.Benchmarks [--scroll [columns rows]]");
    return 1;
}

const int Warmup = 5, Count = 50;
var samples = new double[Count];
int edits = 0;
long start = 0;

void Advance(Grid grid, Rpc rpc)
{
    if (edits > Warmup + Count) return;
    if (edits > 0)
    {
        if (grid[0][edits - 1].Text != "x") return;
        if (edits > Warmup) samples[edits - Warmup - 1] = Stopwatch.GetElapsedTime(start).TotalMilliseconds;
        if (edits == Warmup + Count)
        {
            rpc.Send("nvim_command", "qa!");
            edits++;
            return;
        }
    }
    edits++;
    start = Stopwatch.GetTimestamp();
    rpc.Send("nvim_input", "Ax<Esc>");
}

using var timeout = new Timer(_ => Environment.Exit(1), null, 15000, Timeout.Infinite);
int status = Nagi.Program.Run(["--clean", "-n", "-i", "NONE"], Advance, background: true);
if (status != 0 || edits != Warmup + Count + 1) return 1;
Array.Sort(samples);
Console.WriteLine($"{Count} verified edits, RPC to GPU completion: p50 {samples[24]:F2} ms, p95 {samples[47]:F2} ms");
return 0;

// Measure the intervals between submitted scroll positions. Waiting for a
// drawable on every frame would serialize the reader with the display.
static int Scroll(int columns, int rows)
{
    const int Warmup = 3, Count = 15, Lines = 8;
    int moves = -1;
    long previous = 0, allocated = 0;
    double lastOffset = -1;
    List<double> gaps = [];

    void Advance(Grid grid, Rpc rpc)
    {
        if (moves < 0)
        {
            moves = 0;
            rpc.Send("nvim_ui_try_resize", width: columns, height: rows);
            rpc.Send("nvim_command", """
                lua vim.cmd('set nowrap nonumber norelativenumber')
                nagi.g.scroll_duration = 0.12
                nagi.g.scroll_easing = 'quad-out'
                nagi.g.scroll_max_lines = 'auto'
                local lines = {}
                for i=1,500 do
                    lines[i]=string.format('%04d ',i)..string.format('local value = items[%04d] + 1 ',i):rep(4)
                end
                vim.api.nvim_buf_set_lines(0,0,-1,false,lines)
                """.ReplaceLineEndings(" "));
            return;
        }
        if (moves > Warmup + Count || grid.Width != columns || grid.Height != rows) return;
        var window = grid.Layers.FirstOrDefault(w => w.Id == grid.CursorGrid);
        if (window == null || window.ScrollOffset == lastOffset) return;
        var first = window[0];
        string label = $"{moves * Lines + 1:D4}";
        for (int i = 0; i < label.Length; i++)
            if (first[i].Text is not [var digit] || digit != label[i]) return;

        long now = Stopwatch.GetTimestamp();
        if (moves > Warmup) gaps.Add(Stopwatch.GetElapsedTime(previous, now).TotalMilliseconds);
        previous = now;
        lastOffset = window.ScrollOffset;
        if (lastOffset != 0) return;
        lastOffset = -1;
        // The reader processes all redraws and invokes this callback on the same thread.
        if (moves == Warmup) allocated = GC.GetAllocatedBytesForCurrentThread();
        if (moves == Warmup + Count) allocated = GC.GetAllocatedBytesForCurrentThread() - allocated;
        if (++moves > Warmup + Count) rpc.Send("nvim_command", "qa!");
        else rpc.Send("nvim_input", $"{Lines}<C-e>");
    }

    using var timeout = new Timer(_ =>
    {
        Console.Error.WriteLine($"Timed out at scroll {moves}, offset {lastOffset}");
        Environment.Exit(1);
    }, null, 20000, Timeout.Infinite);
    int status = Nagi.Program.Run(["--clean", "-n", "-i", "NONE"], Advance, background: true, waitForCompletion: false);
    if (status != 0 || moves != Warmup + Count + 1 || gaps.Count <= Count) return 1;
    gaps.Sort();
    Console.WriteLine($"{columns}x{rows}, {Count} scrolls, {gaps.Count} submitted frames, " +
        $"gaps p50 {gaps[gaps.Count / 2]:F2} ms, p95 {gaps[gaps.Count * 95 / 100]:F2} ms, " +
        $"reader allocated {allocated / Count:N0} bytes/scroll");
    return 0;
}
