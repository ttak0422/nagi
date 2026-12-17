using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.Kitty;

sealed partial class KittyGraphics
{
    [DllImport("MacView")] static extern nint composeFrame(nint background, nint source,
        int width, int height, int sx, int sy, int w, int h, int x, int y, int copy, uint rgba);

    sealed record Frame(nint Handle, int Cost, int Gap);
    sealed class Image(nint handle, int cost, int width, int height) : IDisposable
    {
        public readonly int Width = width, Height = height;
        public readonly List<Frame> Frames = [new(handle,cost,0)];
        public int Index, Mode = 1;
        public uint Loops = 1, Completed;
        public long Due = long.MaxValue;
        public int Cost => Frames.Sum(f => f.Cost);
        public nint Handle => Frames[Index].Handle;
        public void Dispose() { foreach (var f in Frames) releaseImage(f.Handle); }

        public void Schedule(long now)
        {
            int gap = Frames[Index].Gap;
            Due = Mode == 1 || Frames.Count < 2 || (Mode == 2 && Index == Frames.Count-1)
                || !Frames.Exists(f => f.Gap > 0) ? long.MaxValue : now + (gap <= 0 ? 0 : Math.Max(17, gap));
        }

        public bool Advance(long now)
        {
            if (Due > now) return false;
            int old = Index;
            for (int i = 0; i < Frames.Count; i++)
            {
                if (Index == Frames.Count-1)
                {
                    if (Mode == 2 || (Loops > 1 && ++Completed >= Loops-1))
                    {
                        if (Mode == 3) Mode = 1;
                        break;
                    }
                    Index = 0;
                }
                else Index++;
                if (Frames[Index].Gap > 0) break;
            }
            Schedule(now);
            return Index != old;
        }
    }

    // The RPC reader alone owns images and the backing bitmap. It sleeps until
    // input arrives or the earliest visible playback deadline, whichever is first.
    public int Tick(Grid g)
    {
        long now = Environment.TickCount64, due = long.MaxValue;
        foreach (var item in placements)
        {
            var image = images[item.Id];
            if (image.Due == long.MaxValue || (!item.Virtual && (item.X >= g.Width || item.Y >= g.Height))) continue;
            if (item.Virtual && !HasPlaceholder(g,item.Id)) continue;
            if (image.Advance(now)) InvalidateImage(item.Id,g);
            due = Math.Min(due,image.Due);
        }
        return due == long.MaxValue ? Timeout.Infinite : (int)Math.Clamp(due-now,1,int.MaxValue);
    }

    static bool HasPlaceholder(Grid g, uint id)
    {
        foreach (var cell in g.Cells)
            if (Placeholder(cell.Text) && g.Colors(cell.Style,false).fg == (id & 0xffffff)) return true;
        foreach (var layer in g.VisibleLayers)
        {
            if (!layer.Separate) continue;
            for (int y = 0; y < layer.Height; y++)
                foreach (var cell in layer[y])
                    if (Placeholder(cell.Text) && g.Colors(cell.Style,false).fg == (id & 0xffffff)) return true;
        }
        return false;
    }

    void InvalidateImage(uint id, Grid g)
    {
        foreach (var item in placements) if (item.Id == id) Invalidate(item,g);
    }

    static int Gap(Dictionary<char,string> k)
        => k.TryGetValue('z',out var z) ? int.TryParse(z,out int n) ? n : throw new FormatException() : 0;

    string Control(Dictionary<char,string> k, uint id, Grid g)
    {
        if (!images.TryGetValue(id,out var image)) return "ENOENT:image";
        uint mode = Number(k,'s'), target = Number(k,'c'), row = Number(k,'r'), loops = Number(k,'v');
        int gap = Gap(k);
        if (mode > 3 || target > image.Frames.Count || row > image.Frames.Count) return "EINVAL:animation";
        if (gap != 0 && row != 0)
        {
            int i = (int)row-1;
            image.Frames[i] = image.Frames[i] with { Gap = gap };
        }
        if (loops != 0) image.Loops = loops;
        if (mode != 0)
        {
            if (mode == 1 || image.Mode == 1) image.Completed = 0;
            image.Mode = (int)mode;
        }
        if (target != 0 && target-1 != image.Index)
        {
            image.Index = (int)target-1;
            InvalidateImage(id,g);
        }
        image.Schedule(Environment.TickCount64);
        return "OK";
    }

    // a=f uploads a new rectangle; a=c copies a rectangle from another frame.
    string Compose(Dictionary<char,string> k, uint id, Grid g, nint pixels = 0, uint w = 0, uint h = 0)
    {
        if (!images.TryGetValue(id,out var image)) return "ENOENT:image";
        bool copyFrame = pixels == 0;
        var frames = image.Frames;
        uint r = Number(k,'r'), c = Number(k,'c');
        if (r > frames.Count || c > frames.Count || (copyFrame && (r == 0 || c == 0))) return "ENOENT:frame";
        uint x = Number(k,'x'), y = Number(k,'y'), sx = 0, sy = 0;
        if (copyFrame)
        {
            pixels = frames[(int)r-1].Handle;
            w = Number(k,'w',(uint)image.Width); h = Number(k,'h',(uint)image.Height);
            sx = Number(k,'X'); sy = Number(k,'Y');
        }
        if (w == 0 || h == 0 || w > image.Width || h > image.Height ||
            x > image.Width-w || y > image.Height-h || sx > image.Width-w || sy > image.Height-h)
            return "EINVAL:rectangle";
        if (copyFrame && r == c && sx < x+w && x < sx+w && sy < y+h && y < sy+h) return "EINVAL:overlap";
        uint dest = copyFrame ? c : r;
        int index = dest == 0 ? frames.Count : (int)dest-1;
        Frame? old = dest == 0 ? null : frames[index];
        int cost = image.Width * image.Height * 4;
        int total = bytes + cost - (old?.Cost ?? 0);
        if (total > MaxBytes || (old == null && frames.Count >= 1024)) return "ENOSPC:frames";
        int gap = copyFrame ? 0 : Gap(k);
        nint background = old?.Handle ?? (c == 0 ? 0 : frames[(int)c-1].Handle);
        nint result = composeFrame(background,pixels,image.Width,image.Height,(int)sx,(int)sy,(int)w,(int)h,
            (int)x,(int)y,Number(k,copyFrame ? 'C' : 'X') == 1 ? 1 : 0,copyFrame ? 0 : Number(k,'Y'));
        if (result == 0) return "ENOMEM:frame";
        var next = new Frame(result,cost,gap == 0 ? old?.Gap ?? 40 : gap);
        if (old == null) frames.Add(next);
        else { frames[index] = next; releaseImage(old.Handle); }
        bytes = total;
        if (image.Index == index) InvalidateImage(id,g);
        if (image.Due == long.MaxValue || image.Index == index) image.Schedule(Environment.TickCount64);
        return "OK";
    }
}
