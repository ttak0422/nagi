using System.Diagnostics;
using System.Runtime.InteropServices;
using MessagePack;

namespace Nagi.Neovim;

sealed class Rpc : IDisposable
{
    readonly Process process;
    readonly Grid grid;
    int sequence;
    readonly Lock writeLock = new();

    readonly bool remoteImages;

    public Rpc(string[] args, Grid grid, string? codeColors, bool remoteImages, bool autoMarkdown)
    {
        this.grid = grid;
        this.remoteImages = remoteImages;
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
            local sizes = {}
            local function window(win)
              if win == 0 then return vim.api.nvim_get_current_win() end
              assert(type(win) == "number" and win % 1 == 0 and vim.api.nvim_win_is_valid(win),
                "expected a valid window ID or 0")
              return win
            end
            _G.nagi = {}
            function nagi._window_scale(win, base)
              return (sizes[win] or base) / base
            end
            function nagi.get_font_size(win)
              return sizes[window(win)] or tonumber(vim.o.guifont:match("^[^,]-:h([%d.]+)")) or 16
            end
            function nagi.set_font_size(win, size)
              win = window(win)
              assert(size == nil or (type(size) == "number" and size >= 1 and size <= 128),
                "font size must be between 1 and 128 points or nil")
              if sizes[win] == size then return end
              vim.rpcnotify(1, "nagi_set_font_size", win, size or vim.NIL)
              sizes[win] = size
              nagi._refresh_metrics(win)
            end
            vim.api.nvim_create_autocmd("WinClosed", { callback = function(ev)
              local win = tonumber(ev.match)
              if sizes[win] then
                sizes[win] = nil
                vim.rpcnotify(1, "nagi_window_closed", win)
              end
            end })
            """);
        start.Environment["NAGI_REMOTE_IMAGES"] = remoteImages ? "1" : "0";
        start.Environment["NAGI_RUNTIME"] = Path.Combine(AppContext.BaseDirectory, "Runtime");
        start.ArgumentList.Add("--cmd");
        start.ArgumentList.Add("lua vim.opt.runtimepath:append(vim.env.NAGI_RUNTIME); require('nagi.tag'); nagi.web = require('nagi.web'); "
            + $"require('nagi.markdown').setup({codeColors ?? "nil"}, {(autoMarkdown ? "true" : "false")})");
        foreach (var arg in args) start.ArgumentList.Add(arg);
        process = Process.Start(start) ?? throw new IOException("Could not start nvim");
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

    [DllImport("MacView")] static extern unsafe void renderPreview(int token, int type,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string source, int dark, int background, int limit, delegate* unmanaged<int, int, int, void> completed);
    [DllImport("MacView")] static extern void releasePreview(int token);

    async Task LoadImage(int token, string path, int limit)
    {
        var data = await MarkdownImage.Load(path, remoteImages);
        if (data is null)
        {
            try { Send("nvim_command", $"lua nagi._preview_ready({token},0,0)"); }
            catch (Exception e) when (e is IOException or ObjectDisposedException) { }
            return;
        }
        unsafe { renderPreview(token, 3, data, 0, 0, limit, &Program.PreviewReady); }
    }

    // Reply before the caller creates a split. Never wait for the AppKit event loop or a page load.
    void Request(ref MessagePackReader r)
    {
        int id = r.ReadInt32();
        string? method = r.ReadString();
        bool supported = method == "nagi_web_open" && r.NextMessagePackType == MessagePackType.Array &&
            r.ReadArrayHeader() == 2 && r.NextMessagePackType == MessagePackType.Integer;
        int buffer = supported ? r.ReadInt32() : 0;
        bool accepted = supported && r.NextMessagePackType == MessagePackType.String &&
            grid.Web.TryOpen(buffer, r.ReadString()!);
        lock (writeLock)
        {
            using var w = new MessagePackWriter();
            w.WriteArrayHeader(4);
            w.WriteInt32(1);
            w.WriteInt32(id);
            if (supported) w.WriteNil();
            else w.WriteString("Unsupported UI request");
            w.WriteBoolean(accepted);
            w.WriteTo(process.StandardInput.BaseStream);
        }
    }

    unsafe void Decode(ReadOnlySpan<byte> frame)
    {
        var r = new MessagePackReader(frame);
        try
        {
            int size = r.ReadArrayHeader(), kind = r.ReadInt32();
            if (kind == 0 && size == 4) Request(ref r);
            else if (kind == 2 && size == 3)
            {
                switch (r.ReadString())
                {
                    case "redraw": grid.Redraw(ref r); break;
                    case "nagi_web_window" when r.ReadArrayHeader() == 3:
                        grid.Web.Attach(r.ReadInt32(), r.ReadInt32(), r.ReadInt32(), grid.VisibleLayers);
                        break;
                    case "nagi_web_reload" when r.ReadArrayHeader() == 1:
                        grid.Web.Reload(r.ReadInt32());
                        break;
                    case "nagi_web_close" when r.ReadArrayHeader() == 1:
                        grid.Web.Close(r.ReadInt32());
                        break;
                    case "nagi_preview" when r.ReadArrayHeader() == 6:
                        int token = r.ReadInt32();
                        string source = r.ReadString() ?? "";
                        int dark = r.ReadBoolean() ? 1 : 0;
                        int background = r.ReadInt32();
                        int type = r.ReadString() switch { "math" => 1, "inline" => 2, "image" => 3, "svg" => 4, _ => 0 };
                        int limit = r.ReadInt32();
                        if (type == 3) _ = Task.Run(() => LoadImage(token, source, limit));
                        else renderPreview(token, type, source, dark, background < 0 ? grid.Background : background, 0, &Program.PreviewReady);
                        break;
                    case "nagi_preview_release" when r.ReadArrayHeader() == 1:
                        releasePreview(r.ReadInt32());
                        break;
                    case "nagi_window_closed" when r.NextMessagePackType == MessagePackType.Array && r.ReadArrayHeader() == 1:
                        if (r.NextMessagePackType == MessagePackType.Integer) grid.ForgetWindow(r.ReadInt32());
                        break;
                    case "nagi_set_font_size" when r.NextMessagePackType == MessagePackType.Array && r.ReadArrayHeader() == 2:
                        if (r.NextMessagePackType != MessagePackType.Integer) break;
                        int window = r.ReadInt32();
                        if (r.TryReadNil()) grid.SetFontSize(window, null);
                        else if (r.NextMessagePackType is MessagePackType.Float or MessagePackType.Integer)
                            grid.SetFontSize(window, r.ReadDouble());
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
