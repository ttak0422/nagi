using Nagi.IntegrationTests;

var smoke = new SmokeTest();
using var timeout = new Timer(_ =>
{
    Console.Error.WriteLine($"Smoke test stalled at {smoke.Status}");
    Environment.Exit(1);
}, null, 15000, Timeout.Infinite);
int status = Nagi.Program.Run(["--clean", "-n", "-i", "NONE"], smoke.Advance, background: true);
if (status == 0) smoke.Verify();
return status;
