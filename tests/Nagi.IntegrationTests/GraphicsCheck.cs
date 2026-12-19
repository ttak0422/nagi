using System.Runtime.InteropServices;
using Nagi.Kitty;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class GraphicsCheck
{
    [DllImport("MacView")] static extern nint currentTexture();
    [DllImport("TextureProbe")] static extern int cellPixel(nint texture, int x, int y);
    [DllImport("TextureProbe")] static extern int hasInk(nint texture);

    [DllImport("TextureProbe")] static extern int continuousLines(nint texture);
    [DllImport("TextureProbe")] static extern int branchInk(nint texture, int column, int foreground);

    [DllImport("TextureProbe")] static extern int cursorMatches(nint texture, int x, int y, int width, int height, int rgb);

    public static void CheckCursor(Grid grid, int width, int height)
    {
        if (cursorMatches(currentTexture(), grid.X, grid.Y, width, height, 0x28c196) == 0)
            throw new IOException($"Unexpected cursor pixels for {grid.Cursor.Style}");
    }

    public static void CheckLines()
    {
        if (continuousLines(currentTexture()) == 0)
            throw new IOException("Broken line, junction, double stroke or full block");
    }

    public static void CheckBranches(Grid grid)
    {
        // Edge contacts in code point order. Node pairs differ only at the center.
        const int L = 1, R = 2, U = 4, D = 8, All = L|R|U|D, Center = 16;
        ReadOnlySpan<int> paths = [
            L|R, U|D, L, R, U, D, R|D, L|D, R|U, L|U,
            U|D|R, U|D|R, U|D|R, U|D|L, U|D|L, U|D|L,
            L|R|D, L|R|D, L|R|D, L|R|U, L|R|U, L|R|U,
            All, All, All, All, All, All, All, All
        ];
        ReadOnlySpan<int> nodes = [
            0, R, L, L|R, D, U, U|D, R|D, L|D, R|U, L|U, U|D|R, U|D|L, L|R|D, L|R|U, All
        ];
        var texture = currentTexture();
        for (int x = 0; x < paths.Length + nodes.Length * 2; x++)
        {
            int code = 0xf5d0 + x;
            if (grid[0][x].Text != ((char)code).ToString()) throw new IOException($"Branch U+{code:X} shifted");
            int ink = branchInk(texture, x, 0x35bcdc);
            if (ink < 0) throw new IOException($"Blank branch U+{code:X}");
            int expected = x < paths.Length ? paths[x] : nodes[(x-paths.Length)/2] | (code % 2 == 0 ? Center : 0);
            if (x < paths.Length) ink &= All;
            if (ink != expected) throw new IOException($"Branch U+{code:X}: expected {expected}, got {ink}");
        }
    }

    public static bool HasInk() => hasInk(currentTexture()) != 0;
    static int Pixel(int x, int y) => cellPixel(currentTexture(), x, y);

    int step, x, y, original;
    public int Step => step;
    public bool Done => step == 17;

    public void Advance(Grid grid, Rpc rpc)
    {
        void Lua(string code) => rpc.Send("nvim_command", "lua " + code);
        void Check(int expected) => CheckAt(x,y,expected);
        void CheckAt(int x, int y, int expected)
        {
            int actual = Pixel(x,y);
            if (actual != expected) throw new IOException($"Kitty step {step}: expected {expected:X6}, got {actual:X6}");
        }
        switch (step)
        {
            case 0:
                x = grid.X; y = grid.Y;
                original = Pixel(x,y);
                Lua("""
                    vim.api.nvim_ui_send('\27_Ga=T,f=24,s=1,v=1,i=7,c=2,r=1,C=1;/wAA\27\\')
                    """);
                break;
            case 1:
                Check(0xff0000);
                // A rejected replacement must leave the original intact.
                Lua("""
                    vim.api.nvim_ui_send('\27_Ga=T,f=32,s=1,v=1,i=7;!!!\27\\\27_Ga=p,i=7,p=1,c=2,r=1\27\\')
                    """);
                break;
            case 2:
                Check(0xff0000);
                Lua("""
                    vim.api.nvim_ui_send('\27_Ga=d,d=I,i=7,q=2\27\\')
                    """);
                break;
            case 3:
                Check(original);
                Lua("""
                    vim.api.nvim_ui_send('\27_Ga=t,f=100,i=8,m=1,q=2;iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAA\27\\'); vim.api.nvim_ui_send('\27_Gm=0;DElEQVR4nGNg+M8AAAICAQB7CYF4AAAAAElFTkSuQmCC\27\\\27_Ga=p,i=8,c=2,r=1,q=2\27\\')
                    """);
                break;
            case 4:
                Check(0x00ff00);
                Lua("""
                    vim.api.nvim_ui_send('\27_Ga=d,d=I,i=8,q=2\27\\\27_Ga=T,f=32,i=42,s=1,v=1,c=2,r=1,U=1,q=2;AAD//w==\27\\'); vim.api.nvim_set_hl(0,'KittyTest',{fg=42}); vim.api.nvim_buf_set_extmark(0,vim.api.nvim_create_namespace('kitty-test'),99,0,{virt_text={{vim.fn.nr2char(0x10eeee)..'\u{305}\u{305}'..vim.fn.nr2char(0x10eeee),'KittyTest'}},virt_text_win_col=0})
                    """);
                break;
            case 5:
                x = 0;
                if (!KittyGraphics.Placeholder(grid.Cells[y*grid.Width+x].Text)) return;
                Check(0x0000ff);
                x++;
                Check(0x0000ff);
                x = 10; y = 4;
                original = Pixel(x,y);
                Lua("""
                    local png = vim.base64.decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNg+M8AAAICAQB7CYF4AAAAAElFTkSuQmCC')
                    vim.g.nagi_test_img = vim.ui.img.set(png, {row=5, col=11, width=2, height=1})
                    """);
                break;
            case 6:
                Check(0x00ff00);
                Lua("vim.ui.img.set(vim.g.nagi_test_img, {row=7, col=15})");
                break;
            case 7:
                Check(original);
                x = 14; y = 6;
                Check(0x00ff00);
                Lua("vim.ui.img.del(vim.g.nagi_test_img)");
                break;
            case 8:
                if (Pixel(x,y) == 0x00ff00) throw new IOException("vim.ui.img.del left pixels behind");
                x = grid.X; y = grid.Y;
                Lua("""
                    local path = vim.fn.tempname()
                    vim.g.check_file = path
                    local f = assert(io.open(path,'wb')); assert(f:write('x'..string.char(255,0,0)..'x')); f:close()
                    vim.api.nvim_ui_send('\27_Ga=T,i=72,t=f,S=3,O=1,f=24,s=1,v=1,r=1,c=2,q=2;'..vim.base64.encode(path)..'\27\\')
                    """);
                break;
            case 9:
                Check(0xff0000);
                Lua("""
                    local path = vim.g.check_file
                    assert(vim.fn.filereadable(path)==1)
                    local tmp = path..'-tty-graphics-protocol'
                    vim.g.check_tmp = tmp
                    assert(vim.fn.rename(path,tmp)==0)
                    vim.api.nvim_ui_send('\27_Ga=T,i=72,t=t,S=3,O=1,f=24,s=1,v=1,r=1,c=2,q=2;'..vim.base64.encode(tmp)..'\27\\')
                    """);
                break;
            case 10:
                Check(0xff0000);
                Lua("""
                    assert(vim.fn.filereadable(vim.g.check_tmp)==0)
                    local ffi = require('ffi')
                    ffi.cdef[[
                      int shm_open(const char *, int, ...); int shm_unlink(const char *);
                      int close(int); int ftruncate(int,int64_t);
                      void *mmap(void *,size_t,int,int,int,int64_t); int munmap(void *,size_t);
                    ]]
                    local C = ffi.C
                    local name = '/nagi-test-'..vim.fn.getpid()
                    vim.g.check_shm = name
                    local fd = C.shm_open(name,0xA02,ffi.new('int',384))
                    assert(fd>=0 and C.ftruncate(fd,10)==0)
                    local addr = C.mmap(nil,10,3,1,fd,0)
                    assert(addr~=ffi.cast('void *',-1))
                    ffi.copy(addr,string.char(0,255,0,0,255,0,255,0,255,0),10)
                    C.munmap(addr,10)
                    C.close(fd)
                    vim.api.nvim_ui_send('\27_Ga=T,i=72,t=s,f=32,s=2,v=1,O=1,S=8,r=1,c=4,q=2;'..vim.base64.encode(name)..'\27\\')
                    """);
                break;
            case 11:
                Check(0xff0000);
                CheckAt(x+3,y,0x00ff00);
                Lua("""
                    assert(require('ffi').C.shm_unlink(vim.g.check_shm)~=0)
                    vim.api.nvim_ui_send('\27_Ga=f,f=32,i=72,r=1,X=1,x=0,y=0,s=1,v=1,o=z,q=2;eJxjYPj/HwADAQH/\27\\')
                    """);
                break;
            case 12:
                Check(0x0000ff);
                CheckAt(x+3,y,0x00ff00);
                Lua("""
                    vim.api.nvim_ui_send('\27_Ga=f,f=32,i=72,c=1,x=0,y=0,s=1,v=1,z=80,q=2;//8A/w==\27\\\27_Ga=a,i=72,r=1,z=80,s=3,v=2,q=2\27\\')
                    """);
                break;
            case 13:
                Check(0xffff00);
                CheckAt(x+3,y,0x00ff00);
                Lua("""
                    vim.api.nvim_ui_send('\27_Ga=a,s=1,i=72,c=1,q=2\27\\')
                    """);
                break;
            case 14:
                Check(0x0000ff);
                Lua("""
                    vim.api.nvim_ui_send('\27_Ga=c,i=72,r=2,c=1,w=1,h=1,x=1,C=1,q=2\27\\')
                    """);
                break;
            case 15:
                Check(0x0000ff);
                CheckAt(x+3,y,0xffff00);
                Lua("""
                    local ui = vim.api.nvim_list_uis()[1]
                    assert(ui.rgb and ui.ext_linegrid and ui.ext_multigrid and vim.g.nagi)
                    vim.api.nvim_set_hl(0,'NagiRGB',{fg=0x19A7D3,bg=0xC73562})
                    vim.api.nvim_set_hl(0,'NagiInverse',{fg=0x19A7D3,bg=0xC73562,reverse=true})
                    vim.api.nvim_buf_set_extmark(0,vim.api.nvim_create_namespace('nagi-color-test'),99,0,{
                      virt_text={{'  ','NagiRGB'},{'  ','NagiInverse'}},virt_text_win_col=20})
                    """);
                break;
            case 16:
                CheckAt(20,grid.Y,0xC73562);
                CheckAt(22,grid.Y,0x19A7D3);
                rpc.Send("nvim_command", "qa!");
                break;
        }
        step++;
    }
}
