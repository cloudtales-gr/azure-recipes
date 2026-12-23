// Calls TARGET with a plain HttpClient, so the listener can record what .NET offers. Run with: dotnet run client.cs
#:property PublishAot=false
using System.Runtime.InteropServices;
using System.Security.Cryptography;

var v = SafeEvpPKeyHandle.OpenSslVersion;
Console.WriteLine($".NET {Environment.Version} on {RuntimeInformation.OSDescription}, OpenSSL {v >> 28}.{(v >> 20) & 0xFF}.{(v >> 4) & 0xFF}");

using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(10) };
for (var i = 0; i < 5; i++)
{
    try { await http.GetAsync(Environment.GetEnvironmentVariable("TARGET")); }
    catch (Exception e) when (e is HttpRequestException or TaskCanceledException) { } // the listener always hangs up
}
