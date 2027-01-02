namespace Nagi.IntegrationTests;

static class Program
{
    // Enter AppKit on the child's original main thread, before any asynchronous work.
#pragma warning disable TUnit0034
    public static Task<int> Main(string[] args) =>
        args is ["--gui", "full" or "none" or "pdf" or "media" or "mirror" or "crt" or "background" or "arrows"] ? Task.FromResult(RunGui(args[1]))
            : MicrosoftTestingPlatformApplication.RunAsync(args);
#pragma warning restore TUnit0034

    static int RunGui(string mode)
    {
        IGuiCheck smoke = mode switch
        {
            "background" => new BackgroundCheck(),
            "crt" => new CrtCheck(),
            "pdf" => new PdfCheck(),
            "mirror" => new MirrorCheck(),
            "media" => new MediaCheck(),
            "arrows" => new ArrowCheck(),
            _ => new SmokeTest(mode)
        };
        using var timeout = new Timer(_ =>
        {
            Console.Error.WriteLine($"Smoke test stalled at {smoke.Status}");
            Environment.Exit(1);
        }, null, 15000, Timeout.Infinite);
        string[] options = ["--clean", "-n", "-i", "NONE"];
        if (mode == "none")
            options = [.. options, "--cmd", "lua vim.o.guifont = 'PlemolJP Console NF:h15,Menlo:h15'"];
        int status = Nagi.Program.Run(options, smoke.Advance, background: true);
        if (status == 0) smoke.Verify();
        return status;
    }
}

interface IGuiCheck
{
    string Status { get; }
    void Advance(Nagi.Neovim.Grid grid, Nagi.Neovim.Rpc rpc);
    void Verify();
}
