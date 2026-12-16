using System.Diagnostics;
using MessagePack;

namespace Nagi.Neovim;

sealed class Rpc : IDisposable
{
    readonly Process process;
    readonly Grid grid;
    int sequence;
    readonly Lock writeLock = new();

    public Rpc(string[] args, Grid grid)
    {
        this.grid = grid;
        var executable = Environment.GetEnvironmentVariable("NAGI_NVIM")
            ?? Environment.GetEnvironmentVariable("CLIENT_NVIM")
            ?? Environment.GetEnvironmentVariable("NAGI_DEFAULT_NVIM")
            ?? "nvim";
        var start = new ProcessStartInfo(executable)
        {
            RedirectStandardInput = true, RedirectStandardOutput = true, UseShellExecute = false
        };
        start.ArgumentList.Add("--embed");
        start.ArgumentList.Add("--cmd");
        // The embedded editor uses channel 1 for its parent over stdio.
        start.ArgumentList.Add("""
            lua vim.g.nagi = true
            local override
            local function check_window(win)
              assert(win == 0 or win == vim.api.nvim_get_current_win(),
                "only the current window is supported on a shared grid")
            end
            _G.nagi = {}
            function nagi.get_font_size(win)
              check_window(win)
              return override or tonumber(vim.o.guifont:match("^[^,]-:h([%d.]+)")) or 16
            end
            function nagi.set_font_size(win, size)
              check_window(win)
              assert(size == nil or (type(size) == "number" and size >= 1 and size <= 128),
                "font size must be between 1 and 128 points or nil")
              vim.rpcnotify(1, "nagi_set_font_size", size or vim.NIL)
              override = size
            end
            """);
        foreach (var arg in args) start.ArgumentList.Add(arg);
        process = Process.Start(start) ?? throw new IOException("Could not start nvim");
    }

    public void Send(string method, string? arg = null, int width = 0, int height = 0)
    {
        lock (writeLock) Write(method, arg, width, height);
    }

    void Write(string method, string? arg, int width, int height)
    {
        using var w = new MessagePackWriter();
        w.WriteArrayHeader(4); w.WriteInt32(0); w.WriteInt32(++sequence); w.WriteString(method);
        if (method == "nvim_ui_term_event")
        {
            w.WriteArrayHeader(2); w.WriteString("termresponse"); w.WriteString(arg!);
        }
        else if (arg != null)
        {
            w.WriteArrayHeader(1); w.WriteString(arg);
        }
        else
        {
            bool attach = method == "nvim_ui_attach";
            w.WriteArrayHeader(attach ? 3 : 2);
            w.WriteInt32(width); w.WriteInt32(height);
            if (attach)
            {
                w.WriteMapHeader(3);
                w.WriteString("stdout_tty"); w.WriteBoolean(true);
                w.WriteString("rgb"); w.WriteBoolean(true);
                w.WriteString("ext_linegrid"); w.WriteBoolean(true);
            }
        }
        w.WriteTo(process.StandardInput.BaseStream);
    }

    public void Read()
    {
        var input = process.StandardOutput.BaseStream;
        var buffer = new byte[65536];
        int used = 0;
        while (true)
        {
            if (used == buffer.Length)
            {
                if (used >= 64 * 1024 * 1024) throw new InvalidDataException("RPC frame exceeds 64 MiB");
                Array.Resize(ref buffer, used * 2);
            }
            int delay = grid.Tick();
            int read;
            if (delay == Timeout.Infinite) read = input.Read(buffer.AsSpan(used));
            else
            {
                var pending = input.ReadAsync(buffer.AsMemory(used)).AsTask();
                while (!pending.Wait(delay)) delay = grid.Tick();
                read = pending.GetAwaiter().GetResult();
            }
            if (read == 0) break;
            used += read;
            int offset = 0;
            while (offset < used)
            {
                var frame = buffer.AsSpan(offset, used - offset);
                using var scan = new MessagePackReader(frame);
                try { scan.Skip(); }
                catch (MessagePackSerializationException) { break; } // Frame continues in the next pipe read.
                int length = checked((int)scan.BytesConsumed);
                Decode(frame[..length]);
                offset += length;
            }
            used -= offset;
            buffer.AsSpan(offset, used).CopyTo(buffer);
        }
        if (used != 0) throw new InvalidDataException("Truncated RPC frame");
        if (!process.WaitForExit(2000) || process.ExitCode != 0) throw new IOException("Neovim exited abnormally");
    }

    void Decode(ReadOnlySpan<byte> frame)
    {
        var r = new MessagePackReader(frame);
        try
        {
            int size = r.ReadArrayHeader(), kind = r.ReadInt32();
            if (kind == 2 && size == 3)
            {
                switch (r.ReadString())
                {
                    case "redraw": grid.Redraw(ref r); break;
                    case "nagi_set_font_size" when r.NextMessagePackType == MessagePackType.Array && r.ReadArrayHeader() == 1:
                        if (r.TryReadNil()) grid.SetFontSize(null);
                        else if (r.NextMessagePackType is MessagePackType.Float or MessagePackType.Integer)
                            grid.SetFontSize(r.ReadDouble());
                        break;
                }
            }
            else if (kind == 1 && size == 4)
            {
                int id = r.ReadInt32();
                if (!r.TryReadNil())
                {
                    r.ReadArrayHeader(); r.Skip();
                    string error = r.ReadString() ?? "Unknown RPC error";
                    if (id == 1) throw new IOException(error);
                    Console.Error.WriteLine(error);
                }
            }
        }
        finally { r.Dispose(); }
    }

    public void Dispose()
    {
        // RPC writes directly to the pipe. Closing the unused text writer can flush after Neovim exits.
        process.StandardInput.BaseStream.Dispose();
        if (!process.WaitForExit(1500)) process.Kill();
        process.Dispose();
    }
}
