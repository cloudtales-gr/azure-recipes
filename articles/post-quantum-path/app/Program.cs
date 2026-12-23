// The same call as client.cs, made from inside App Service. /probe calls TARGET and nothing else.
using System.Runtime.InteropServices;
using System.Security.Cryptography;

var app = WebApplication.CreateBuilder(args).Build();
var target = Environment.GetEnvironmentVariable("TARGET");
var http = new HttpClient { Timeout = TimeSpan.FromSeconds(10) };

app.MapGet("/probe", async () =>
{
    try { await http.GetAsync(target); }
    catch (Exception e) when (e is HttpRequestException or TaskCanceledException) { } // the listener always hangs up
    var v = SafeEvpPKeyHandle.OpenSslVersion;
    return $".NET {Environment.Version} on {RuntimeInformation.OSDescription}, OpenSSL {v >> 28}.{(v >> 20) & 0xFF}.{(v >> 4) & 0xFF}";
});
app.Run();
