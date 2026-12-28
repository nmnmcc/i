// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// HTTP: requests, responses, and the client. A function that sends a request needs '#Http', which 'live' provides
// with the network and 'fixed' with a function, such as the one that a server runs.
//
//     http.live(() {
//         response = http.get("https://example.com/")
//         users = http.fetch("https://example.com/users", schemas.array(user))
//     })
//
// A request that gets an answer succeeds, whatever its status. 'expect_success' raises one that is not a success. To
// limit the time that a request takes, put it in 'tasks.timeout'.
//
// 'get', 'post', 'put', 'patch', and 'delete' send the usual requests. The client itself sends any request, with 'send'
// or 'receive', and a function that uses it names the service:
//
//     download = (url : String, save : (Bytes) -> ()) <- (client : #Http) {
//         client.receive(http.request("GET", url), (response) { http.each_chunk(response, save) })
//     }
//
// A body is a text, bytes, or parts. 'send' gives a response whole: a text if its content type says so and names no
// encoding that .NET does not know, and bytes otherwise. A server receives the body of a request in parts, and so does
// 'receive' that of a response. 'body_text' and 'body_bytes' give the whole body, whichever it is, and 'each_chunk',
// 'each_line', and 'each_event' take it as it comes, without keeping it.
//
// A body in parts is made by a function that passes each part to its argument, and returns after the last one:
//
//     http.stream((write) { or_panic(() { files.read_chunks("video.mp4", write) }) }, "video/mp4")
//     http.events((send) { send("started") send("done") })
//
// A WebSocket is a connection over which both sides send messages at any time. A server answers with one, after it has
// seen the request, and a client connects to it:
//
//     echo = (request : #Request) -> #Response {
//         http.websocket((socket) { http.each_message(socket, socket.send) })
//     }
//     http.connect("http://localhost:8080", (socket) { socket.send("hello") })
//
// Both versions of HTTP work, and which one it is makes no difference to a program: the client uses HTTP/2 if a server
// that speaks HTTPS offers it, and otherwise HTTP/1.1. Without HTTPS nothing is offered, so the scheme 'h2c' stands for a
// server that is known to speak HTTP/2, as in "h2c://localhost:8080". Only there can a server send trailers, the headers
// that come after a body, which the function that makes a body in parts returns:
//
//     http.stream((write) {
//         write(data)
//         arrays.of(("Digest", digest(data)))
//     })
//
// The values of headers are UTF-8. What no header can hold, such as a line break, is never sent, because the receiver
// would read another header there: a request with it fails as '#InvalidRequest', and a server answers with the status 500
// in place of a response with it.
//
// A browser lets any page connect, with the cookies of the server, so a server that trusts them looks at the header
// 'Origin' before it answers with a WebSocket.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	(#Queue) = std/concurrency/queues,
	(ensure) = std/concurrency/scopes,
	(cell) = std/concurrency/states,
	std/concurrency/tasks,
	(bound, if, not, show) = std/core,
	binary = (Bytes) = std/data/bytes,
	std/data/encoding,
	json_data = (Json) = std/data/json,
	std/data/math,
	std/data/regex,
	std/data/schemas,
	std/data/strings,
	(catch) = std/failures,
	(#Network) = std/host,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok, Result, or_raise) = std/results,
	time = std/system/time/time,
)

(
	#Request(..),
	#Response(..),
	#Unreachable(..),
	#InvalidUrl(..),
	#InvalidRequest(..),
	#Status(..),
	HttpError,
	Handler,
	#Http(..),
	Body,
	#Stream(..),
	parts,
	arriving,
	#Socket(..),
	#Upgrade(..),
	Message,
	websocket,
	connect,
	each_message,
	linked,
	verified,
	#Event(..),
	event,
	map_request,
	authorized,
	request,
	get,
	post,
	put,
	patch,
	delete,
	header,
	with_header,
	cookies,
	cookie,
	with_cookie,
	without_cookie,
	cors,
	with_query,
	is_success,
	media_type,
	header_values,
	preferred,
	is_textual,
	body_text,
	body_bytes,
	each_chunk,
	each_line,
	each_event,
	bytes,
	stream,
	events,
	expect_success,
	fetch,
	text,
	html,
	json,
	empty,
	redirect,
	path,
	segments,
	query,
	queries,
	form_value,
	form_values,
	live,
	fixed,
)

// What a message carries: a text, bytes, or a body in parts.
Body = String | Bytes | #Stream

// A body in parts. 'chunks' passes each part to its argument, in order, and returns after the last one with the trailers:
// headers that come after the body, because they were not known before. 'whole' is all parts in one. 'parts' makes one.
#Stream = (chunks = ((Bytes) -> ()) -> Array[(String, String)], whole = () -> Bytes)

// 'url' is the whole address for a client, such as "https://example.com/users?page=2". Its scheme can be 'h2c' for a
// server that speaks HTTP/2 without HTTPS. A header can occur more than once.
#Request = (
	method  = String,
	url     = String,
	headers = Array[(String, String)],
	body    = Body,
)

// The body of a response can also turn the connection into a WebSocket, which 'websocket' says.
#Response = (status = Int, headers = Array[(String, String)], body = Body | #Upgrade)

#Upgrade = (serve = (#Socket) -> ())

// A message of a WebSocket: a text or bytes.
Message = String | Bytes

// A WebSocket. 'send' sends a message, which is lost if the connection has closed. 'receive' waits for the next one, and
// is '#None' when the connection has closed. 'close' closes it; returning from the function that received the socket does
// that, too. It can say why: with a status, which is 1000 where nothing went wrong and from 4000 to 4999 for reasons of
// your own, and with a text, of which the first 123 bytes arrive. 'closed' is what the other side said, if it has closed the connection.
// 'is_open' says whether a message can still be sent, so that a function that only sends knows when to stop:
//
//     tick = (socket : http.#Socket, count : Int) {
//         @if(socket.is_open(), {
//             socket.send(show(count))
//             time.sleep(time.seconds(1))
//             tick(socket, count + 1)
//         }, ())
//     }
#Socket = (
	send    = (Message) -> (),
	receive = () -> Option[Message],
	is_open = () -> Bool,
	close   = (status : Int = _, reason : String = _) -> (),
	closed  = () -> Option[(Int, String)],
)

// No answer came: the name is not known, the connection was refused, or it was lost.
#Unreachable = (url = String, message = String)

// The address is not one that a request can be sent to.
#InvalidUrl = (url = String)

// The method, or a header, is not one that a request can have, so nothing has been sent.
#InvalidRequest = (message = String)

// An answer whose status is not a success.
#Status = (status = Int, body = String)

HttpError = #Unreachable | #InvalidUrl | #InvalidRequest

