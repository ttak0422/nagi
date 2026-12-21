using System.Diagnostics;
using MessagePack;

namespace Nagi.Neovim;

sealed class Rpc : IDisposable
{
    readonly Process process;
    readonly Grid grid;
    readonly UiEvents events;
    int sequence;
    readonly Lock writeLock = new();

    public Rpc(string[] args, Grid grid, string? codeColors, bool remoteImages, bool autoMarkdown)
    {
        this.grid = grid;
        events = new(grid, remoteImages);
        var executable = Environment.GetEnvironmentVariable("NAGI_NVIM")
            ?? Environment.GetEnvironmentVariable("CLIENT_NVIM")
            ?? Environment.GetEnvironmentVariable("NAGI_DEFAULT_NVIM")
            ?? "nvim";
        var shell = LoginShell();
        var start = new ProcessStartInfo(shell is null ? executable : "/bin/sh")
        {
            RedirectStandardInput = true, RedirectStandardOutput = true, UseShellExecute = false
        };
        start.Environment["NAGI_REMOTE_IMAGES"] = remoteImages ? "1" : "0";
        start.Environment["NAGI_RUNTIME"] = Path.Combine(AppContext.BaseDirectory, "Runtime");
        start.Environment.Remove("NAGI_LOGIN_SHELL");
        if (shell is not null)
        {
            // Keep login startup output and input away from the MessagePack pipes.
            // Restore both only when replacing the login shell with Neovim.
            start.ArgumentList.Add("-c");
            start.ArgumentList.Add("exec 3>&1 4<&0; exec \"$@\" </dev/null >&2");
            start.ArgumentList.Add("nagi");
            start.ArgumentList.Add(shell);
            start.ArgumentList.Add("-l");
            start.ArgumentList.Add("-c");
            start.ArgumentList.Add("exec \"$@\" <&4 >&3 3>&- 4<&-");
            start.ArgumentList.Add("nagi");
            start.ArgumentList.Add(executable);
        }
        start.ArgumentList.Add("--embed");
        start.ArgumentList.Add("--cmd");
        start.ArgumentList.Add("lua vim.opt.runtimepath:append(vim.env.NAGI_RUNTIME); "
            + $"require('nagi.bootstrap')({codeColors ?? "nil"}, {(autoMarkdown ? "true" : "false")})");
        foreach (var arg in args) start.ArgumentList.Add(arg);
        process = Process.Start(start) ?? throw new IOException("Could not start nvim");
    }

    static string? LoginShell()
    {
        if (Environment.GetEnvironmentVariable("NAGI_LOGIN_SHELL") != "1")
            return null;
        var shell = Environment.GetEnvironmentVariable("SHELL");
        if (string.IsNullOrEmpty(shell)) return "/bin/zsh";
        // Other shells need their own positional argument syntax. Preserve the
        // inherited environment instead of trying to run a POSIX script in them.
        if (Path.IsPathFullyQualified(shell) && File.Exists(shell) &&
            Path.GetFileName(shell) is ("zsh" or "bash" or "sh" or "dash" or "ksh"))
            return shell;
        Console.Error.WriteLine("Nagi: unsupported login shell; using the inherited environment.");
        return null;
    }

    public void ResizeGrid(int id, int width, int height)
    {
        lock (writeLock)
        {
            using var w = new MessagePackWriter();
            w.WriteArrayHeader(4); w.WriteInt32(0); w.WriteInt32(++sequence);
            w.WriteString("nvim_ui_try_resize_grid");
            w.WriteArrayHeader(3); w.WriteInt32(id); w.WriteInt32(width); w.WriteInt32(height);
            w.WriteTo(process.StandardInput.BaseStream);
        }
        // Grid-only resize does not always emit WinResized. Queue after the
        // resize request so getwininfo observes the new column and row counts.
        Send("nvim_command", "lua nagi._refresh_metrics()");
    }

    MouseCell? lastMove;
    int pressedTag;
    public void Mouse(string button, string action, string modifiers, double x, double y)
    {
        var cell = grid.Mouse.Locate(x, y, out int tag);
        if (button == "left")
        {
            if (action == "press") pressedTag = modifiers.Length == 0 ? tag : 0;
            if (pressedTag != 0)
            {
                if (action == "release")
                {
                    if (tag == pressedTag) Send("nvim_command", $"lua nagi._click_tag({tag})");
                    pressedTag = 0;
                }
                return;
            }
        }
        if (!grid.MouseEnabled) return;
        if (button == "move" && cell == lastMove) return;
        lastMove = button == "move" ? cell : null;
        lock (writeLock)
        {
            using var w = new MessagePackWriter();
            w.WriteArrayHeader(3); w.WriteInt32(2); w.WriteString("nvim_input_mouse");
            w.WriteArrayHeader(6);
            w.WriteString(button); w.WriteString(action); w.WriteString(modifiers);
            w.WriteInt32(cell.Grid); w.WriteInt32(cell.Row); w.WriteInt32(cell.Column);
            w.WriteTo(process.StandardInput.BaseStream);
        }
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
                w.WriteMapHeader(5);
                w.WriteString("ext_hlstate"); w.WriteBoolean(true);
                w.WriteString("ext_multigrid"); w.WriteBoolean(true);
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

    // Reply before the caller creates a split. Never wait for the AppKit event loop or a page load.
    void Request(ref MessagePackReader r)
    {
        int id = r.ReadInt32();
        bool? accepted = events.Request(ref r);
        lock (writeLock)
        {
            using var w = new MessagePackWriter();
            w.WriteArrayHeader(4);
            w.WriteInt32(1);
            w.WriteInt32(id);
            if (accepted.HasValue) w.WriteNil();
            else w.WriteString("Unsupported UI request");
            w.WriteBoolean(accepted.GetValueOrDefault());
            w.WriteTo(process.StandardInput.BaseStream);
        }
    }

    void Decode(ReadOnlySpan<byte> frame)
    {
        var r = new MessagePackReader(frame);
        try
        {
            int size = r.ReadArrayHeader(), kind = r.ReadInt32();
            if (kind == 0 && size == 4) Request(ref r);
            else if (kind == 2 && size == 3) events.Notify(ref r);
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
