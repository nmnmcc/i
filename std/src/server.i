// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// An HTTP server, which is Kestrel of ASP.NET Core. A handler is a function from a request to a response; raising a
// response answers with it at once.
//
//     hello = (request : #Request) -> #Response { http.text("Hello, " <> http.path(request)) }
//     server.listen(hello, 8080)
//
// Requests are answered at the same time, each on a thread of its own, and they share the services of the server.
// A handler that stops the program, such as with 'panic' or an overflow, fails only its own request: the server
// answers 500, reports the error, and goes on. A handler that is waiting is cancelled when its client goes away or
// the server stops.
//
// With a certificate and its key, both in PEM, the server speaks HTTPS:
//
//     server.listen(hello, 443, "0.0.0.0", files.read("fullchain.pem"), files.read("privkey.pem"))
//
// Serving needs '#Network', which 'main' has. A program that uses this module needs ASP.NET Core where it runs; a
// native executable includes it.

(
	std/arrays,
	(Bytes) = std/bytes,
	(catch) = std/failures,
	(#Network) = std/host,
	(#Request, #Response, Handler) = std/http,
	(#Log) = std/log,
	(#Error, #Ok) = std/results,
)

(
	serve,
	listen,
)

--- C# Microsoft.AspNetCore.App
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Http.Features;
using Microsoft.AspNetCore.Server.Kestrel.Https;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using I.Runtime;

// Serves requests with 'answerText' or 'answerBytes' while 'body' runs, which receives the address.
public static R Serving<R>(
    string host,
    long port,
    string certificate,
    string key,
    Func<string, bool> textual,
    Action<string, string, string[], string[], string, Action<long, string[], string[], string>, Action<long, string[], string[], Bytes>> answerText,
    Action<string, string, string[], string[], Bytes, Action<long, string[], string[], string>, Action<long, string[], string[], Bytes>> answerBytes,
    Func<string, R> body)
{
    var endpoint = new IPEndPoint(
        host == "localhost" ? IPAddress.Loopback
        : IPAddress.TryParse(host, out var parsed) ? parsed
        : throw new ProgramStoppedException($"server: '{host}' is not an IP address or 'localhost'."),
        checked((int)port));
    var builder = WebApplication.CreateEmptyBuilder(new WebApplicationOptions());
    // The server ends when 'body' does. The lifetime of ASP.NET would take the signals of the program and ignore them.
    builder.Services.AddSingleton<IHostLifetime>(new Unmanaged());
    var https = certificate.Length == 0 && key.Length == 0 ? null : Https(certificate, key);
    builder.WebHost.UseKestrelCore().ConfigureKestrel(options => options.Listen(endpoint, listen =>
    {
        if (https != null) listen.UseHttps(https);
    }));
    if (https != null) builder.WebHost.UseKestrelHttpsConfiguration();
    var application = builder.Build();
    using var stopping = CancellationTokenSource.CreateLinkedTokenSource(Cancellation.Current);
    var handlers = new Handlers(textual, answerText, answerBytes);
    application.Run(context => Respond(context, handlers, stopping.Token));
    try
    {
        application.StartAsync().GetAwaiter().GetResult();
    }
    catch (IOException e)
    {
        throw new ProgramStoppedException($"server: cannot listen on {host}:{port}: {e.Message}");
    }
    try
    {
        return body(application.Urls.First());
    }
    finally
    {
        stopping.Cancel();
        application.StopAsync().GetAwaiter().GetResult();
        application.DisposeAsync().AsTask().GetAwaiter().GetResult();
    }
}

private sealed record Handlers(
    Func<string, bool> Textual,
    Action<string, string, string[], string[], string, Action<long, string[], string[], string>, Action<long, string[], string[], Bytes>> Text,
    Action<string, string, string[], string[], Bytes, Action<long, string[], string[], string>, Action<long, string[], string[], Bytes>> Binary);

private readonly record struct Answer(long Status, string[] Names, string[] Values, ReadOnlyMemory<byte> Body, string Kind);

// The first certificate of 'certificate' is that of the server, and those that follow lead to its authority.
private static HttpsConnectionAdapterOptions Https(string certificate, string key)
{
    try
    {
        using var own = X509Certificate2.CreateFromPem(certificate, key);
        var chain = new X509Certificate2Collection();
        chain.ImportFromPem(certificate);
        chain.RemoveAt(0);
        return new HttpsConnectionAdapterOptions
        {
            // Not every system can serve with a key that has only been read from PEM.
            ServerCertificate = X509CertificateLoader.LoadPkcs12(own.Export(X509ContentType.Pkcs12), null),
            ServerCertificateChain = chain,
        };
    }
    catch (Exception e) when (e is CryptographicException or ArgumentException)
    {
        throw new ProgramStoppedException("server: the certificate or its key cannot be read: " + e.Message);
    }
}

private sealed class Unmanaged : IHostLifetime
{
    public Task WaitForStartAsync(CancellationToken cancellation) => Task.CompletedTask;

    public Task StopAsync(CancellationToken cancellation) => Task.CompletedTask;
}

// Waits until the program is interrupted or terminated, and calls 'ready' when a signal would end the wait. A
// cancelled task stops waiting.
public static void Interrupted(Action ready)
{
    using var interrupted = CancellationTokenSource.CreateLinkedTokenSource(Cancellation.Current);
    void Stop(PosixSignalContext context)
    {
        context.Cancel = true;
        interrupted.Cancel();
    }
    using var interrupt = PosixSignalRegistration.Create(PosixSignal.SIGINT, Stop);
    using var terminate = PosixSignalRegistration.Create(PosixSignal.SIGTERM, Stop);
    ready();
    interrupted.Token.WaitHandle.WaitOne();
    Cancellation.Current.ThrowIfCancellationRequested();
}

private static async Task Respond(HttpContext context, Handlers handlers, CancellationToken stopping)
{
    var request = context.Request;
    using var received = new MemoryStream();
    await request.Body.CopyToAsync(received, context.RequestAborted);
    var content = received.ToArray();
    // What says that it is text is decoded; anything else stays as it is, so that nothing is lost.
    var textual = content.Length == 0 || handlers.Textual(request.ContentType ?? "");
    var target = context.Features.GetRequiredFeature<IHttpRequestFeature>().RawTarget;
    var names = new List<string>();
    var values = new List<string>();
    foreach (var header in request.Headers)
        foreach (var value in header.Value)
        {
            names.Add(header.Key);
            values.Add(value ?? "");
        }
    Answer response = default;
    using var wanted = CancellationTokenSource.CreateLinkedTokenSource(context.RequestAborted, stopping);
    var answered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
    Workers.Run(() =>
    {
        Cancellation.Current = wanted.Token;
        try
        {
            var method = request.Method;
            var url = $"{request.Scheme}://{request.Host}{target}";
            void Text(long status, string[] n, string[] v, string body) =>
                response = new(status, n, v, Encoding.UTF8.GetBytes(body), "text/plain; charset=utf-8");
            void Binary(long status, string[] n, string[] v, Bytes body) =>
                response = new(status, n, v, body.Memory, "application/octet-stream");
            if (textual)
                handlers.Text(method, url, names.ToArray(), values.ToArray(), Encoding.UTF8.GetString(content), Text, Binary);
            else
                handlers.Binary(method, url, names.ToArray(), values.ToArray(), Bytes.Own(content), Text, Binary);
            answered.SetResult();
        }
        catch (Exception e)
        {
            answered.SetException(e);
        }
        finally
        {
            Cancellation.Current = default;
        }
    });
    try
    {
        await answered.Task;
        Prepare(context.Response, response);
    }
    catch (OperationCanceledException) when (wanted.IsCancellationRequested)
    {
        context.Abort();
        return;
    }
    catch (Exception e)
    {
        Console.Error.WriteLine($"server: {request.Method} {target} failed.");
        global::I.Runtime.Runtime.Report(e);
        context.Response.Headers.Clear();
        response = new(500, [], [], "Internal Server Error"u8.ToArray(), "text/plain; charset=utf-8");
        Prepare(context.Response, response);
    }
    if (response.Body.Length > 0 && response.Status is not (204 or 304))
    {
        context.Response.ContentLength = response.Body.Length;
        await context.Response.Body.WriteAsync(response.Body, context.RequestAborted);
    }
}

// Sets the status and the headers, or throws if the response cannot be sent as it is. A body without a content type
// gets that of its kind.
private static void Prepare(HttpResponse target, Answer response)
{
    if (response.Status is < 200 or > 599)
        throw new ProgramStoppedException($"server: {response.Status} is not the status of a response.");
    target.StatusCode = (int)response.Status;
    for (var i = 0; i < response.Names.Length; i++)
        target.Headers.Append(response.Names[i], response.Values[i]);
    if (response.Body.Length > 0 && target.ContentType == null) target.ContentType = response.Kind;
}

// Threads with a large stack, because recursion is the only loop. A thread waits a while for the next request before
// it ends, and there is one for every request that is being answered, so a handler that waits holds up no other.
private static class Workers
{
    private static readonly ConcurrentQueue<Action> Queue = new();
    private static readonly SemaphoreSlim Ready = new(0);
    private static int idle;

    public static void Run(Action work)
    {
        Queue.Enqueue(work);
        // Claim a thread that waits, or start one.
        while (true)
        {
            var waiting = Volatile.Read(ref idle);
            if (waiting == 0)
            {
                new Thread(Work, 64 * 1024 * 1024) { IsBackground = true }.Start();
                break;
            }
            if (Interlocked.CompareExchange(ref idle, waiting - 1, waiting) == waiting) break;
        }
        Ready.Release();
    }

    private static void Work()
    {
        while (true)
        {
            if (!Ready.Wait(TimeSpan.FromSeconds(10)))
            {
                var waiting = Volatile.Read(ref idle);
                if (waiting > 0 && Interlocked.CompareExchange(ref idle, waiting - 1, waiting) == waiting) return;
                continue;
            }
            if (Queue.TryDequeue(out var work)) work();
            Interlocked.Increment(ref idle);
        }
    }
}

--- i
// Serves requests while 'body' runs, which receives the address, such as "http://127.0.0.1:51234". A port of 0 is
// any port that is free. 'host' is an IP address or "localhost"; "0.0.0.0" is every address of the computer. A
// 'certificate' and its 'key' make the server speak HTTPS.
serve = [A, N, M](
	handler     : Handler[(..N)],
	body        : (String) <- (..M) -> A,
	port        : Int = 0,
	host        : String = "127.0.0.1",
	certificate : String = "",
	key         : String = "",
) <- (network : #Network) -> A {
	answer = (
		method  : String,
		url     : String,
		names   : Array[String],
		values  : Array[String],
		content : http.Body,
		respond : (Int, Array[String], Array[String], String) -> (),
		send    : (Int, Array[String], Array[String], Bytes) -> (),
	) {
		message = #Request(method = method, url = url, headers = arrays.zip(names, values), body = content)
		response = catch(() { handler(message) })
			|> (#Ok(found)) { found }
			 & (#Error(found)) { found }
		sent_names = arrays.map(response.headers, (header : (String, String)) -> String { header.0 })
		sent_values = arrays.map(response.headers, (header : (String, String)) -> String { header.1 })
		response.body
		|> (text : String) { respond(response.status, sent_names, sent_values, text) }
		 & (data : Bytes) { send(response.status, sent_names, sent_values, data) }
	}
	serving(
		host,
		port,
		certificate,
		key,
		(kind : String) -> Bool { http.is_textual(kind) },
		(
			method  : String,
			url     : String,
			names   : Array[String],
			values  : Array[String],
			content : String,
			respond : (Int, Array[String], Array[String], String) -> (),
			send    : (Int, Array[String], Array[String], Bytes) -> (),
		) {
			answer(method, url, names, values, content, respond, send)
		},
		(
			method  : String,
			url     : String,
			names   : Array[String],
			values  : Array[String],
			content : Bytes,
			respond : (Int, Array[String], Array[String], String) -> (),
			send    : (Int, Array[String], Array[String], Bytes) -> (),
		) {
			answer(method, url, names, values, content, respond, send)
		},
		body,
	)
}

// Serves requests until the program is interrupted, with Ctrl+C or a signal to terminate, or its task is cancelled.
listen = [N](
	handler     : Handler[(..N)],
	port        : Int,
	host        : String = "127.0.0.1",
	certificate : String = "",
	key         : String = "",
) <- (log : #Log, network : #Network) {
	serve(
		handler,
		(address : String) {
			interrupted(() { log.info("Listening on " <> address) })
		},
		port,
		host,
		certificate,
		key,
	)
}