// What answers requests: a server, or a test in place of one. Raising a response answers with it at once, from any
// depth of calls.
Handler = [N](#Request) <- (..N, #Fail[#Response]) -> #Response

// What sends requests, which 'live' and 'fixed' provide.
#Http = (
	// Sends a request and waits for the whole response.
	send = (#Request) <- (#Fail[HttpError]) -> #Response,
	// Sends a request and passes the response to a function as soon as it starts to arrive, such as a large file or a
	// stream of events. The body can be read only inside the function, whose result is that of the call.
	receive = [A, N](#Request, (#Response) <- (..N) -> A) <- (..N, #Fail[HttpError]) -> A,
	// Asks for a WebSocket with a request and passes it to a function. The connection closes when the function returns.
	connect = [A, N](#Request, (#Socket) <- (..N) -> A) <- (..N, #Fail[HttpError]) -> A,
)

--- csharp pure
using System;
using System.Buffers;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.WebSockets;
using System.Runtime.ExceptionServices;
using System.Security.Authentication;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Threading;
using System.Threading.Channels;
using System.Threading.Tasks;
using I.Runtime;

// How long a request waits for its answer, once all of it has been sent.
private static readonly TimeSpan Patience = TimeSpan.FromSeconds(100);

// One client for each set of authorities that the program trusts, so that connections are used again. An empty text
// stands for the authorities of the system.
private static readonly ConcurrentDictionary<string, Lazy<HttpClient>> Clients = new();

private static HttpClient Client(string authority) => Clients.GetOrAdd(authority, pem => new Lazy<HttpClient>(() =>
{
    var handler = new SocketsHttpHandler
    {
        AutomaticDecompression = DecompressionMethods.All,
        PooledConnectionLifetime = TimeSpan.FromMinutes(2),
        // What is left of a response that is not read to its end is read so that the connection can be used again, but only
        // if that is less work than a new connection. The limits are those of Go.
        MaxResponseDrainSize = 256 * 1024,
        // A server allows only so many requests at the same time on one connection, and some never end.
        EnableMultipleHttp2Connections = true,
        ResponseDrainTimeout = TimeSpan.FromMilliseconds(50),
        RequestHeaderEncodingSelector = (_, _) => Encoding.UTF8,
        ResponseHeaderEncodingSelector = (_, _) => Encoding.UTF8,
        // Otherwise the client keeps the cookies of every response and sends them with other requests, also with those
        // that the program makes for somebody else.
        UseCookies = false,
    };
    if (pem.Length > 0)
    {
        var roots = new X509Certificate2Collection();
        roots.ImportFromPem(pem);
        if (roots.Count == 0)
            throw new ProgramStoppedException("http: 'authority' holds no certificate in PEM.");
        var policy = new X509ChainPolicy
        {
            TrustMode = X509ChainTrustMode.CustomRootTrust,
            RevocationMode = X509RevocationMode.NoCheck,
        };
        policy.CustomTrustStore.AddRange(roots);
        handler.SslOptions.CertificateChainPolicy = policy;
    }
    return new HttpClient(handler) { Timeout = System.Threading.Timeout.InfiniteTimeSpan };
})).Value;

// ---- What is sent ----

// What HTTP calls a token: a method, or the name of a header.
private static readonly SearchValues<char> Token =
    SearchValues.Create("!#$%&'*+-.^_`|~0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz");

private static bool IsToken(string text) => text.Length > 0 && !text.AsSpan().ContainsAnyExcept(Token);

// Why the receiver would read a method or headers as something else, or "" if it would not. .NET does not look at it. The
// value of a header can be a secret, so it is not a part of the reason.
public static string FlawOfMethod(string method) => IsToken(method) ? "" : $"'{method}' is not a method.";

public static string FlawOfHeaders(ImmutableArray<(string Name, string Value)> headers)
{
    foreach (var (name, _) in headers)
        if (!IsToken(name)) return $"'{name}' is not the name of a header.";
    foreach (var (name, value) in headers)
        if (value.Any(c => char.IsControl(c) && c != '\t'))
            return $"The value of the header '{name}' has a line break or another control character.";
    return "";
}

// An address as a header can hold it: what is not visible ASCII is percent-encoded.
public static string Location(string address)
{
    var result = new StringBuilder();
    foreach (var value in Encoding.UTF8.GetBytes(address))
        if (value is > 0x20 and < 0x7f) result.Append((char)value);
        else result.Append('%').Append(value.ToString("X2"));
    return result.ToString();
}

// What is sent: a text, bytes, or a function that writes the parts of a body to its argument and returns the trailers.
public union Payload(string, Bytes, Func<Func<Bytes, ValueTask>, ValueTask<ImmutableArray<(string, string)>>>);

private static HttpContent Content(ReadOnlyMemory<byte> data, string mediaType)
{
    var content = new ReadOnlyMemoryContent(data);
    content.Headers.TryAddWithoutValidation("Content-Type", mediaType);
    return content;
}

private sealed class Producer : HttpContent
{
    private readonly Func<Func<Bytes, ValueTask>, ValueTask<ImmutableArray<(string, string)>>> produce;

    // Runs when the last part has been sent, and holds what stopped the function that writes them.
    public Action Sent = () => { };
    public ExceptionDispatchInfo Failure;

    public Producer(Func<Func<Bytes, ValueTask>, ValueTask<ImmutableArray<(string, string)>>> produce)
    {
        this.produce = produce;
        Headers.TryAddWithoutValidation("Content-Type", "application/octet-stream");
    }

    // The client calls this on a thread of .NET, whose stack is not deep enough for a function of i.
    protected override async Task SerializeToStreamAsync(
        Stream stream, TransportContext context, CancellationToken cancellation)
    {
        var fiber = new Fiber(async () =>
        {
            Exception broken = null;
            try
            {
                await produce(async part =>
                {
                    if (part.Length == 0) return;
                    try
                    {
                        await stream.WriteAsync(part.Memory, cancellation);
                        await stream.FlushAsync(cancellation);
                    }
                    catch (IOException e)
                    {
                        broken = e;
                        throw;
                    }
                });
                Sent();
            }
            catch (Exception e) when (e != broken)
            {
                // The client would report its own failure in place of this one.
                Failure = ExceptionDispatchInfo.Capture(e);
                throw new IOException("The function that writes the body failed.", e);
            }
        });
        using var abandoned = cancellation.Register(fiber.Cancel);
        fiber.Start();
        await fiber.Ended;
    }

    protected override Task SerializeToStreamAsync(Stream stream, TransportContext context) =>
        SerializeToStreamAsync(stream, context, CancellationToken.None);

    protected override bool TryComputeLength(out long length)
    {
        length = 0;
        return false;
    }
}

private static HttpRequestMessage Build(string method, string url, ImmutableArray<(string, string)> headers, Payload body)
{
    HttpContent content = body switch
    {
        string text => Content(Encoding.UTF8.GetBytes(text), "text/plain; charset=utf-8"),
        Bytes data => Content(data.Memory, "application/octet-stream"),
        Func<Func<Bytes, ValueTask>, ValueTask<ImmutableArray<(string, string)>>> parts => new Producer(parts),
    };
    // Without HTTPS a server cannot say that it speaks HTTP/2, so the address does.
    var known = url.StartsWith("h2c://", StringComparison.OrdinalIgnoreCase);
    var request = new HttpRequestMessage(new HttpMethod(method), known ? "http://" + url[6..] : url)
    {
        Version = HttpVersion.Version20,
        VersionPolicy = known ? HttpVersionPolicy.RequestVersionExact : HttpVersionPolicy.RequestVersionOrLower,
    };
    var kind = content.Headers.ContentType;
    content.Headers.ContentType = null;
    var empty = content.Headers.ContentLength == 0;
    if (!empty || method is "POST" or "PUT" or "PATCH") request.Content = content;
    foreach (var (name, value) in headers)
        if (!request.Headers.TryAddWithoutValidation(name, value))
        {
            // A header that is about the content.
            request.Content ??= content;
            request.Content.Headers.TryAddWithoutValidation(name, value);
        }
    // A body that says nothing about its content is what it was made of.
    if (!empty && request.Content is { Headers.ContentType: null } untyped) untyped.Headers.ContentType = kind;
    return request;
}

private static async Task<HttpResponseMessage> Perform(
    string authority, HttpRequestMessage request, HttpCompletionOption completion, CancellationTokenSource limit)
{
    if (request.Content is Producer producer)
    {
        producer.Sent = () => limit.CancelAfter(Patience);
        try
        {
            var response = await Client(authority).SendAsync(request, completion, limit.Token);
            producer.Failure?.Throw();
            return response;
        }
        catch (Exception) when (producer.Failure != null)
        {
            producer.Failure.Throw();
            throw;
        }
    }
    limit.CancelAfter(Patience);
    return await Client(authority).SendAsync(request, completion, limit.Token);
}

// Whether an exception is about the request, and the failure that it stands for: no answer came, or the request cannot be
// sent at all. A cancelled task abandons the request.
private static bool IsFailure(Exception exception, string url, CancellationToken cancellation, out HttpError error)
{
    HttpError? found = exception switch
    {
        UriFormatException or InvalidOperationException or NotSupportedException or ArgumentException or FormatException =>
            new InvalidUrl(url),
        OperationCanceledException when !cancellation.IsCancellationRequested =>
            new Unreachable(url, "The request took too long."),
        HttpRequestException { InnerException: AuthenticationException cause } => new Unreachable(url, cause.Message),
        WebSocketException => new Unreachable(url, exception.InnerException?.Message ?? exception.Message),
        HttpRequestException or IOException => new Unreachable(url, exception.Message),
        _ => null,
    };
    error = found.GetValueOrDefault();
    return found.HasValue;
}

private static ImmutableArray<(string, string)> Flat(IEnumerable<KeyValuePair<string, IEnumerable<string>>> headers) =>
    [.. from header in headers from value in header.Value select (header.Key, value)];

// Whether .NET can read a text of this content type. It takes one that names no encoding for UTF-8.
private static bool IsReadable(HttpContent content)
{
    var name = content.Headers.ContentType?.CharSet?.Trim('"');
    if (string.IsNullOrEmpty(name)) return true;
    try
    {
        Encoding.GetEncoding(name);
        return true;
    }
    catch (ArgumentException)
    {
        return false;
    }
}

// Sends a request and waits for the whole answer: its status, its headers, and its body.
public static async ValueTask<Result<(long, ImmutableArray<(string, string)>, Body), HttpError>> Exchange(
    string authority,
    string method,
    string url,
    ImmutableArray<(string, string)> headers,
    Payload payload,
    Func<string, ValueTask<bool>> textual,
    [Need] Network network)
{
    var cancellation = global::I.Runtime.Fiber.Cancellation;
    using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
    try
    {
        using var request = Build(method, url, headers, payload);
        using var response = await Perform(authority, request, HttpCompletionOption.ResponseContentRead, limit);
        var received = await response.Content.ReadAsByteArrayAsync(limit.Token);
        var isText = received.Length == 0
            || await textual(response.Content.Headers.ContentType?.ToString() ?? "") && IsReadable(response.Content);
        Body body = isText ? await response.Content.ReadAsStringAsync(limit.Token) : Bytes.Own(received);
        var given = Flat(response.Headers.Concat(response.Content.Headers));
        return new Ok<(long, ImmutableArray<(string, string)>, Body)>(((long)response.StatusCode, given, body));
    }
    catch (Exception e) when (IsFailure(e, url, cancellation, out var error))
    {
        return new Error<HttpError>(error);
    }
}

// Sends a request and calls 'answered' when the answer starts to arrive, while the connection is open. It receives the
// status, the headers, the body, and what tells the trailers.
public static async ValueTask<Result<R, HttpError>> Open<R>(
    string authority,
    string method,
    string url,
    ImmutableArray<(string, string)> headers,
    Payload payload,
    Func<long, ImmutableArray<(string, string)>, Stream, Func<ImmutableArray<(string, string)>>, ValueTask<R>> answered,
    [Need] Network network)
{
    var cancellation = global::I.Runtime.Fiber.Cancellation;
    using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
    HttpResponseMessage response;
    Stream source;
    try
    {
        using var request = Build(method, url, headers, payload);
        response = await Perform(authority, request, HttpCompletionOption.ResponseHeadersRead, limit);
        // A body that goes on for hours, such as a stream of events, is not late.
        limit.CancelAfter(System.Threading.Timeout.InfiniteTimeSpan);
        source = await response.Content.ReadAsStreamAsync(limit.Token);
    }
    catch (Exception e) when (IsFailure(e, url, cancellation, out var error))
    {
        return new Error<HttpError>(error);
    }
    using (response)
    using (source)
    {
        // The trailers are known when the body has been read to its end.
        return new Ok<R>(await answered(
            (long)response.StatusCode,
            Flat(response.Headers.Concat(response.Content.Headers)),
            source,
            () => Flat(response.TrailingHeaders)));
    }
}

// ---- What arrives ----

// The two ways to read a body that has not arrived yet: in parts, which returns the trailers, and whole. 'lost' says that it
// cannot be read further, and 'oversized' that it is longer than 'limit' and was asked for whole. Neither returns.
public static (Func<Func<Bytes, ValueTask>, ValueTask<ImmutableArray<(string, string)>>>, Func<ValueTask<Bytes>>) Incoming(
    Stream source,
    long limit,
    Func<string, ValueTask> lost,
    Func<ValueTask> oversized,
    Func<ImmutableArray<(string, string)>> trailers)
{
    var body = new Arriving(source, limit, lost, oversized);
    return (
        async emit =>
        {
            await body.Each(emit);
            return trailers();
        },
        body.Whole);
}

// It is read in parts once, or whole any number of times.
private sealed class Arriving(Stream source, long limit, Func<string, ValueTask> lost, Func<ValueTask> oversized)
{
    // Tasks of a handler share the body.
    private readonly global::I.Runtime.Permits free = new(1);
    private Bytes kept;
    private bool taken;

    public async ValueTask Each(Func<Bytes, ValueTask> action)
    {
        Bytes known;
        await free.Take();
        try
        {
            known = kept;
            if (known == null) Take();
        }
        finally
        {
            free.Give();
        }
        if (known != null)
        {
            if (known.Length > 0) await action(known);
            return;
        }
        var buffer = new byte[64 * 1024];
        for (var count = await Read(buffer); count > 0; count = await Read(buffer))
            await action(Bytes.Own(buffer.AsSpan(0, count).ToArray()));
    }

    public async ValueTask<Bytes> Whole()
    {
        await free.Take();
        try
        {
            if (kept != null) return kept;
            Take();
            var all = new MemoryStream();
            var buffer = new byte[64 * 1024];
            for (var count = await Read(buffer); count > 0; count = await Read(buffer))
            {
                if (all.Length + count > limit) await oversized();
                all.Write(buffer, 0, count);
            }
            return kept = Bytes.Own(all.ToArray());
        }
        finally
        {
            free.Give();
        }
    }

    private void Take()
    {
        if (taken) throw new ProgramStoppedException("http: the body has been read in parts already.");
        taken = true;
    }

    private async ValueTask<int> Read(byte[] buffer)
    {
        string broken;
        try
        {
            return await source.ReadAsync(buffer, global::I.Runtime.Fiber.Cancellation);
        }
        catch (ObjectDisposedException)
        {
            throw new ProgramStoppedException("http: the body is gone, because its connection has been closed.");
        }
        catch (Exception e) when (e is IOException or HttpRequestException)
        {
            broken = e.Message;
        }
        await lost(broken);
        throw new ProgramStoppedException("http: " + broken);
    }
}

// ---- WebSockets ----

// The ways to use a connection: send a message, receive the next one, ask whether it is open, close it, and ask what the
// other side said when it closed it.
public static (
    Func<Message, ValueTask>,
    Func<ValueTask<Option<Message>>>,
    Func<bool>,
    Func<long, string, ValueTask>,
    Func<Option<(long, string)>>) Wrap(WebSocket socket, long limit)
{
    var link = new Link(socket, limit);
    return (
        link.Send,
        link.Receive,
        () => socket.State == WebSocketState.Open,
        link.Close,
        () => socket.CloseStatus is { } status
            ? new Some<(long, string)>(((long)status, socket.CloseStatusDescription ?? ""))
            : new None());
}

// The beginning of a reason that has room in the message that closes a connection.
public static string Brief(string reason)
{
    var (bytes, length) = (0, 0);
    foreach (var rune in reason.EnumerateRunes())
    {
        bytes += rune.Utf8SequenceLength;
        if (bytes > 123) break;
        length += rune.Utf16SequenceLength;
    }
    return reason[..length];
}

// The connection is read from the start, one message ahead of those who receive, so that it is known at once when the
// other side closes or goes away. One message can be sent while another is received.
private sealed class Link
{
    private readonly WebSocket socket;
    private readonly long limit;
    private readonly global::I.Runtime.Permits sending = new(1);
    private readonly Channel<(WebSocketMessageType Kind, byte[] Content)> arrived =
        Channel.CreateBounded<(WebSocketMessageType, byte[])>(1);

    public Link(WebSocket socket, long limit)
    {
        this.socket = socket;
        this.limit = limit;
        _ = Task.Run(Read);
    }

    // A message that has begun is sent as a whole, because .NET ends the connection, which other tasks use as well, when it
    // cannot finish one. A task that is cancelled meanwhile does not wait for that.
    public async ValueTask Send(Message message)
    {
        var (data, kind) = message switch
        {
            string text => (Encoding.UTF8.GetBytes(text), WebSocketMessageType.Text),
            Bytes bytes => (bytes.Memory, WebSocketMessageType.Binary),
        };
        await sending.Take();
        await Finish(data, kind).WaitAsync(global::I.Runtime.Fiber.Cancellation);
    }

    private async Task Finish(ReadOnlyMemory<byte> data, WebSocketMessageType kind)
    {
        try
        {
            // A message that is sent after the connection has closed is lost.
            if (socket.State is WebSocketState.Open or WebSocketState.CloseReceived)
                await socket.SendAsync(data, kind, true, CancellationToken.None).ConfigureAwait(false);
        }
        catch (Exception e) when (e is WebSocketException or IOException or ObjectDisposedException)
        {
        }
        finally
        {
            sending.Give();
        }
    }

    // The next message, unless the connection has closed. A wait that is cancelled loses nothing: the message is the next
    // one that is received.
    public async ValueTask<Option<Message>> Receive()
    {
        try
        {
            // The message goes to the task that has waited longest.
            var (kind, content) = await arrived.Reader.ReadAsync(global::I.Runtime.Fiber.Cancellation);
            return new Some<Message>(
                kind == WebSocketMessageType.Text ? Encoding.UTF8.GetString(content) : Bytes.Own(content));
        }
        catch (ChannelClosedException)
        {
            return new None();
        }
    }

    // Says that nothing more will be sent, and waits a moment for the other side to say the same. What arrives until
    // then is not wanted.
    public async ValueTask Close(long status, string reason)
    {
        using var patience = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        try
        {
            await SendClose((WebSocketCloseStatus)status, reason, patience.Token);
            while (await arrived.Reader.WaitToReadAsync(patience.Token))
                arrived.Reader.TryRead(out _);
        }
        catch (Exception e) when (e is OperationCanceledException or WebSocketException or IOException
            or ObjectDisposedException)
        {
        }
    }

    private async Task SendClose(WebSocketCloseStatus status, string reason, CancellationToken cancellation)
    {
        await sending.Take(cancellation).ConfigureAwait(false);
        try
        {
            if (socket.State is WebSocketState.Open or WebSocketState.CloseReceived)
                await socket.CloseOutputAsync(status, reason, cancellation).ConfigureAwait(false);
        }
        finally
        {
            sending.Give();
        }
    }

    private async Task Read()
    {
        var content = new MemoryStream();
        var buffer = new byte[16 * 1024];
        try
        {
            while (true)
            {
                var part = await socket.ReceiveAsync(buffer.AsMemory(), CancellationToken.None).ConfigureAwait(false);
                if (part.MessageType == WebSocketMessageType.Close)
                {
                    await SendClose(WebSocketCloseStatus.NormalClosure, "", CancellationToken.None).ConfigureAwait(false);
                    break;
                }
                if (content.Length + part.Count > limit)
                {
                    await SendClose(WebSocketCloseStatus.MessageTooBig, "", CancellationToken.None).ConfigureAwait(false);
                    break;
                }
                content.Write(buffer, 0, part.Count);
                if (!part.EndOfMessage) continue;
                await arrived.Writer.WriteAsync((part.MessageType, content.ToArray())).ConfigureAwait(false);
                content.SetLength(0);
            }
        }
        catch (Exception e) when (e is WebSocketException or IOException or ObjectDisposedException
            or OperationCanceledException)
        {
        }
        finally
        {
            arrived.Writer.TryComplete();
        }
    }
}

// Connects, calls 'connected' with the connection, and closes it afterwards.
public static async ValueTask<Result<R, HttpError>> Dial<R>(
    string authority,
    string url,
    ImmutableArray<(string, string)> headers,
    Func<WebSocket, ValueTask<R>> connected,
    [Need] Network network)
{
    var cancellation = global::I.Runtime.Fiber.Cancellation;
    using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
    using var socket = new ClientWebSocket();
    try
    {
        // A header that occurs more than once is the same as one with all the values.
        foreach (var header in headers.GroupBy(header => header.Item1, header => header.Item2, StringComparer.OrdinalIgnoreCase))
        {
            var value = string.Join(", ", header);
            // .NET compares the protocols with the one that the server chooses, so it has to know them.
            if (header.Key.Equals("Sec-WebSocket-Protocol", StringComparison.OrdinalIgnoreCase))
                foreach (var protocol in value.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
                    socket.Options.AddSubProtocol(protocol);
            else
                socket.Options.SetRequestHeader(header.Key, value);
        }
        // A server that no longer answers is found out.
        socket.Options.KeepAliveInterval = TimeSpan.FromSeconds(30);
        socket.Options.KeepAliveTimeout = TimeSpan.FromSeconds(30);
        // The address of an HTTP server is that of its WebSockets.
        var address = url.StartsWith("http", StringComparison.OrdinalIgnoreCase) ? "ws" + url[4..] : url;
        if (url.StartsWith("h2c://", StringComparison.OrdinalIgnoreCase))
        {
            address = "ws" + url[3..];
            socket.Options.HttpVersion = HttpVersion.Version20;
            socket.Options.HttpVersionPolicy = HttpVersionPolicy.RequestVersionExact;
        }
        limit.CancelAfter(Patience);
        await socket.ConnectAsync(new Uri(address), Client(authority), limit.Token);
    }
    catch (Exception e) when (IsFailure(e, url, cancellation, out var error))
    {
        return new Error<HttpError>(error);
    }
    return new Ok<R>(await connected(socket));
}

// ---- Lines and events ----

// The lines of UTF-8 that 'source' writes, without their ends, which are '\n' and '\r\n'. If 'returns' says so, '\r' alone
// is one too.
public static async ValueTask ReadLines(
    Func<Func<Bytes, ValueTask>, ValueTask> source, bool returns, Func<string, ValueTask> action)
{
    var ends = returns ? "\n\r"u8.ToArray() : "\n"u8.ToArray();
    // Whether '\r' has ended the last line, so that a '\n' after it belongs to the same end.
    var returned = false;
    var pending = new MemoryStream();
    string Take()
    {
        var length = (int)pending.Length;
        var buffer = pending.GetBuffer();
        if (length > 0 && buffer[length - 1] == '\r') length--;
        var line = Encoding.UTF8.GetString(buffer, 0, length);
        pending.SetLength(0);
        return line;
    }
    await source(async part =>
    {
        var rest = part.Memory;
        while (rest.Length > 0)
        {
            if (returned && rest.Span[0] == '\n') rest = rest[1..];
            returned = false;
            var end = rest.Span.IndexOfAny(ends);
            if (end < 0)
            {
                pending.Write(rest.Span);
                return;
            }
            returned = rest.Span[end] == '\r';
            pending.Write(rest.Span[..end]);
            rest = rest[(end + 1)..];
            await action(Take());
        }
    });
    if (pending.Length > 0) await action(Take());
}

// The events of a stream of 'text/event-stream', as browsers read them.
public static async ValueTask ReadEvents(
    Func<Func<Bytes, ValueTask>, ValueTask> source, Func<string, string, string, ValueTask> action)
{
    var data = new StringBuilder();
    var name = "";
    var id = "";
    var any = false;
    var started = false;
    await ReadLines(source, true, async line =>
    {
        // The stream can start with the mark of UTF-8.
        if (!started && line.StartsWith('\uFEFF')) line = line[1..];
        started = true;
        if (line.Length == 0)
        {
            var whole = data.ToString();
            var kind = name.Length == 0 ? "message" : name;
            var complete = any;
            data.Clear();
            name = "";
            any = false;
            if (complete) await action(whole, kind, id);
            return;
        }
        var colon = line.IndexOf(':');
        var field = colon < 0 ? line : line[..colon];
        var value = colon < 0 ? "" : line[(colon + 1)..];
        if (value.StartsWith(' ')) value = value[1..];
        if (field == "data")
        {
            if (any) data.Append('\n');
            data.Append(value);
            any = true;
        }
        else if (field == "event") name = value;
        else if (field == "id" && !value.Contains('\0')) id = value;
    });
}

--- i

// A client that sends every request of 'client' as 'change' makes it, such as with a header that authorizes it:
//
//     signed = http.map_request(client, (message : #Request) { http.with_header(message, "Authorization", token) })
//     list() <- (signed)
map_request = [N](client : #Http, change : (#Request) <- (..N) -> #Request) -> #Http {
	changed = bound(change)
	#Http(
		send = (message : #Request) -> #Response { client.send(changed(message)) },
		receive = [A, N](message : #Request, action : (#Response) <- (..N) -> A) -> A {
			client.receive(changed(message), action)
		},
		connect = [A, N](message : #Request, talk : (#Socket) <- (..N) -> A) -> A {
			client.connect(changed(message), talk)
		},
	)
}

// The client that sends 'token' with every request, as 'Authorization: Bearer <token>', which 'rpc.token' reads.
authorized = (client : #Http, token : String) -> #Http {
	map_request(client, (message : #Request) { with_header(message, "Authorization", "Bearer " <> token) })
}

request = (
	method  : String,
	url     : String,
	body    : Body = "",
	headers : Array[(String, String)] = arrays.of(),
) -> #Request {
	#Request(method = method, url = url, headers = headers, body = body)
}

get = (url : String, headers : Array[(String, String)] = arrays.of()) <- (client : #Http) -> #Response {
	client.send(request("GET", url, headers = headers))
}

post = (url : String, body : Body, headers : Array[(String, String)] = arrays.of()) <- (client : #Http) -> #Response {
	client.send(request("POST", url, body = body, headers = headers))
}

put = (url : String, body : Body, headers : Array[(String, String)] = arrays.of()) <- (client : #Http) -> #Response {
	client.send(request("PUT", url, body = body, headers = headers))
}

patch = (url : String, body : Body, headers : Array[(String, String)] = arrays.of()) <- (client : #Http) -> #Response {
	client.send(request("PATCH", url, body = body, headers = headers))
}

delete = (url : String, headers : Array[(String, String)] = arrays.of()) <- (client : #Http) -> #Response {
	client.send(request("DELETE", url, headers = headers))
}

// The body of a request or a response as a text. Bytes are read as UTF-8, and what is not UTF-8 becomes U+FFFD.
body_text =
	  (#Request(body, ..)) { text_of(body) }
	& (#Response(body, ..)) { text_of(body) }

// The body of a request or a response as bytes. A text is its UTF-8.
body_bytes =
	  (#Request(body, ..)) { bytes_of(body) }
	& (#Response(body, ..)) { bytes_of(body) }

text_of =
	  (text : String) -> String { text }
	& (data : Bytes) -> String { encoding.from_utf8_lossy(data) }
	& (stream : #Stream) -> String { encoding.from_utf8_lossy(stream.whole()) }
	& (_ : #Upgrade) -> String { "" }

bytes_of =
	  (text : String) -> Bytes { encoding.to_utf8(text) }
	& (data : Bytes) -> Bytes { data }
	& (stream : #Stream) -> Bytes { stream.whole() }
	& (_ : #Upgrade) -> Bytes { binary.empty() }

// ---- WebSockets ----

// A response that turns the connection into a WebSocket and runs 'serve' with it, with the services of the handler. The
// connection closes when 'serve' returns. The headers of the request have been seen by then, so the handler can refuse
// with another response first. 'protocol' is what the messages mean, if the request lists what it knows in the header
// 'Sec-WebSocket-Protocol': the one of them that this side has chosen. A browser accepts no other answer.
websocket = [N](serve : (#Socket) <- (..N) -> (), protocol : String = "") -> #Response {
	held = bound(serve)
	headers = @if(protocol == "", arrays.of(), arrays.of(("Sec-WebSocket-Protocol", protocol)))
	#Response(status = 101, headers = headers, body = #Upgrade(serve = held))
}

// Connects to the WebSocket at an address and runs 'talk' with it. The result is that of 'talk'. The connection closes
// when 'talk' returns. 'headers' go with the request that asks for the connection.
connect = [A, N](
	url     : String,
	talk    : (#Socket) <- (..N) -> A,
	headers : Array[(String, String)] = arrays.of(),
) <- (client : #Http) -> A {
	client.connect(request("GET", url, headers = headers), talk)
}

// Calls 'action' with each message until the connection closes.
each_message = [N](socket : #Socket, action : (Message) <- (..N) -> ()) -> () {
	socket.receive()
	|> (#Some(message)) {
		action(message)
		each_message(socket, action)
	}
	 & (#None()) { () }
}

// The WebSocket of .NET as one of i. A message of more than 'limit' bytes closes the connection.
linked = (socket : System.Net.WebSockets.WebSocket, limit : Int) -> #Socket {
	(send, receive, is_open, close, closed) = wrap(socket, limit)
	#Socket(
		send    = send,
		receive = receive,
		is_open = is_open,
		close   = (status : Int = 1000, reason : String = "") { close(allowed(status), brief(reason)) },
		closed  = closed,
	)
}

// ---- Bodies in parts ----

// A body that 'producer' writes in parts, which are sent or read one at a time. 'producer' runs each time the body is
// sent or read, with the services of this call. If it returns headers, they are the trailers of the body, which only a
// server can send, and only with HTTP/2. A client that would get them with HTTP/1.1 is disconnected instead, so that it
// does not take the response for complete.
parts = [N](producer : ((String | Bytes) -> ()) <- (..N) -> () | Array[(String, String)]) -> #Stream {
	held = bound(producer)
	chunks = (emit : (Bytes) -> ()) -> Array[(String, String)] {
		held((part : String | Bytes) { emit(bytes_of(part)) })
		|> (()) { arrays.of() }
		 & (trailers : Array[(String, String)]) {
			flaw = flaw_of_headers(trailers)
			@if(flaw == "", trailers, panic("http: " <> flaw))
		 }
	}
	made_of(chunks)
}

made_of = (chunks : ((Bytes) -> ()) -> Array[(String, String)]) -> #Stream {
	whole = () -> Bytes {
		binary.concat(coroutines.collect((yield : (Bytes) -> ()) {
			_ = chunks(yield)
			()
		}))
	}
	#Stream(chunks = chunks, whole = whole)
}

// The body that a stream of .NET holds, which is read when it is asked for. 'lost' says that it cannot be read further,
// and 'oversized' that it was asked for whole and is longer than 'limit'. Neither returns. 'trailers' gives the headers that
// came after the body, once it has been read.
arriving = (
	source    : System.IO.Stream,
	limit     : Int,
	lost      : (String) -> (),
	oversized : () -> (),
	trailers  : () -> Array[(String, String)],
) -> #Stream {
	(chunks, whole) = incoming(source, limit, lost, oversized, trailers)
	#Stream(chunks = chunks, whole = whole)
}

// Calls 'action' with each part of the body of a request or a response as it comes. A text or bytes are one part.
each_chunk = [N](message : #Request | #Response, action : (Bytes) <- (..N) -> ()) -> () {
	chunks_of(body_of(message), action)
}

// Calls 'action' with each line of a body of UTF-8 as soon as the line is complete, without its end, "\n" or "\r\n".
each_line = [N](message : #Request | #Response, action : (String) <- (..N) -> ()) -> () {
	body = body_of(message)
	read_lines((emit : (Bytes) -> ()) { chunks_of(body, emit) }, #False(), bound(action))
}

// Calls 'action' with each event of a stream of server-sent events, as soon as it has arrived.
each_event = [N](message : #Request | #Response, action : (#Event) <- (..N) -> ()) -> () {
	body = body_of(message)
	held = bound(action)
	read_events((emit : (Bytes) -> ()) { chunks_of(body, emit) }, (data : String, name : String, id : String) {
		held(#Event(data = data, name = name, id = id))
	})
}

body_of =
	  (#Request(body, ..)) -> Body { body }
	& (#Response(body, ..)) -> Body {
		body |> (_ : #Upgrade) -> Body { "" } & (content : Body) -> Body { content }
	}

chunks_of = [N](body : Body, action : (Bytes) <- (..N) -> ()) -> () {
	body
	|> (stream : #Stream) {
		_ = stream.chunks(bound(action))
		()
	}
	 & (whole : String | Bytes) {
		data = bytes_of(whole)
		@if(binary.is_empty(data), (), action(data))
	 }
}

// Whether a media type says that a body is text.
is_textual = (media_type : String) -> Bool {
	lower = strings.to_lower(media_type)
	essence = strings.index_of(lower, ";")
		|> (#Some(at)) { strings.trim(strings.slice(lower, 0, at)) }
		 & (#None()) { lower }
	strings.starts_with(essence, "text/")
		|| strings.contains(lower, "charset=")
		|| arrays.exists(
			arrays.of("json", "xml", "yaml", "javascript", "x-www-form-urlencoded"),
			(ending : String) -> Bool { strings.ends_with(essence, ending) },
		)
}

// The first header with this name, in any capitals.
header =
	  (#Request(headers, ..), name : String) { find_header(headers, name) }
	& (#Response(headers, ..), name : String) { find_header(headers, name) }

// The cookies that a request sends, as pairs of a name and a value, in order.
cookies = (#Request(headers, ..)) -> Array[(String, String)] {
	given = arrays.filter(headers, (pair : (String, String)) -> Bool { strings.to_lower(pair.0) == "cookie" })
		|> arrays.flat_map((pair : (String, String)) -> Array[String] { strings.split(pair.1, ";") })
	arrays.choose(given, (item : String) -> Option[(String, String)] {
		strings.index_of(item, "=")
		|> (#Some(at)) {
			(name, value) = (strings.trim(strings.take(item, at)), strings.trim(strings.skip(item, at + 1)))
			@if(name == "", #None(), #Some((name, cookie_value(value))))
		}
		 & (#None()) { #None() }
	})
}

// The value of the cookie with a name that a request sends.
cookie = (request : #Request, name : String) -> Option[String] {
	arrays.find(cookies(request), (pair : (String, String)) -> Bool { pair.0 == name })
	|> (#Some(pair)) { #Some(pair.1) }
	 & (#None()) { #None() }
}

// The value of a cookie as it was before it was encoded. One that another program has set as it is stays so.
cookie_value = (value : String) -> String {
	bare = strings.length(value) > 1 && strings.starts_with(value, "\"") && strings.ends_with(value, "\"")
		|> (#True()) { strings.slice(value, 1, strings.length(value) - 2) }
		 & (#False()) { value }
	encoding.from_url(bare) |> (#Some(text)) { text } & (#None()) { bare }
}

// The response with a cookie that the client keeps and sends back. By default it lasts until the browser is closed, is
// sent for every path of the host that set it, only over HTTPS, and only with requests of pages of that site, except when
// a user follows a link to it, and no script of a page can read it. 'max_age' says how long the browser keeps it. A value
// is percent-encoded, which 'cookie' undoes.
with_cookie = (
	response  : #Response,
	name      : String,
	value     : String,
	path      : String = "/",
	domain    : String = "",
	max_age   : Option[time.#Duration] = #None(),
	secure    : Bool = #True(),
	http_only : Bool = #True(),
	same_site : "Strict" | "Lax" | "None" = "Lax",
) -> #Response {
	check_cookie(name, path, domain, secure, same_site)
	age = max_age |> (#Some(length)) { "; Max-Age=" <> show(math.max(length.milliseconds / 1000, 0)) } & (#None()) { "" }
	line = name <> "=" <> encoding.to_url(value)
		<> @if(path == "", "", "; Path=" <> path)
		<> @if(domain == "", "", "; Domain=" <> domain)
		<> age
		<> @if(secure, "; Secure", "")
		<> @if(http_only, "; HttpOnly", "")
		<> "; SameSite=" <> same_site
	#Response(status = response.status, headers = arrays.append(response.headers, arrays.of(("Set-Cookie", line))), body = response.body)
}

// The response that makes the client forget a cookie, which it set with this path and domain.
without_cookie = (response : #Response, name : String, path : String = "/", domain : String = "", secure : Bool = #True()) -> #Response {
	with_cookie(response, name, "", path = path, domain = domain, max_age = #Some(time.#Duration(milliseconds = 0)), secure = secure)
}

// A mistake that would make browsers ignore the cookie, or change what it says, stops the program.
check_cookie = (name : String, path : String, domain : String, secure : Bool, same_site : String) {
	wrong = (why : String) { panic("http: a cookie '" <> name <> "' " <> why) }
	@if(regex.is_match(name, "^[!#$%&'*+.^_`|~0-9A-Za-z-]+$"), (), wrong("has a name with a character that names cannot have."))
	@if(regex.is_match(path <> domain, "^[ -:<-~]*$"), (), wrong("has a path or a domain with ';' or a control character."))
	@if(same_site == "None" && not(secure), wrong("is sent with requests of other sites, so it must be 'secure'."), ())
	@if(
		strings.starts_with(name, "__Host-") && not(secure && path == "/" && domain == ""),
		wrong("has the prefix '__Host-', so it must be 'secure', with the path '/' and no domain."),
		(),
	)
	@if(strings.starts_with(name, "__Secure-") && not(secure), wrong("has the prefix '__Secure-', so it must be 'secure'."), ())
}

// The handler, which also lets pages of other sites call it (CORS). A browser asks a server before it sends a request
// that a page could not have made with a form, and gives a page the answer only if the server allows its site.
// 'origins' are those sites, such as "https://app.example.com", or "*" for every one. 'methods' and 'headers' are what
// their requests may use, where no 'headers' means those that they ask for, and 'exposed' are the headers of answers
// that the pages may read. 'allows_credentials' lets them send the cookies of their user, which cannot be allowed for
// every site, and 'max_age' is how long a browser remembers what was allowed.
cors = [N](
	handler            : Handler[(..N)],
	origins            : Array[String],
	methods            : Array[String] = arrays.of("GET", "HEAD", "PUT", "PATCH", "POST", "DELETE"),
	headers            : Array[String] = arrays.of(),
	exposed            : Array[String] = arrays.of(),
	allows_credentials : Bool = #False(),
	max_age            : Option[time.#Duration] = #None(),
) -> Handler[(..N)] {
	every = arrays.contains(origins, "*")
	@if(every && allows_credentials, panic("http.cors: credentials cannot be allowed for every site."), ())
	// What the answer says about the site of a request, and whether it depends on it.
	given = (origin : Option[String]) -> Array[(String, String)] {
		origin
		|> (#Some(site) ? every || arrays.contains(origins, site)) {
			arrays.concat(arrays.of(
				arrays.of(("Access-Control-Allow-Origin", @if(every, "*", site))),
				@if(allows_credentials, arrays.of(("Access-Control-Allow-Credentials", "true")), arrays.of()),
			))
		}
		 & (_) { arrays.of() }
	}
	varies = @if(every, arrays.of[(String, String)](), arrays.of(("Vary", "Origin")))
	preflight = (request : #Request, origin : String) -> #Response {
		allowed = given(#Some(origin))
		asked = header(request, "Access-Control-Request-Headers") |> options.default_value("")
		rules = arrays.is_empty(allowed) |> (#True()) { arrays.of[(String, String)]() } & (#False()) {
			named = arrays.is_empty(headers) |> (#True()) { asked } & (#False()) { strings.join(headers, ", ") }
			arrays.concat(arrays.of(
				allowed,
				arrays.of(("Access-Control-Allow-Methods", strings.join(methods, ", "))),
				@if(named == "", arrays.of(), arrays.of(("Access-Control-Allow-Headers", named))),
				max_age
				|> (#Some(length)) { arrays.of(("Access-Control-Max-Age", show(length.milliseconds / 1000))) }
				 & (#None()) { arrays.of() },
				@if(arrays.is_empty(headers), arrays.of(("Vary", "Access-Control-Request-Headers")), arrays.of()),
			))
		}
		#Response(status = 204, headers = arrays.concat(arrays.of(rules, varies)), body = "")
	}
	(request : #Request) -> #Response {
		origin = header(request, "Origin")
		(request.method, origin, header(request, "Access-Control-Request-Method"))
		|> (("OPTIONS", #Some(site), #Some(_))) { preflight(request, site) }
		 & (_) {
			// A response that the handler raises answers as well, so it needs the same headers.
			response = catch(() { handler(request) }) |> (#Ok(found)) { found } & (#Error(raised : #Response)) { raised }
			allowed = given(origin)
			shown = arrays.is_empty(allowed) || arrays.is_empty(exposed)
				|> (#True()) { arrays.of[(String, String)]() }
				 & (#False()) { arrays.of(("Access-Control-Expose-Headers", strings.join(exposed, ", "))) }
			#Response(
				status  = response.status,
				headers = arrays.concat(arrays.of(response.headers, allowed, shown, varies)),
				body    = response.body,
			)
		 }
	}
}

// The items of a header that is a list, such as 'Accept', in order. Such a header can occur several times.
header_values = (message : #Request | #Response, name : String) -> Array[String] {
	wanted = strings.to_lower(name)
	given = message |> (#Request(headers, ..)) { headers } & (#Response(headers, ..)) { headers }
	arrays.filter(given, (pair : (String, String)) -> Bool { strings.to_lower(pair.0) == wanted })
	|> arrays.flat_map((pair : (String, String)) -> Array[String] { strings.split(pair.1, ",") })
	|> arrays.map(strings.trim)
}

find_header = (headers : Array[(String, String)], name : String) -> Option[String] {
	wanted = strings.to_lower(name)
	arrays.find(headers, (pair : (String, String)) -> Bool { strings.to_lower(pair.0) == wanted })
	|> (#Some(pair)) { #Some(pair.1) }
	 & (#None()) { #None() }
}

// The type of the body, in lower case and without parameters, such as "application/json". It is empty if the message does
// not say it.
media_type = (message : #Request | #Response) -> String {
	given = header(message, "Content-Type") |> options.default_value("")
	arrays.at(strings.split(given, ";"), 0) |> strings.trim |> strings.to_lower
}

// The one of these types of bodies, such as "application/json", that the request would rather have as its answer, or
// '#None' if it wants none of them. Its header 'Accept' says that, and the earlier one of two that are as good is chosen.
preferred = (request : #Request, media_types : Array[String]) -> Option[String] {
	given = header_values(request, "Accept")
	wanted = arrays.map(@if(arrays.is_empty(given), arrays.of("*/*"), arrays.map(given, strings.to_lower)), (range : String) -> (String, Float) {
		parts = arrays.map(strings.split(range, ";"), strings.trim)
		weight = arrays.find(parts, (part : String) -> Bool { strings.starts_with(part, "q=") })
			|> (#Some(part)) { strings.parse_float(strings.skip(part, 2)) |> options.default_value(1.0) }
			 & (#None()) { 1.0 }
		(arrays.at(parts, 0), weight)
	})
	// The range that says the most about a type counts.
	weight_of = (media_type : String) -> Float {
		ranges = arrays.of(media_type, arrays.at(strings.split(media_type, "/"), 0) <> "/*", "*/*")
		arrays.choose(ranges, (range : String) -> Option[Float] {
			options.map(arrays.find(wanted, (entry : (String, Float)) -> Bool { entry.0 == range }), (entry : (String, Float)) -> Float { entry.1 })
		})
		|> arrays.first
		|> options.default_value(0.0)
	}
	arrays.fold(media_types, (#None(), 0.0), (best : (Option[String], Float), media_type : String) -> (Option[String], Float) {
		weight = weight_of(media_type)
		@if(weight > best.1, (#Some(media_type), weight), best)
	}).0
}

// The message with a header in place of any that has its name.
with_header = (#Request(method, url, headers, body), name : String, value : String) {
	#Request(method = method, url = url, headers = replaced(headers, name, value), body = body)
} & (#Response(status, headers, body), name : String, value : String) {
	#Response(status = status, headers = replaced(headers, name, value), body = body)
}

replaced = (headers : Array[(String, String)], name : String, value : String) -> Array[(String, String)] {
	wanted = strings.to_lower(name)
	others = arrays.filter(headers, (pair : (String, String)) -> Bool { not(strings.to_lower(pair.0) == wanted) })
	arrays.append(others, arrays.of((name, value)))
}

// The address with parameters after those that it has, encoded.
with_query = (url : String, parameters : Array[(String, String)]) -> String {
	arrays.is_empty(parameters)
	|> (#True()) { url }
	 & (#False()) {
		joined = arrays.map(parameters, (pair : (String, String)) -> String {
			encoding.to_url(pair.0) <> "=" <> encoding.to_url(pair.1)
		})
		|> strings.join("&")
		(address, _) = cut(url, "#")
		(_, given) = cut(url, "?")
		mark = given |> (#None()) { "?" } & (#Some("")) { "" } & (#Some(_)) { "&" }
		address <> mark <> joined <> strings.skip(url, strings.length(address))
	 }
}

is_success = (response : #Response) -> Bool { response.status >= 200 && response.status < 300 }

// The response, if its status is a success.
expect_success = (response : #Response) <- (fail : #Fail[#Status]) -> #Response {
	is_success(response)
	|> (#True()) { response }
	 & (#False()) { fail.raise(#Status(status = response.status, body = text_of(response.body))) }
}

// Gets JSON and reads it with a schema.
fetch = [A](url : String, schema : schemas.#Schema[A], headers : Array[(String, String)] = arrays.of()) -> A {
	response = expect_success(get(url, headers))
	schemas.parse(schema, text_of(response.body))
}

// ---- Responses ----

typed = (status : Int, media_type : String, body : Body) -> #Response {
	#Response(status = status, headers = arrays.of(("Content-Type", media_type)), body = body)
}

text = (body : String, status : Int = 200) -> #Response { typed(status, "text/plain; charset=utf-8", body) }

html = (body : String, status : Int = 200) -> #Response { typed(status, "text/html; charset=utf-8", body) }

json = (value : Json, status : Int = 200) -> #Response {
	typed(status, "application/json; charset=utf-8", json_data.stringify(value))
}

// Bytes, such as an image, with their media type.
bytes = (data : Bytes, media_type : String = "application/octet-stream", status : Int = 200) -> #Response {
	typed(status, media_type, data)
}

// A response whose body 'producer' writes in parts, each of which is sent at once. It suits what is large, or what is
// not known yet. 'producer' runs after the handler has returned, with the services of the handler. It can return trailers.
stream = [N](
	producer   : ((String | Bytes) -> ()) <- (..N) -> () | Array[(String, String)],
	media_type : String = "application/octet-stream",
	status     : Int = 200,
) -> #Response {
	typed(status, media_type, parts(producer))
}

// An event of a stream of server-sent events. 'name' is what a browser listens for, and 'id' is where it asks to
// continue after it was disconnected. Both are one line. 'data' can have several, whose ends all arrive as "\n".
#Event = (data = String, name = String, id = String)

event = (data : String, name : String = "message", id : String = "") -> #Event {
	#Event(data = data, name = name, id = id)
}

// A response that sends events as 'producer' writes them. A text is an event with the name "message". Its headers say that
// what is between the server and the client keeps nothing back.
events = [N](producer : ((String | #Event) -> ()) <- (..N) -> (), status : Int = 200) -> #Response {
	held = bound(producer)
	stream(
		(write : (String | Bytes) -> ()) { held((part : String | #Event) { write(framed(part)) }) },
		"text/event-stream",
		status,
	)
	|> with_header("Cache-Control", "no-cache")
	|> with_header("X-Accel-Buffering", "no")
}

framed =
	  (data : String) -> String { framed(event(data)) }
	& (#Event(data, name, id)) -> String {
		named = @if(name == "message", "", "event: " <> single(name) <> "\n")
		marked = @if(id == "", "", "id: " <> single(id) <> "\n")
		unified = strings.replace(strings.replace(data, "\r\n", "\n"), "\r", "\n")
		lines = arrays.map(strings.split(unified, "\n"), (line : String) -> String { "data: " <> line <> "\n" })
		named <> marked <> strings.join(lines, "") <> "\n"
	}

// What comes after a line break would be read as another field.
single = (line : String) -> String {
	@if(
		strings.contains(line, "\n") || strings.contains(line, "\r"),
		panic("http: the name and the id of an event cannot have a line break."),
		line,
	)
}

empty = (status : Int = 204) -> #Response { #Response(status = status, headers = arrays.of(), body = "") }

// A response that sends the client to another address, in which what is not ASCII is percent-encoded.
redirect = (address : String, status : Int = 302) -> #Response {
	#Response(status = status, headers = arrays.of(("Location", location(address))), body = "")
}

// The response, if it can be sent. A server looks at each one, and 'fixed' as well, so that a test finds the mistake.
verified = (response : #Response) -> #Response {
	valid = response.body
		|> (_ : #Upgrade) { response.status == 101 }
		 & (_) { response.status >= 200 && response.status < 600 }
	flaw = @if(
		valid,
		flaw_of_headers(response.headers),
		show(response.status) <> " is not the status of a response.",
	)
	@if(flaw == "", response, panic("http: " <> flaw))
}

// The request, if it can be sent.
sendable = (message : #Request) <- (fail : #Fail[HttpError]) -> #Request {
	flaw = flaw_of_method(message.method)
		|> ("") { flaw_of_headers(message.headers) }
		 & (found) { found }
	@if(flaw == "", with_body(message, without_trailers(message.body)), fail.raise(#InvalidRequest(message = flaw)))
}

// The client of .NET cannot send trailers.
without_trailers =
	  (stream : #Stream) -> Body {
		made_of((emit : (Bytes) -> ()) -> Array[(String, String)] {
			trailers = stream.chunks(emit)
			@if(arrays.is_empty(trailers), trailers, panic("http: a request cannot have trailers."))
		})
	  }
	& (whole : String | Bytes) -> Body { whole }

// ---- Requests ----

// The path of the address of a request, without the host and without the query, such as "/users/7".
path = (request : #Request) -> String {
	(address, _) = cut(request.url, "?")
	(before, after) = cut(address, "://")
	after |> (#None()) { before } & (#Some(rest)) {
		strings.index_of(rest, "/") |> (#Some(at)) { strings.skip(rest, at) } & (#None()) { "/" }
	}
}

// The address in two at the first 'mark', if there is one. The fragment, after '#', is only for the client.
cut = (url : String, mark : String) -> (String, Option[String]) {
	address = strings.index_of(url, "#") |> (#Some(at)) { strings.take(url, at) } & (#None()) { url }
	strings.index_of(address, mark)
	|> (#Some(at)) { (strings.take(address, at), #Some(strings.skip(address, at + strings.length(mark)))) }
	 & (#None()) { (address, #None()) }
}

// The parts of the path, decoded: "/users/7" is 'arrays.of("users", "7")'.
segments = (request : #Request) -> Array[String] {
	strings.split(path(request), "/")
	|> arrays.filter((part : String) -> Bool { part != "" })
	|> arrays.map((part : String) -> String { decoded(part) })
}

// The first value of a parameter of the query.
query = (request : #Request, name : String) -> Option[String] { arrays.get(queries(request, name), 0) }

// Every value of a parameter of the query, in order.
queries = (request : #Request, name : String) -> Array[String] {
	(_, given) = cut(request.url, "?")
	given |> (#None()) { arrays.of() } & (#Some(pairs)) { values_of(pairs, name) }
}

// The first value of a field of a form that a request sends as 'application/x-www-form-urlencoded', as a browser sends
// the one of a page.
form_value = (request : #Request, name : String) -> Option[String] { arrays.get(form_values(request, name), 0) }

// Every value of a field of such a form, in order. A request whose body is of another type has none.
form_values = (request : #Request, name : String) -> Array[String] {
	@if(media_type(request) == "application/x-www-form-urlencoded", values_of(body_text(request), name), arrays.of())
}

values_of = (pairs : String, name : String) -> Array[String] {
	strings.split(pairs, "&")
	|> arrays.filter((pair : String) -> Bool { decoded_form(key_of(pair)) == name })
	|> arrays.map((pair : String) -> String { decoded_form(strings.skip(pair, strings.length(key_of(pair)) + 1)) })
}

key_of = (pair : String) -> String {
	strings.index_of(pair, "=") |> (#Some(at)) { strings.slice(pair, 0, at) } & (#None()) { pair }
}

decoded = (part : String) -> String {
	encoding.from_url(part) |> (#Some(found)) { found } & (#None()) { part }
}

// In a query, '+' stands for a space.
decoded_form = (part : String) -> String { decoded(strings.replace(part, "+", " ")) }

// ---- Clients ----

// Runs 'body' with a client that sends requests over the network. It follows redirects, decompresses responses, and
// uses its connections again. A request that gets no answer within 100 seconds of being sent is unreachable.
//
// 'authority' holds certificates in PEM, such as that of a private certificate authority. If it is given, the client
// trusts those in place of the authorities of the system.
live = [A, N](body : () <- (..N, #Http) -> A, authority : String = "") <- (network : #Network) -> A {
	body() <- (#Http(
		send = (request : #Request) -> #Response {
			message = sendable(request)
			answer = exchange(authority, message.method, message.url, message.headers, payload_of(message.body), (media_type : String) -> Bool { is_textual(media_type) }) <- (network)
			(status, headers, content) = or_raise(answer)
			#Response(status = status, headers = headers, body = content)
		},
		receive = [A, N](request : #Request, action : (#Response) <- (..N) -> A) <- (fail : #Fail[HttpError]) -> A {
			message = sendable(request)
			broken = (reason : String) { fail.raise(#Unreachable(url = message.url, message = reason)) }
			result = open(authority, message.method, message.url, message.headers, payload_of(message.body), (
				status   : Int,
				headers  : Array[(String, String)],
				source   : System.IO.Stream,
				trailers : () -> Array[(String, String)],
			) -> A {
				content = arriving(source, 9223372036854775807, broken, () { () }, trailers)
				action(#Response(status = status, headers = headers, body = content))
			}) <- (network)
			or_raise(result)
		},
		connect = [A, N](request : #Request, talk : (#Socket) <- (..N) -> A) -> A {
			message = sendable(request)
			result = dial(authority, message.url, message.headers, (raw : System.Net.WebSockets.WebSocket) -> A {
				socket = linked(raw, 9223372036854775807)
				ensure(() { talk(socket) }, socket.close)
			}) <- (network)
			or_raise(result)
		},
	))
}

payload_of = (stream : #Stream) { stream.chunks } & (whole : String | Bytes) { whole }

// Runs 'body' with a client whose requests 'handler' answers, without a network. What each side receives is what it
// would over a network: the handler gets a body in parts, 'send' gives a text or bytes, and the answer to a request with
// the method HEAD has no body.
fixed = [A, N, M](handler : Handler[(..N)], body : () <- (..M, #Http) -> A) -> A {
	// The requests come from 'body', and the services of the handler from here.
	answer = bound((message : #Request) -> #Response {
		sent = sendable(message)
		arrived = received(with_body(sent, in_parts(sent.body)))
		response = catch(() { handler(arrived) }) |> (#Ok(found)) { verified(found) } & (#Error(found)) { verified(found) }
		bodiless = message.method == "HEAD" || response.status == 204 || response.status == 304
		received(@if(bodiless, with_body(response, ""), response))
	})
	body() <- (#Http(
		send = (message : #Request) -> #Response { collected(answer(message)) },
		receive = [A, N](message : #Request, action : (#Response) <- (..N) -> A) -> A {
			response = answer(message)
			response.body
			|> (_ : #Upgrade) { action(upgrade_required()) }
			 & (content : Body) { action(with_body(response, in_parts(content))) }
		},
		connect = [A, N](message : #Request, talk : (#Socket) <- (..N) -> A) <- (fail : #Fail[HttpError]) -> A {
			answer(message).body
			|> (upgrade : #Upgrade) { meet(upgrade.serve, talk) }
			 & (_ : Body) {
				fail.raise(#Unreachable(url = message.url, message = "The server does not answer with a WebSocket."))
			 }
		},
	))
}

// What a server says to a request for a WebSocket that does not ask for one.
upgrade_required = () -> #Response { text("Upgrade Required", status = 426) }

// Runs both sides of a connection in memory at the same time. Closing either side closes the connection, as it does
// over a network; a side that returns, or fails, closes it too.
meet = [A, N](serve : (#Socket) -> (), talk : (#Socket) <- (..N) -> A) -> A {
	talking = bound(talk)
	up = queues.unbounded[Message]()
	down = queues.unbounded[Message]()
	cell(#None(), (read : () -> Option[Closing], _ : (Option[Closing]) -> (), update : ((Option[Closing]) -> Option[Closing]) -> Option[Closing]) -> A {
		// 'update' lets one caller at a time in, so nothing is offered to a queue that another is closing.
		sender = (queue : #Queue[Message]) -> (Message) -> () {
			(message : Message) {
				_ = update((closing : Option[Closing]) -> Option[Closing] {
					@if(closing == #None(), queue.offer(message), ())
					closing
				})
				()
			}
		}
		shut = (closing : Closing) {
			_ = update(
				  (#None()) -> Option[Closing] { #Some(closing) }
				& (earlier : Option[Closing]) -> Option[Closing] { earlier },
			)
			// The state says who closed the connection before a queue ends, so that whoever receives the end finds it.
			up.close()
			down.close()
		}
		side = (by_server : Bool, sent : #Queue[Message], arriving : #Queue[Message]) -> #Socket {
			#Socket(
				send    = sender(sent),
				receive = arriving.take,
				is_open = () -> Bool { read() == #None() },
				close = (status : Int = 1000, reason : String = "") {
					shut((by_server = by_server, status = allowed(status), reason = brief(reason)))
					// What arrived before the side that closes received it is not wanted.
					_ = queues.drain(arriving)
					()
				},
				closed = () -> Option[(Int, String)] {
					read()
					|> (#Some(closing) ? closing.by_server != by_server) { #Some((closing.status, closing.reason)) }
					 & (_) { #None() }
				},
			)
		}
		returned = (by_server : Bool) { shut((by_server = by_server, status = 1000, reason = "")) }
		scopes.run(() {
			serving = tasks.start(() { ensure(() { serve(side(#True(), down, up)) }, () { returned(#True()) }) })
			// A client that has gone, for whatever reason, does not cancel what the server has left to do.
			scopes.defer(() {
				_ = serving.await()
				()
			})
			ensure(() { talking(side(#False(), up, down)) }, () { returned(#False()) })
		})
	})
}

// The status with which a side closes a connection. The others mean that there was none, or are not given out.
allowed = (status : Int) -> Int {
	is_known = status >= 1000 && status <= 1003 || status >= 1007 && status <= 1014 || status >= 3000 && status <= 4999
	@if(is_known, status, panic("http: a connection cannot be closed with the status " <> show(status) <> "."))
}

// Which side has closed a connection, and what it said.
Closing = (by_server = Bool, status = Int, reason = String)

// The message as it arrives: a network loses the spaces around the value of a header.
received = (#Request(method, url, headers, body)) {
	#Request(method = method, url = url, headers = arrays.map(headers, bare), body = body)
} & (#Response(status, headers, body)) {
	#Response(status = status, headers = arrays.map(headers, bare), body = body)
}

bare = (header : (String, String)) -> (String, String) { (header.0, regex.replace(header.1, "^[ \t]+|[ \t]+$", "")) }

with_body =
	  (#Request(method, url, headers, ..), body : Body) {
		#Request(method = method, url = url, headers = headers, body = body)
	  }
	& (#Response(status, headers, ..), body : Body) { #Response(status = status, headers = headers, body = body) }

// A body as it arrives: nothing is an empty text, and anything else comes in parts.
in_parts =
	  (stream : #Stream) -> Body { stream }
	& (whole : String | Bytes) -> Body {
		data = bytes_of(whole)
		binary.is_empty(data)
		|> (#True()) { "" }
		 & (#False()) { parts((write : (String | Bytes) -> ()) { write(data) }) }
	}

// A response as 'send' gives it.
collected = (response : #Response) -> #Response {
	response.body |> (_ : #Upgrade) { upgrade_required() } & (content : Body) { whole(response, content) }
}

whole = (response : #Response, content : Body) -> #Response {
	data = bytes_of(content)
	media_type = header(response, "content-type") |> options.default_value("")
	binary.is_empty(data) || is_textual(media_type)
	|> (#True()) { with_body(response, encoding.from_utf8_lossy(data)) }
	 & (#False()) { with_body(response, data) }
}
