// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// An HTTP server, which is Kestrel of ASP.NET Core. A handler is a function from a request to a response; raising a
// response answers with it at once.
//
//     hello = (request : #Request) -> #Response { http.text("Hello, " <> http.path(request)) }
//     server.listen(hello, 8080)
//
// Requests are answered at the same time, each as a task, and they share the services of the server.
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
// On one port it speaks HTTP/1.1 and HTTP/2, also without HTTPS to a client that begins with HTTP/2.
//
// Serving needs '#Network', which 'main' has. A program that uses this module needs ASP.NET Core where it runs; a
// native executable includes it.

(
	std/arrays,
	(Bytes) = std/bytes,
	(catch) = std/failures,
	(#Network) = std/host,
	(#Request, Handler) = std/http,
	(#Log) = std/log,
	(#Error, #Ok) = std/results,
	(#Duration) = std/time,
)

(
	serve,
	listen,
)

--- C# pure Microsoft.AspNetCore.App
using System;
using System.Buffers;
using System.Collections.Generic;
using System.IO;
using System.IO.Pipelines;
using System.Linq;
using System.Net;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Threading;
using System.Threading.Channels;
using System.Threading.Tasks;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Connections;
using Microsoft.AspNetCore.Connections.Features;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Http.Features;
using Microsoft.AspNetCore.Server.Kestrel.Core;
using Microsoft.AspNetCore.Server.Kestrel.Core.Features;
using Microsoft.AspNetCore.Server.Kestrel.Https;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using I.Runtime;

// Serves requests with 'answerText' or 'answerBytes' while 'body' runs, which receives the address.
public static async ValueTask<R> Serving<R>(
    string host,
    long port,
    string certificate,
    string key,
    long concurrency,
    long connections,
    long quiet,
    Func<string, string, string[], string[], bool, Stream, Action<string>, Action,
        Action<long, string[], string[], string>,
        Action<long, string[], string[], Bytes>,
        Action<long, string[], string[], Func<Func<Bytes, ValueTask>, Action<string[], string[]>, ValueTask>>,
        Action<long, string[], string[], Func<WebSocket, ValueTask>>,
        ValueTask> answer,
    Func<string, ValueTask<R>> body,
    [Need] Network network)
{
    if (concurrency < 1) throw new ProgramStoppedException("server: 'concurrency' must be greater than 0.");
    if (connections < 1) throw new ProgramStoppedException("server: 'connections' must be greater than 0.");
    if (quiet < 1) throw new ProgramStoppedException("server: 'quiet' must be greater than 0.");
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
    var prior = new PriorKnowledge(new KestrelServerLimits().KeepAliveTimeout);
    // A client that no longer answers is found out.
    var interval = TimeSpan.FromMilliseconds(Math.Min(quiet, int.MaxValue));
    var patience = TimeSpan.FromSeconds(30);
    builder.WebHost.UseKestrelCore().ConfigureKestrel(options =>
    {
        // A handler decides how much of a body it takes.
        options.Limits.MaxRequestBodySize = null;
        options.ResponseHeaderEncodingSelector = _ => Encoding.UTF8;
        // A program can only hold so many files open, and every connection is one.
        options.Limits.MaxConcurrentConnections = connections;
        // The least that Kestrel takes is a second.
        options.Limits.Http2.KeepAlivePingDelay = interval < TimeSpan.FromSeconds(1) ? TimeSpan.FromSeconds(1) : interval;
        options.Limits.Http2.KeepAlivePingTimeout = patience;
        options.Listen(endpoint, listen =>
        {
            // With HTTPS, both sides agree on the version of HTTP when they connect.
            if (https != null) listen.UseHttps(https);
            else listen.Use(prior.Part);
        });
        if (https == null) options.Listen(prior, listen => listen.Protocols = HttpProtocols.Http2);
    });
    if (https != null) builder.WebHost.UseKestrelHttpsConfiguration();
    else builder.Services.AddSingleton<IConnectionListenerFactory>(prior);
    var application = builder.Build();
    using var stopping = CancellationTokenSource.CreateLinkedTokenSource(Fiber.Cancellation);
    var handler = new Handler(answer);
    application.UseWebSockets(new WebSocketOptions { KeepAliveInterval = interval, KeepAliveTimeout = patience });
    var places = new Permits((int)Math.Min(concurrency, int.MaxValue));
    application.Run(context => Respond(context, handler, places, interval, stopping.Token));
    try
    {
        await application.StartAsync();
    }
    catch (IOException e)
    {
        throw new ProgramStoppedException($"server: cannot listen on {host}:{port}: {e.Message}");
    }
    try
    {
        return await body(application.Urls.First());
    }
    finally
    {
        stopping.Cancel();
        await application.StopAsync();
        await application.DisposeAsync();
    }
}

private sealed record Handler(
    Func<string, string, string[], string[], bool, Stream, Action<string>, Action,
        Action<long, string[], string[], string>,
        Action<long, string[], string[], Bytes>,
        Action<long, string[], string[], Func<Func<Bytes, ValueTask>, Action<string[], string[]>, ValueTask>>,
        Action<long, string[], string[], Func<WebSocket, ValueTask>>,
        ValueTask> Answer);

// What a handler answers: a body, a function that writes it in parts, or a function that talks over a WebSocket.
private readonly record struct Answered(
    long Status,
    string[] Names,
    string[] Values,
    ReadOnlyMemory<byte> Body,
    string Kind,
    Func<Func<Bytes, ValueTask>, Action<string[], string[]>, ValueTask> Parts = null,
    Func<WebSocket, ValueTask> Talk = null);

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

// Kestrel takes a connection without HTTPS for HTTP/1.1. One that begins as HTTP/2 does, because the client knows that the
// server speaks it (RFC 9113, Section 3.3), goes on to a second endpoint, which exists only within the process.
private sealed class PriorKnowledge(TimeSpan patience)
    : EndPoint, IConnectionListenerFactory, IConnectionListenerFactorySelector, IConnectionListener
{
    private static readonly byte[] Preface = "PRI * HTTP/2.0\r\n"u8.ToArray();

    private readonly Channel<ConnectionContext> arrived = Channel.CreateUnbounded<ConnectionContext>();

    public EndPoint EndPoint => this;

    public bool CanBind(EndPoint endpoint) => endpoint == this;

    public ValueTask<IConnectionListener> BindAsync(EndPoint endpoint, CancellationToken cancellation = default) =>
        new(this);

    public async ValueTask<ConnectionContext> AcceptAsync(CancellationToken cancellation = default)
    {
        try
        {
            return await arrived.Reader.ReadAsync(cancellation);
        }
        catch (ChannelClosedException)
        {
            return null;
        }
    }

    public ValueTask UnbindAsync(CancellationToken cancellation = default)
    {
        arrived.Writer.TryComplete();
        return default;
    }

    public ValueTask DisposeAsync() => default;

    // Looks at the first bytes of a connection, and leaves them for the one that it is for.
    public ConnectionDelegate Part(ConnectionDelegate other) => async connection =>
    {
        var input = connection.Transport.Input;
        // A client that sends nothing is not waited for longer than Kestrel does, or when the server stops.
        using var waiting = CancellationTokenSource.CreateLinkedTokenSource(
            connection.Features.GetRequiredFeature<IConnectionLifetimeNotificationFeature>().ConnectionClosedRequested);
        waiting.CancelAfter(patience);
        while (true)
        {
            ReadResult read;
            try
            {
                read = await input.ReadAsync(waiting.Token);
            }
            catch (OperationCanceledException)
            {
                return;
            }
            var first = read.Buffer.Slice(0, Math.Min(read.Buffer.Length, Preface.Length)).ToArray();
            var fits = first.AsSpan().SequenceEqual(Preface.AsSpan(0, first.Length));
            if (fits && first.Length < Preface.Length && !read.IsCompleted)
            {
                input.AdvanceTo(read.Buffer.Start, read.Buffer.End);
                continue;
            }
            input.AdvanceTo(read.Buffer.Start);
            if (fits && first.Length == Preface.Length) break;
            await other(connection);
            return;
        }
        var ended = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var closed = connection.ConnectionClosed.Register(ended.SetResult);
        if (arrived.Writer.TryWrite(connection)) await ended.Task;
    };
}

private sealed class Unmanaged : IHostLifetime
{
    public Task WaitForStartAsync(CancellationToken cancellation) => Task.CompletedTask;

    public Task StopAsync(CancellationToken cancellation) => Task.CompletedTask;
}

// Waits until the task is cancelled.
public static ValueTask Forever() => new(Task.Delay(System.Threading.Timeout.Infinite, Fiber.Cancellation));

private static async Task Respond(
    HttpContext context, Handler handler, Permits places, TimeSpan quiet, CancellationToken stopping)
{
    var request = context.Request;
    var target = context.Features.GetRequiredFeature<IHttpRequestFeature>().RawTarget;
    // A request to a proxy has the whole address, and one about the server itself has '*'.
    var address = target.StartsWith('/') ? $"{request.Scheme}://{request.Host}{target}"
        : target.Contains("://", StringComparison.Ordinal) ? target
        : $"{request.Scheme}://{request.Host}/{target}";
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
    try
    {
        // A request that waits for a place costs no thread.
        await places.Take(wanted.Token);
    }
    catch (OperationCanceledException)
    {
        context.Abort();
        return;
    }
    var holds = true;
    CancellationTokenRegistration gone = default;
    async Task Work()
    {
        await handler.Answer(
            request.Method,
            address,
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
        if (response.Parts == null && response.Talk == null) return;
        // An answer that stays open gives its place to a request whose answer is still to be computed. It holds no
        // thread while it waits, so only the number of connections bounds how many there are.
        places.Give();
        holds = false;
        if (response.Parts != null) await Flow(context, response, quiet, wanted.Token);
        else response = await Accept(context, response, gone, stopping);
    }
    var fiber = new Fiber(Work);
    using var ends = stopping.Register(fiber.Cancel);
    gone = context.RequestAborted.Register(fiber.Cancel);
    try
    {
        // The handler runs on the threads of the program, whose stacks are deep enough for it.
        fiber.Start();
        await fiber.Ended;
        if (response.Parts != null || response.Talk != null) return;
        Prepare(context.Response, response);
    }
    catch (TooLarge) when (!context.Response.HasStarted)
    {
        response = Plain(context.Response, 413, "Content Too Large");
    }
    // Not 'wanted', which learns of the end of the request only after the task has been cancelled for it.
    catch (Exception e) when (e is Lost || stopping.IsCancellationRequested
        || response.Talk == null && context.RequestAborted.IsCancellationRequested)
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
        gone.Dispose();
        if (holds) places.Give();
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
private static async Task<Answered> Accept(
    HttpContext context, Answered response, CancellationTokenRegistration gone, CancellationToken stopping)
{
    if (!context.WebSockets.IsWebSocketRequest) return Plain(context.Response, 426, "Upgrade Required");
    string protocol = null;
    for (var i = 0; i < response.Names.Length; i++)
        if (response.Names[i].Equals("Sec-WebSocket-Protocol", StringComparison.OrdinalIgnoreCase))
            protocol = response.Values[i];
        else
            context.Response.Headers.Append(response.Names[i], response.Values[i]);
    using var socket = await context.WebSockets.AcceptWebSocketAsync(protocol);
    gone.Dispose();
    try
    {
        await response.Talk(socket);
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
            await socket.CloseOutputAsync(reason, null, patience.Token);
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
private static async Task Flow(
    HttpContext context, Answered response, TimeSpan quiet, CancellationToken cancellation)
{
    var target = context.Response;
    Prepare(target, response);
    if (HttpMethods.IsHead(context.Request.Method) || response.Status is 204 or 304) return;
    context.Features.GetRequiredFeature<IHttpResponseBodyFeature>().DisableBuffering();
    await target.StartAsync(cancellation);
    // While both sides send, the client may be waiting for something before it sends the rest.
    if (context.Features.Get<IHttpMinRequestBodyDataRateFeature>() is { } rate) rate.MinDataRate = null;
    string[] names = [], values = [];
    // Tasks of the function can write at the same time, and it can keep what it writes with.
    var gate = new Permits(1);
    var open = true;
    // Whether something was written since the last look, and whether a comment can come next in a stream of events.
    var busy = false;
    var between = target.ContentType?.StartsWith("text/event-stream", StringComparison.OrdinalIgnoreCase) == true;
    using var looks = new PeriodicTimer(quiet);
    var alive = between ? KeepAlive() : Task.CompletedTask;
    async Task KeepAlive()
    {
        try
        {
            while (await looks.WaitForNextTickAsync(cancellation))
            {
                await gate.Take(cancellation);
                try
                {
                    if (!busy && between)
                    {
                        await target.Body.WriteAsync(":\n\n"u8.ToArray(), cancellation);
                        await target.Body.FlushAsync(cancellation);
                    }
                    busy = false;
                }
                finally
                {
                    gate.Give();
                }
            }
        }
        catch (Exception e) when (e is IOException or OperationCanceledException)
        {
            // The client has left, which cancels the function that writes as well.
        }
    }
    try
    {
        await response.Parts(async part =>
        {
            await gate.Take(cancellation);
            try
            {
                if (!open) throw new ProgramStoppedException("server: the response has ended.");
                if (part.Length == 0) return;
                try
                {
                    busy = true;
                    between = part.Memory.Span.EndsWith("\n\n"u8);
                    await target.Body.WriteAsync(part.Memory, cancellation);
                    await target.Body.FlushAsync(cancellation);
                }
                catch (IOException)
                {
                    throw new Lost();
                }
            }
            finally
            {
                gate.Give();
            }
        }, (n, v) => (names, values) = (n, v));
    }
    finally
    {
        looks.Dispose();
        await alive;
        await gate.Take(CancellationToken.None);
        open = false;
        gate.Give();
    }
    if (names.Length == 0) return;
    if (!target.SupportsTrailers())
    {
        // .NET sends trailers only with HTTP/2. Without them the response is not complete.
        context.Abort();
        return;
    }
    for (var i = 0; i < names.Length; i++) target.AppendTrailer(names[i], values[i]);
}

// Sets the status and the headers. A body without a content type gets that of its kind.
private static void Prepare(HttpResponse target, Answered response)
{
    target.StatusCode = (int)response.Status;
    for (var i = 0; i < response.Names.Length; i++)
        target.Headers.Append(response.Names[i], response.Values[i]);
    if ((response.Body.Length > 0 || response.Parts != null) && target.ContentType == null)
        target.ContentType = response.Kind;
}

--- i
// Serves requests while 'body' runs, which receives the address, such as "http://127.0.0.1:51234". A port of 0 is
// any port that is free. 'host' is an IP address or "localhost"; "0.0.0.0" is every address of the computer. A
// 'certificate' and its 'key' make the server speak HTTPS. 'limit' is the most bytes of a request body that a handler
// can take whole. 'concurrency' is the most requests whose answers are computed at the same time; further ones wait. An
// answer that stays open, in parts or over a WebSocket, holds no thread and does not count. 'connections' is the most
// connections that are open at the same time; the server closes further ones as they arrive, so that they cannot use up
// what the system lets a program hold open. A proxy, or a client, closes a connection on which nothing arrives for a
// while, so a stream of events gets a comment, and a WebSocket a ping, whenever nothing was sent for as long as 'quiet'.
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
	quiet       : #Duration = time.seconds(15),
) <- (_ : #Network) -> A {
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
		flow      : (Int, Array[String], Array[String], ((Bytes) -> (), (Array[String], Array[String]) -> ()) -> ()) -> (),
		upgrade   : (Int, Array[String], Array[String], (System.Net.WebSockets.WebSocket) -> ()) -> (),
	) {
		none = () -> Array[String] { arrays.of() }
		content = arrives |> (#True()) { http.arriving(source, limit, lost, oversized, none, none) } & (#False()) { "" }
		message = #Request(method = method, url = url, headers = arrays.zip(names, values), body = content)
		response = catch(() { handler(message) })
			|> (#Ok(found)) { http.verified(found) }
			 & (#Error(found)) { http.verified(found) }
		names_of = (headers : Array[(String, String)]) -> Array[String] { arrays.map(headers, (header : (String, String)) -> String { header.0 }) }
		values_of = (headers : Array[(String, String)]) -> Array[String] { arrays.map(headers, (header : (String, String)) -> String { header.1 }) }
		sent_names = names_of(response.headers)
		sent_values = values_of(response.headers)
		response.body
		|> (text : String) { respond(response.status, sent_names, sent_values, text) }
		 & (data : Bytes) { send(response.status, sent_names, sent_values, data) }
		 & (stream : http.#Stream) {
			flow(response.status, sent_names, sent_values, (write : (Bytes) -> (), end : (Array[String], Array[String]) -> ()) {
				trailers = stream.chunks(write)
				end(names_of(trailers), values_of(trailers))
			})
		 }
		 & (socket : http.#Upgrade) {
			upgrade(response.status, sent_names, sent_values, (raw : System.Net.WebSockets.WebSocket) {
				talking = http.linked(raw, limit)
				socket.serve(talking)
				talking.close()
			})
		 }
	}
	serving(host, port, certificate, key, concurrency, connections, quiet.milliseconds, answer, body)
}

// Serves requests until its task is cancelled, as Ctrl+C or a signal to terminate does with the whole program.
listen = [N](
	handler     : Handler[(..N)],
	port        : Int,
	host        : String = "127.0.0.1",
	certificate : String = "",
	key         : String = "",
	limit       : Int = 30000000,
	concurrency : Int = 1024,
	connections : Int = 8192,
	quiet       : #Duration = time.seconds(15),
) <- (_ : #Network, log : #Log) {
	serve(
		handler,
		(address : String) {
			log.info("Listening on " <> address)
			forever()
		},
		port,
		host,
		certificate,
		key,
		limit,
		concurrency,
		connections,
		quiet,
	)
}
