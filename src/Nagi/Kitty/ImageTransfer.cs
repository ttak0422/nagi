using System.IO.Compression;
using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.Kitty;

sealed partial class KittyGraphics
{
    const int MaxTransfer = 64 * 1024 * 1024;
    [DllImport("MacView")]
    static extern nint readLocalImage(int kind, byte[] name, uint offset, uint size, int limit, out int length);

    unsafe byte[]? ReadPixels(Dictionary<char,string> keys, string medium, uint fmt, uint w, uint h)
    {
        byte[] data = Convert.FromBase64String(payload.ToString());
        if (medium != "d")
        {
            if (data.Length is 0 or > 4096 || data.Contains((byte)0)) return null;
            Array.Resize(ref data,data.Length + 1);
            uint size = Number(keys,'S');
            // Darwin rounds SHM sizes up to a page. Raw pixels have an exact length.
            if (size == 0 && medium == "s" && fmt != 100 && !keys.ContainsKey('o'))
                size = w*h*(fmt/8);
            nint ptr = readLocalImage(medium[0],data,Number(keys,'O'),size,MaxTransfer,out int length);
            if (ptr == 0) return null;
            try { data = new ReadOnlySpan<byte>((void*)ptr,length).ToArray(); }
            finally { NativeMemory.Free((void*)ptr); }
        }
        if (!keys.ContainsKey('o')) return data;
        using var stream = new ZLibStream(new MemoryStream(data), CompressionMode.Decompress);
        using var output = new MemoryStream();
        int limit = fmt == 100 ? MaxTransfer : (int)(w*h*(fmt/8));
        Span<byte> buffer = stackalloc byte[16384];
        int n;
        while ((n = stream.Read(buffer)) > 0)
        {
            if (output.Length + n > limit) throw new InvalidDataException();
            output.Write(buffer[..n]);
        }
        return output.ToArray();
    }
}
