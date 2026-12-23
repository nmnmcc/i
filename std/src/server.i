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
// Serving needs '#Network', which 'main' has. A program that uses this module needs ASP.NET Core where it runs; a
// native executable includes it.

(
	std/arrays,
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
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Http.Features;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using I.Runtime;

// Serves requests with 'answer' while 'body' runs, which receives the address.
public static R Serving<R>(
    string host,
    long port,
    Action<string, string, string[], string[], string, Action<long, string[], string[], string>> answer,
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
    builder.WebHost.UseKestrelCore().ConfigureKestrel(options => options.Listen(endpoint));
    var application = builder.Build();
    using var stopping = CancellationTokenSource.CreateLinkedTokenSource(Cancellation.Current);
    application.Run(context => Respond(context, answer, stopping.Token));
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

private static async Task Respond(
    HttpContext context,
    Action<string, string, string[], string[], string, Action<long, string[], string[], string>> answer,
    CancellationToken stopping)
{
    var request = context.Request;
    using var reader = new StreamReader(request.Body, Encoding.UTF8);
    var body = await reader.ReadToEndAsync(context.RequestAborted);
    var target = context.Features.GetRequiredFeature<IHttpRequestFeature>().RawTarget;
    var names = new List<string>();
    var values = new List<string>();
    foreach (var header in request.Headers)
        foreach (var value in header.Value)
        {
            names.Add(header.Key);
            values.Add(value ?? "");
        }
    (long Status, string[] Names, string[] Values, string Body) response = default;
    using var wanted = CancellationTokenSource.CreateLinkedTokenSource(context.RequestAborted, stopping);
    var answered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
    Workers.Run(() =>
    {
        Cancellation.Current = wanted.Token;
        try
        {
            answer(
                request.Method, $"{request.Scheme}://{request.Host}{target}", names.ToArray(), values.ToArray(), body,
                (status, n, v, content) => response = (status, n, v, content));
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
        response = (500, ["Content-Type"], ["text/plain; charset=utf-8"], "Internal Server Error");
        Prepare(context.Response, response);
    }
    if (response.Body.Length > 0 && response.Status is not (204 or 304))
    {
        var bytes = Encoding.UTF8.GetBytes(response.Body);
        context.Response.ContentLength = bytes.Length;
        await context.Response.Body.WriteAsync(bytes, context.RequestAborted);
    }
}

// Sets the status and the headers, or throws if the response cannot be sent as it is.
private static void Prepare(HttpResponse target, (long Status, string[] Names, string[] Values, string Body) response)
{
    if (response.Status is < 200 or > 599)
        throw new ProgramStoppedException($"server: {response.Status} is not the status of a response.");
    target.StatusCode = (int)response.Status;
    for (var i = 0; i < response.Names.Length; i++)
        target.Headers.Append(response.Names[i], response.Values[i]);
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
// any port that is free.
serve = [A, N, M](
	handler : Handler[(..N)],
	body    : (String) <- (..M) -> A,
	port    : Int = 0,
	host    : String = "127.0.0.1",
) <- (network : #Network) -> A {
	serving(
		host,
		port,
		(
			method  : String,
			url     : String,
			names   : Array[String],
			values  : Array[String],
			content : String,
			respond : (Int, Array[String], Array[String], String) -> (),
		) {
			message = #Request(method = method, url = url, headers = arrays.zip(names, values), body = content)
			response = catch(() { handler(message) })
				|> (#Ok(found)) { found }
				 & (#Error(found)) { found }
			respond(
				response.status,
				arrays.map(response.headers, (header : (String, String)) -> String { header.0 }),
				arrays.map(response.headers, (header : (String, String)) -> String { header.1 }),
				response.body,
			)
		},
		body,
	)
}

// Serves requests until the program is interrupted, with Ctrl+C or a signal to terminate, or its task is cancelled.
listen = [N](handler : Handler[(..N)], port : Int, host : String = "127.0.0.1") <- (log : #Log, network : #Network) {
	serve(
		handler,
		(address : String) {
			interrupted(() { log.info("Listening on " <> address) })
		},
		port,
		host,
	)
}
