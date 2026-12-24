// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// An HTTP server, which is Kestrel of ASP.NET Core. A handler is a function from a request to a response; raising a
// response answers with it at once.
//
//     hello = (request : #Request) -> #Response { http.text("Hello, " <> http.path(request)) }
//     server.listen(hello, 8080)
//
// Requests are answered at the same time, each on a thread of its own, and they share the services of the server.
// 'concurrency' bounds how many, so that a burst of requests waits instead of exhausting the computer.
// A handler that stops the program, such as with 'panic' or an overflow, fails only its own request: the server
// answers 500, reports the error, and goes on. A handler that is waiting is cancelled when its client goes away or
// the server stops. A function that talks over a WebSocket learns from the socket that its client has gone, and is
// cancelled only when the server stops.
//
// The body of a request arrives in parts, when the handler asks for it. 'http.body_text' and 'http.body_bytes' take all
// of it, and a body longer than 'limit' bytes is answered with 413; 'http.each_chunk' takes it as it comes, however long
// it is. 'http.stream' and 'http.events' answer in parts, and 'http.websocket' talks over a WebSocket, whose messages
// are no longer than 'limit'.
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
using System.Net.WebSockets;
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
    long concurrency,
    long connections,
    Action<string, string, string[], string[], bool, Stream, Action<string>, Action,
        Action<long, string[], string[], string>,
        Action<long, string[], string[], Bytes>,
        Action<long, string[], string[], Action<Action<Bytes>>>,
        Action<long, string[], string[], Action<WebSocket>>> answer,
    Func<string, R> body)
{
    if (concurrency < 1) throw new ProgramStoppedException("server: 'concurrency' must be greater than 0.");
    if (connections < 1) throw new ProgramStoppedException("server: 'connections' must be greater than 0.");
    // .NET loads an assembly when it is first needed, and remembers a failure for good. The one that writes the first
    // line of every response is loaded now, so that a server that once has no file to open it with can still recover.
    _ = Microsoft.AspNetCore.WebUtilities.ReasonPhrases.GetReasonPhrase(200);
    var endpoint = new IPEndPoint(
        host == "localhost" ? IPAddress.Loopback
        : IPAddress.TryParse(host, out var parsed) ? parsed
        : throw new ProgramStoppedException($"server: '{host}' is not an IP address or 'localhost'."),
        checked((int)port));
    var builder = WebApplication.CreateEmptyBuilder(new WebApplicationOptions());
    // The server ends when 'body' does. The lifetime of ASP.NET would take the signals of the program and ignore them.
    builder.Services.AddSingleton<IHostLifetime>(new Unmanaged());
    var https = certificate.Length == 0 && key.Length == 0 ? null : Https(certificate, key);
    builder.WebHost.UseKestrelCore().ConfigureKestrel(options =>
    {
        // A handler decides how much of a body it takes.
        options.Limits.MaxRequestBodySize = null;
        // A program can only hold so many files open, and every connection is one.
        options.Limits.MaxConcurrentConnections = connections;
        options.Listen(endpoint, listen =>
        {
            if (https != null) listen.UseHttps(https);
        });
    });
    if (https != null) builder.WebHost.UseKestrelHttpsConfiguration();
    var application = builder.Build();
    using var stopping = CancellationTokenSource.CreateLinkedTokenSource(Cancellation.Current);
    var handler = new Handler(answer);
    // A client that no longer answers is found out.
    var alive = TimeSpan.FromSeconds(30);
    application.UseWebSockets(new WebSocketOptions { KeepAliveInterval = alive, KeepAliveTimeout = alive });
    var places = new Places((int)Math.Min(concurrency, int.MaxValue));
    application.Run(context => Respond(context, handler, places, stopping.Token));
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

private sealed record Handler(
    Action<string, string, string[], string[], bool, Stream, Action<string>, Action,
        Action<long, string[], string[], string>,
        Action<long, string[], string[], Bytes>,
        Action<long, string[], string[], Action<Action<Bytes>>>,
        Action<long, string[], string[], Action<WebSocket>>> Answer);

// How many requests are answered at the same time. A handler holds a place in 'Running' while it computes its answer.
// An answer that stays open, in parts or over a WebSocket, gives the place back and takes one of those for open answers,
// so that open ones never keep other requests waiting.
private sealed class Places(int most)
{
    public readonly SemaphoreSlim Running = new(most);
    private int open;

    public bool TryOpen()
    {
        if (Interlocked.Increment(ref open) <= most) return true;
        Interlocked.Decrement(ref open);
        return false;
    }

    public void Closed() => Interlocked.Decrement(ref open);
}

// What a handler answers: a body, a function that writes it in parts, or a function that talks over a WebSocket.
private readonly record struct Answered(
    long Status,
    string[] Names,
    string[] Values,
    ReadOnlyMemory<byte> Body,
    string Kind,
    Action<Action<Bytes>> Parts = null,
    Action<WebSocket> Talk = null);

// The request cannot be read further, or its body is longer than the handler may take whole. Both leave the handler as
// a cancellation does, so that 'ensure' releases what it holds.
private sealed class Lost : OperationCanceledException
{
}

private sealed class TooLarge : OperationCanceledException
{
}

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

private static async Task Respond(HttpContext context, Handler handler, Places places, CancellationToken stopping)
{
    var request = context.Request;
    var target = context.Features.GetRequiredFeature<IHttpRequestFeature>().RawTarget;
    var names = new List<string>();
    var values = new List<string>();
    foreach (var header in request.Headers)
        foreach (var value in header.Value)
        {
            names.Add(header.Key);
            values.Add(value ?? "");
        }
    var arrives = context.Features.Get<IHttpRequestBodyDetectionFeature>()?.CanHaveBody ?? false;
    Answered response = default;
    using var wanted = CancellationTokenSource.CreateLinkedTokenSource(context.RequestAborted, stopping);
    var answered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
    try
    {
        // A request that waits for a place costs no thread.
        await places.Running.WaitAsync(wanted.Token);
    }
    catch (OperationCanceledException)
    {
        context.Abort();
        return;
    }
    var holds = true;
    void Work()
    {
        Cancellation.Current = wanted.Token;
        try
        {
            handler.Answer(
                request.Method,
                $"{request.Scheme}://{request.Host}{target}",
                names.ToArray(),
                values.ToArray(),
                arrives,
                arrives ? request.Body : Stream.Null,
                _ => throw new Lost(),
                () => throw new TooLarge(),
                (status, n, v, body) =>
                    response = new(status, n, v, Encoding.UTF8.GetBytes(body), "text/plain; charset=utf-8"),
                (status, n, v, body) => response = new(status, n, v, body.Memory, "application/octet-stream"),
                (status, n, v, parts) => response = new(status, n, v, default, "application/octet-stream", parts),
                (status, n, v, talk) => response = new(status, n, v, default, "", Talk: talk));
            // What writes the body, or talks, runs on this thread, whose stack is as deep as that of the handler.
            if (response.Parts != null || response.Talk != null)
            {
                if (places.TryOpen())
                {
                    places.Running.Release();
                    holds = false;
                    try
                    {
                        if (response.Parts != null) Flow(context, response, wanted.Token);
                        else response = Accept(context, response, stopping);
                    }
                    finally
                    {
                        places.Closed();
                    }
                }
                else response = Plain(context.Response, 503, "Service Unavailable");
            }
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
    }
    try
    {
        Workers.Run(Work);
        await answered.Task;
        if (response.Parts != null || response.Talk != null) return;
        Prepare(context.Response, response);
    }
    catch (TooLarge) when (!context.Response.HasStarted)
    {
        response = Plain(context.Response, 413, "Content Too Large");
    }
    catch (Exception e) when (e is Lost
        || (response.Talk == null ? wanted.Token : stopping).IsCancellationRequested)
    {
        context.Abort();
        return;
    }
    catch (Exception e)
    {
        Console.Error.WriteLine($"server: {request.Method} {target} failed.");
        global::I.Runtime.Runtime.Report(e);
        // Once a part of the response is on its way, only closing the connection says that it is not complete.
        if (context.Response.HasStarted)
        {
            context.Abort();
            return;
        }
        response = Plain(context.Response, 500, "Internal Server Error");
    }
    finally
    {
        if (holds) places.Running.Release();
    }
    if (response.Body.Length > 0 && response.Status is not (204 or 304))
    {
        context.Response.ContentLength = response.Body.Length;
        await context.Response.Body.WriteAsync(response.Body, context.RequestAborted);
    }
}

// Turns the connection into a WebSocket and talks over it, if that is what the request asks for. The result is what is
// left to send. A client that goes away is not a reason to cancel the function that talks, which learns of it from the
// socket and can then finish its work.
private static Answered Accept(HttpContext context, Answered response, CancellationToken stopping)
{
    if (!context.WebSockets.IsWebSocketRequest) return Plain(context.Response, 426, "Upgrade Required");
    for (var i = 0; i < response.Names.Length; i++)
        context.Response.Headers.Append(response.Names[i], response.Values[i]);
    using var socket = context.WebSockets.AcceptWebSocketAsync().GetAwaiter().GetResult();
    Cancellation.Current = stopping;
    try
    {
        response.Talk(socket);
    }
    catch (Exception)
    {
        // The client is told that the connection did not end as it should.
        using var patience = new CancellationTokenSource(TimeSpan.FromSeconds(1));
        var reason = stopping.IsCancellationRequested
            ? WebSocketCloseStatus.EndpointUnavailable
            : WebSocketCloseStatus.InternalServerError;
        try
        {
            socket.CloseOutputAsync(reason, null, patience.Token).GetAwaiter().GetResult();
        }
        catch (Exception e) when (e is OperationCanceledException or WebSocketException or IOException
            or ObjectDisposedException or InvalidOperationException)
        {
        }
        throw;
    }
    return response;
}

// The response of the server itself, in place of that of a handler.
private static Answered Plain(HttpResponse target, int status, string text)
{
    target.Headers.Clear();
    var response = new Answered(status, [], [], Encoding.UTF8.GetBytes(text), "text/plain; charset=utf-8");
    Prepare(target, response);
    return response;
}

// Sends the parts of a body as they are written. A client that no longer reads cancels the function that writes them.
private static void Flow(HttpContext context, Answered response, CancellationToken cancellation)
{
    var target = context.Response;
    Prepare(target, response);
    if (HttpMethods.IsHead(context.Request.Method) || response.Status is 204 or 304) return;
    context.Features.GetRequiredFeature<IHttpResponseBodyFeature>().DisableBuffering();
    target.StartAsync(cancellation).GetAwaiter().GetResult();
    // Tasks of the function can write at the same time, and it can keep what it writes with.
    var gate = new object();
    var open = true;
    try
    {
        response.Parts(part =>
        {
            lock (gate)
            {
                if (!open) throw new ProgramStoppedException("server: the response has ended.");
                if (part.Length == 0) return;
                try
                {
                    target.Body.WriteAsync(part.Memory, cancellation).AsTask().GetAwaiter().GetResult();
                    target.Body.FlushAsync(cancellation).GetAwaiter().GetResult();
                }
                catch (IOException)
                {
                    throw new Lost();
                }
            }
        });
    }
    finally
    {
        lock (gate) open = false;
    }
}

// Sets the status and the headers, or throws if the response cannot be sent as it is. A body without a content type
// gets that of its kind.
private static void Prepare(HttpResponse target, Answered response)
{
    if (response.Status is < 200 or > 599)
        throw new ProgramStoppedException($"server: {response.Status} is not the status of a response.");
    target.StatusCode = (int)response.Status;
    for (var i = 0; i < response.Names.Length; i++)
        target.Headers.Append(response.Names[i], response.Values[i]);
    if ((response.Body.Length > 0 || response.Parts != null) && target.ContentType == null)
        target.ContentType = response.Kind;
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
        // Claim a thread that waits, or start one. The work is queued only then, so that none is left behind, to be
        // done after its request has ended, when no thread can be started.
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
        Queue.Enqueue(work);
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
// 'certificate' and its 'key' make the server speak HTTPS. 'limit' is the most bytes of a request body that a handler
// can take whole. 'concurrency' is the most requests whose answers are computed at the same time; further ones wait.
// Answers that stay open, in parts or over a WebSocket, are counted by themselves, up to the same number, and a further
// one is answered with 503. 'connections' is the most connections that are open at the same time; the server closes
// further ones as they arrive, so that they cannot use up what the system lets a program hold open.
serve = [A, N, M](
	handler     : Handler[(..N)],
	body        : (String) <- (..M) -> A,
	port        : Int = 0,
	host        : String = "127.0.0.1",
	certificate : String = "",
	key         : String = "",
	limit       : Int = 30000000,
	concurrency : Int = 1024,
	connections : Int = 8192,
) <- (network : #Network) -> A {
	answer = (
		method    : String,
		url       : String,
		names     : Array[String],
		values    : Array[String],
		arrives   : Bool,
		source    : System.IO.Stream,
		lost      : (String) -> (),
		oversized : () -> (),
		respond   : (Int, Array[String], Array[String], String) -> (),
		send      : (Int, Array[String], Array[String], Bytes) -> (),
		flow      : (Int, Array[String], Array[String], ((Bytes) -> ()) -> ()) -> (),
		upgrade   : (Int, Array[String], Array[String], (System.Net.WebSockets.WebSocket) -> ()) -> (),
	) {
		content = arrives |> (#True()) { http.arriving(source, limit, lost, oversized) } & (#False()) { "" }
		message = #Request(method = method, url = url, headers = arrays.zip(names, values), body = content)
		response = catch(() { handler(message) })
			|> (#Ok(found)) { found }
			 & (#Error(found)) { found }
		sent_names = arrays.map(response.headers, (header : (String, String)) -> String { header.0 })
		sent_values = arrays.map(response.headers, (header : (String, String)) -> String { header.1 })
		response.body
		|> (text : String) { respond(response.status, sent_names, sent_values, text) }
		 & (data : Bytes) { send(response.status, sent_names, sent_values, data) }
		 & (stream : http.#Stream) { flow(response.status, sent_names, sent_values, stream.chunks) }
		 & (socket : http.#Upgrade) {
			upgrade(response.status, sent_names, sent_values, (raw : System.Net.WebSockets.WebSocket) {
				talking = http.linked(raw, limit)
				socket.serve(talking)
				talking.close()
			})
		 }
	}
	serving(host, port, certificate, key, concurrency, connections, answer, body)
}

// Serves requests until the program is interrupted, with Ctrl+C or a signal to terminate, or its task is cancelled.
listen = [N](
	handler     : Handler[(..N)],
	port        : Int,
	host        : String = "127.0.0.1",
	certificate : String = "",
	key         : String = "",
	limit       : Int = 30000000,
	concurrency : Int = 1024,
	connections : Int = 8192,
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
		limit,
		concurrency,
		connections,
	)
}
