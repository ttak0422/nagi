using System.Diagnostics;
using Nagi.Neovim;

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
