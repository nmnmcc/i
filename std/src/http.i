// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// HTTP: requests, responses, and the client. A function that sends a request needs '#Http', which 'online' provides
// with the network and 'fixed' with a function, such as the one that a server runs.
//
//     http.online(() {
//         response = http.get("https://example.com/")
//         users = http.fetch("https://example.com/users", schema.array(user))
//     })
//
// A request that gets an answer succeeds, whatever its status. 'expect_success' raises one that is not a success. To
// limit the time that a request takes, put it in 'tasks.timeout'.
//
// A body is a text, bytes, or parts. 'send' gives a response whole: a text if its content type says so, and bytes
// otherwise. A server receives the body of a request in parts, and so does 'receive' that of a response. 'body_text'
// and 'body_bytes' give the whole body, whichever it is, and 'each_chunk', 'each_line', and 'each_event' take it as it
// comes, without keeping it:
//
//     http.receive(http.request("GET", url), (response) { http.each_chunk(response, save) })
//
// A body in parts is made by a function that passes each part to its argument, and returns after the last one:
//
//     http.stream((write) { or_panic(() { files.read_chunks("video.mp4", write) }) }, "video/mp4")
//     http.events((send) { send("started") send("done") })

(
	std/arrays,
	binary = (Bytes) = std/bytes,
	(bound, if, not) = std/core,
	std/coroutines,
	std/encoding,
	(catch, raise) = std/failures,
	(#Network) = std/host,
	(Json) = std/json,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	data = std/schema,
	(cell) = std/states,
	std/strings,
)

(
	#Request(..),
	#Response(..),
	#Unreachable(..),
	#InvalidUrl(..),
	#Status(..),
	HttpError,
	Handler,
	#Http(..),
	Body,
	#Stream,
	parts,
	arriving,
	#Event(..),
	event,
	send,
	receive,
	map_request,
	request,
	get,
	post,
	put,
	patch,
	delete,
	header,
	with_header,
	with_query,
	is_success,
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
	json_response,
	empty,
	redirect,
	path,
	segments,
	query,
	queries,
	online,
	fixed,
)

--- C#
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Runtime.ExceptionServices;
using System.Security.Authentication;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Threading;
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

public static HttpContent TextContent(string text) => Content(Encoding.UTF8.GetBytes(text), "text/plain; charset=utf-8");

public static HttpContent BytesContent(Bytes data) => Content(data.Memory, "application/octet-stream");

public static HttpContent PartsContent(Action<Action<Bytes>> produce) => new Producer(produce);

private static HttpContent Content(ReadOnlyMemory<byte> data, string kind)
{
    var content = new ReadOnlyMemoryContent(data);
    content.Headers.TryAddWithoutValidation("Content-Type", kind);
    return content;
}

private sealed class Producer : HttpContent
{
    private readonly Action<Action<Bytes>> produce;

    // Runs when the last part has been sent, and holds what stopped 'produce'.
    public Action Sent = () => { };
    public ExceptionDispatchInfo Failure;

    public Producer(Action<Action<Bytes>> produce)
    {
        this.produce = produce;
        Headers.TryAddWithoutValidation("Content-Type", "application/octet-stream");
    }

    // The client calls this on the thread that sends, whose stack is deep enough for 'produce'.
    protected override void SerializeToStream(Stream stream, TransportContext context, CancellationToken cancellation)
    {
        Exception broken = null;
        try
        {
            produce(part =>
            {
                if (part.Length == 0) return;
                try
                {
                    stream.Write(part.Memory.Span);
                    stream.Flush();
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
    }

    protected override Task SerializeToStreamAsync(Stream stream, TransportContext context) =>
        throw new NotSupportedException("A body in parts is sent by a call that waits for it.");

    protected override bool TryComputeLength(out long length)
    {
        length = 0;
        return false;
    }
}

private static HttpRequestMessage Build(string method, string url, string[] names, string[] values, HttpContent content)
{
    var request = new HttpRequestMessage(new HttpMethod(method), url);
    var kind = content.Headers.ContentType;
    content.Headers.ContentType = null;
    var empty = content.Headers.ContentLength == 0;
    if (!empty || method is "POST" or "PUT" or "PATCH") request.Content = content;
    for (var i = 0; i < names.Length; i++)
        if (!request.Headers.TryAddWithoutValidation(names[i], values[i]))
            request.Content?.Headers.TryAddWithoutValidation(names[i], values[i]);
    // A body that says nothing about its content is what it was made of.
    if (!empty && request.Content is { Headers.ContentType: null } untyped) untyped.Headers.ContentType = kind;
    return request;
}

private static HttpResponseMessage Perform(
    string authority, HttpRequestMessage request, HttpCompletionOption completion, CancellationTokenSource limit)
{
    if (request.Content is Producer producer)
    {
        producer.Sent = () => limit.CancelAfter(Patience);
        try
        {
            var response = Client(authority).Send(request, completion, limit.Token);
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
    return Client(authority).SendAsync(request, completion, limit.Token).GetAwaiter().GetResult();
}

// What kind of failure an exception is, or -1 if it is none of the request: 0 when no answer came, and 1 when the
// request cannot be sent at all. A cancelled task abandons the request.
private static (long Kind, string Reason) Explain(Exception e, CancellationToken cancellation) => e switch
{
    UriFormatException or InvalidOperationException or NotSupportedException or ArgumentException or FormatException =>
        (1, e.Message),
    OperationCanceledException when !cancellation.IsCancellationRequested => (0, "The request took too long."),
    HttpRequestException { InnerException: AuthenticationException cause } => (0, cause.Message),
    HttpRequestException or IOException => (0, e.Message),
    _ => (-1, ""),
};

private static (string[] Names, string[] Values) Fields(HttpResponseMessage response)
{
    var names = new List<string>();
    var values = new List<string>();
    foreach (var header in response.Headers.Concat(response.Content.Headers))
        foreach (var value in header.Value)
        {
            names.Add(header.Key);
            values.Add(value);
        }
    return (names.ToArray(), values.ToArray());
}

// Sends a request and waits for the whole answer.
public static R Exchange<R>(
    string authority,
    string method,
    string url,
    string[] names,
    string[] values,
    HttpContent content,
    Func<string, bool> textual,
    Func<long, string[], string[], string, R> answeredText,
    Func<long, string[], string[], Bytes, R> answeredBytes,
    Func<long, string, R> failed)
{
    var cancellation = global::I.Runtime.Cancellation.Current;
    using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
    long status;
    string text = null;
    byte[] data = null;
    (string[] Names, string[] Values) fields;
    try
    {
        using var request = Build(method, url, names, values, content);
        using var response = Perform(authority, request, HttpCompletionOption.ResponseContentRead, limit);
        status = (long)response.StatusCode;
        var received = response.Content.ReadAsByteArrayAsync(limit.Token).GetAwaiter().GetResult();
        if (received.Length == 0 || textual(response.Content.Headers.ContentType?.ToString() ?? ""))
            text = response.Content.ReadAsStringAsync(limit.Token).GetAwaiter().GetResult();
        else
            data = received;
        fields = Fields(response);
    }
    catch (Exception e) when (Explain(e, cancellation).Kind >= 0)
    {
        var (kind, reason) = Explain(e, cancellation);
        return failed(kind, reason);
    }
    return data == null
        ? answeredText(status, fields.Names, fields.Values, text)
        : answeredBytes(status, fields.Names, fields.Values, Bytes.Own(data));
}

// Sends a request and calls 'answered' when the answer starts to arrive, while the connection is open.
public static void Open(
    string authority,
    string method,
    string url,
    string[] names,
    string[] values,
    HttpContent content,
    Action<long, string[], string[], Stream> answered,
    Action<long, string> failed)
{
    var cancellation = global::I.Runtime.Cancellation.Current;
    using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
    HttpResponseMessage response;
    Stream source;
    try
    {
        using var request = Build(method, url, names, values, content);
        response = Perform(authority, request, HttpCompletionOption.ResponseHeadersRead, limit);
        // A body that goes on for hours, such as a stream of events, is not late.
        limit.CancelAfter(System.Threading.Timeout.InfiniteTimeSpan);
        source = response.Content.ReadAsStream(limit.Token);
    }
    catch (Exception e) when (Explain(e, cancellation).Kind >= 0)
    {
        var (kind, reason) = Explain(e, cancellation);
        failed(kind, reason);
        return;
    }
    using (response)
    using (source)
    {
        var fields = Fields(response);
        answered((long)response.StatusCode, fields.Names, fields.Values, source);
    }
}

// ---- What arrives ----

// Calls 'made' with the two ways to read a body that has not arrived yet. 'lost' says that it cannot be read further,
// and 'oversized' that it is longer than 'limit' and was asked for whole. Neither returns.
public static R Incoming<R>(
    Stream source,
    long limit,
    Action<string> lost,
    Action oversized,
    Func<Action<Action<Bytes>>, Func<Bytes>, R> made)
{
    var body = new Arriving(source, limit, lost, oversized);
    return made(body.Each, body.Whole);
}

// It is read in parts once, or whole any number of times.
private sealed class Arriving(Stream source, long limit, Action<string> lost, Action oversized)
{
    private Bytes kept;
    private bool taken;

    public void Each(Action<Bytes> consume)
    {
        Bytes known;
        lock (this)
        {
            known = kept;
            if (known == null) Take();
        }
        if (known != null)
        {
            if (known.Length > 0) consume(known);
            return;
        }
        var buffer = new byte[64 * 1024];
        for (var count = Read(buffer); count > 0; count = Read(buffer))
            consume(Bytes.Own(buffer.AsSpan(0, count).ToArray()));
    }

    public Bytes Whole()
    {
        lock (this)
        {
            if (kept != null) return kept;
            Take();
            var all = new MemoryStream();
            var buffer = new byte[64 * 1024];
            for (var count = Read(buffer); count > 0; count = Read(buffer))
            {
                if (all.Length + count > limit) oversized();
                all.Write(buffer, 0, count);
            }
            return kept = Bytes.Own(all.ToArray());
        }
    }

    private void Take()
    {
        if (taken) throw new ProgramStoppedException("http: the body has been read in parts already.");
        taken = true;
    }

    private int Read(byte[] buffer)
    {
        try
        {
            return source.ReadAsync(buffer, global::I.Runtime.Cancellation.Current).AsTask().GetAwaiter().GetResult();
        }
        catch (ObjectDisposedException)
        {
            throw new ProgramStoppedException("http: the body is gone, because its connection has been closed.");
        }
        catch (Exception e) when (e is IOException or HttpRequestException)
        {
            lost(e.Message);
            throw new ProgramStoppedException("http: " + e.Message);
        }
    }
}

// ---- Lines and events ----

// The lines of UTF-8 that 'source' writes, without their ends.
public static void ReadLines(Action<Action<Bytes>> source, Action<string> consume)
{
    var pending = new MemoryStream();
    void Emit()
    {
        var length = (int)pending.Length;
        var buffer = pending.GetBuffer();
        if (length > 0 && buffer[length - 1] == '\r') length--;
        consume(Encoding.UTF8.GetString(buffer, 0, length));
        pending.SetLength(0);
    }
    source(part =>
    {
        var rest = part.Memory.Span;
        for (var end = rest.IndexOf((byte)'\n'); end >= 0; end = rest.IndexOf((byte)'\n'))
        {
            pending.Write(rest[..end]);
            Emit();
            rest = rest[(end + 1)..];
        }
        pending.Write(rest);
    });
    if (pending.Length > 0) Emit();
}

// The events of a stream of 'text/event-stream', as browsers read them.
public static void ReadEvents(Action<Action<Bytes>> source, Action<string, string, string> consume)
{
    var data = new StringBuilder();
    var name = "";
    var id = "";
    var any = false;
    ReadLines(source, line =>
    {
        if (line.Length == 0)
        {
            if (any) consume(data.ToString(), name.Length == 0 ? "message" : name, id);
            data.Clear();
            name = "";
            any = false;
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
        else if (field == "id") id = value;
    });
}

--- i

// What a message carries: a text, bytes, or a body in parts.
Body = String | Bytes | #Stream

// A body in parts. 'chunks' passes each part to its argument, in order, and returns after the last one. 'whole' is all
// of them in one. 'parts' makes one.
#Stream = (chunks = ((Bytes) -> ()) -> (), whole = () -> Bytes)

// 'url' is the whole address for a client, such as "https://example.com/users?page=2". A header can occur more than
// once.
#Request = (
	method  = String,
	url     = String,
	headers = Array[(String, String)],
	body    = Body,
)

#Response = (status = Int, headers = Array[(String, String)], body = Body)

// No answer came: the name is not known, the connection was refused, or it was lost.
#Unreachable = (url = String, message = String)

// The address is not one that a request can be sent to.
#InvalidUrl = (url = String)

// An answer whose status is not a success.
#Status = (status = Int, body = String)

HttpError = #Unreachable | #InvalidUrl

// What answers requests: a server, or a test in place of one. Raising a response answers with it at once, from any
// depth of calls.
Handler = [N](#Request) <- (..N, #Fail[#Response]) -> #Response

// 'send' gives the response when all of it has arrived. 'receive' passes it to a function as soon as it starts to
// arrive, and its body is read while the function runs.
#Http = (
	send    = (#Request) <- (#Fail[HttpError]) -> #Response,
	receive = (#Request, (#Response) -> ()) <- (#Fail[HttpError]) -> (),
)

send = (message : #Request) <- (http : #Http) -> #Response { http.send(message) }

// A client that sends every request of 'client' as 'change' makes it, such as with a header that authorizes it:
//
//     signed = http.map_request(client, (message : #Request) { http.with_header(message, "Authorization", token) })
//     list() <- (signed)
map_request = [N](client : #Http, change : (#Request) <- (..N) -> #Request) -> #Http {
	changed = bound(change)
	#Http(
		send = (message : #Request) <- (fail : #Fail[HttpError]) -> #Response { client.send(changed(message)) },
		receive = (message : #Request, consume : (#Response) -> ()) <- (fail : #Fail[HttpError]) {
			client.receive(changed(message), consume)
		},
	)
}

// Sends a request and runs 'consume' with the response while it arrives, such as a large file or a stream of events.
// The result is that of 'consume'. The body can be read only inside 'consume'.
receive = [A, N](message : #Request, consume : (#Response) <- (..N) -> A) <- (http : #Http) -> A {
	cell(#None(), (read : () -> Option[A], write : (Option[A]) -> (), _ : ((Option[A]) -> Option[A]) -> Option[A]) -> A {
		http.receive(message, bound((response : #Response) { write(#Some(consume(response))) }))
		read() |> (#Some(result)) { result } & (#None()) { panic("http: the client did not pass on a response.") }
	})
}

request = (
	method  : String,
	url     : String,
	body    : Body = "",
	headers : Array[(String, String)] = arrays.of(),
) -> #Request {
	#Request(method = method, url = url, headers = headers, body = body)
}

get = (url : String, headers : Array[(String, String)] = arrays.of()) <- (http : #Http) -> #Response {
	send(request("GET", url, headers = headers))
}

post = (url : String, body : Body, headers : Array[(String, String)] = arrays.of()) <- (http : #Http) -> #Response {
	send(request("POST", url, body = body, headers = headers))
}

put = (url : String, body : Body, headers : Array[(String, String)] = arrays.of()) <- (http : #Http) -> #Response {
	send(request("PUT", url, body = body, headers = headers))
}

patch = (url : String, body : Body, headers : Array[(String, String)] = arrays.of()) <- (http : #Http) -> #Response {
	send(request("PATCH", url, body = body, headers = headers))
}

delete = (url : String, headers : Array[(String, String)] = arrays.of()) <- (http : #Http) -> #Response {
	send(request("DELETE", url, headers = headers))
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

bytes_of =
	  (text : String) -> Bytes { encoding.to_utf8(text) }
	& (data : Bytes) -> Bytes { data }
	& (stream : #Stream) -> Bytes { stream.whole() }

// ---- Bodies in parts ----

// A body that 'producer' writes in parts, which are sent or read one at a time. 'producer' runs each time the body is
// sent or read, with the services of this call.
parts = [N](producer : ((String | Bytes) -> ()) <- (..N) -> ()) -> #Stream {
	held = bound(producer)
	chunks = (emit : (Bytes) -> ()) { held((part : String | Bytes) { emit(bytes_of(part)) }) }
	#Stream(chunks = chunks, whole = () -> Bytes { binary.concat(coroutines.collect(chunks)) })
}

// The body that a stream of .NET holds, which is read when it is asked for. 'lost' says that it cannot be read further,
// and 'oversized' that it was asked for whole and is longer than 'limit'. Neither returns.
arriving = (source : System.IO.Stream, limit : Int, lost : (String) -> (), oversized : () -> ()) -> #Stream {
	incoming(source, limit, lost, oversized, (each : ((Bytes) -> ()) -> (), whole : () -> Bytes) -> #Stream {
		#Stream(chunks = each, whole = whole)
	})
}

// Calls 'consume' with each part of the body of a request or a response as it comes. A text or bytes are one part.
each_chunk = [N](message : #Request | #Response, consume : (Bytes) <- (..N) -> ()) -> () {
	chunks_of(body_of(message), consume)
}

// Calls 'consume' with each line of a body of UTF-8, without the end of the line, as soon as the line is complete.
each_line = [N](message : #Request | #Response, consume : (String) <- (..N) -> ()) -> () {
	body = body_of(message)
	read_lines((emit : (Bytes) -> ()) { chunks_of(body, emit) }, bound(consume))
}

// Calls 'consume' with each event of a stream of server-sent events, as soon as it has arrived.
each_event = [N](message : #Request | #Response, consume : (#Event) <- (..N) -> ()) -> () {
	body = body_of(message)
	held = bound(consume)
	read_events((emit : (Bytes) -> ()) { chunks_of(body, emit) }, (data : String, name : String, id : String) {
		held(#Event(data = data, name = name, id = id))
	})
}

body_of = (#Request(body, ..)) { body } & (#Response(body, ..)) { body }

chunks_of = [N](body : Body, consume : (Bytes) <- (..N) -> ()) -> () {
	body
	|> (stream : #Stream) { stream.chunks(bound(consume)) }
	 & (whole : String | Bytes) {
		data = bytes_of(whole)
		@if(binary.is_empty(data), (), consume(data))
	 }
}

// Whether a content type says that a body is text.
is_textual = (content_type : String) -> Bool {
	lower = strings.to_lower(content_type)
	kind = strings.index_of(lower, ";")
		|> (#Some(at)) { strings.trim(strings.slice(lower, 0, at)) }
		 & (#None()) { lower }
	strings.starts_with(kind, "text/")
		|| strings.contains(lower, "charset=")
		|| arrays.exists(
			arrays.of("json", "xml", "yaml", "javascript", "x-www-form-urlencoded"),
			(ending : String) -> Bool { strings.ends_with(kind, ending) },
		)
}

// The first header with this name, in any capitals.
header =
	  (#Request(headers, ..), name : String) { find_header(headers, name) }
	& (#Response(headers, ..), name : String) { find_header(headers, name) }

find_header = (headers : Array[(String, String)], name : String) -> Option[String] {
	wanted = strings.to_lower(name)
	arrays.find(headers, (pair : (String, String)) -> Bool { strings.to_lower(pair.0) == wanted })
	|> (#Some(pair)) { #Some(pair.1) }
	 & (#None()) { #None() }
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

// The address with parameters after it, encoded.
with_query = (url : String, parameters : Array[(String, String)]) -> String {
	arrays.is_empty(parameters)
	|> (#True()) { url }
	 & (#False()) {
		joined = arrays.map(parameters, (pair : (String, String)) -> String {
			encoding.to_url(pair.0) <> "=" <> encoding.to_url(pair.1)
		})
		|> strings.join("&")
		url <> @if(strings.contains(url, "?"), "&", "?") <> joined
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
fetch = [A](url : String, schema : data.#Schema[A], headers : Array[(String, String)] = arrays.of()) <- (http : #Http) -> A {
	response = expect_success(get(url, headers))
	data.parse(schema, text_of(response.body))
}

// ---- Responses ----

typed = (status : Int, kind : String, body : Body) -> #Response {
	#Response(status = status, headers = arrays.of(("Content-Type", kind)), body = body)
}

text = (body : String, status : Int = 200) -> #Response { typed(status, "text/plain; charset=utf-8", body) }

html = (body : String, status : Int = 200) -> #Response { typed(status, "text/html; charset=utf-8", body) }

json_response = (value : Json, status : Int = 200) -> #Response {
	typed(status, "application/json; charset=utf-8", json.stringify(value))
}

// Bytes, such as an image, with their content type.
bytes = (data : Bytes, kind : String = "application/octet-stream", status : Int = 200) -> #Response {
	typed(status, kind, data)
}

// A response whose body 'producer' writes in parts, each of which is sent at once. It suits what is large, or what is
// not known yet. 'producer' runs after the handler has returned, with the services of the handler.
stream = [N](
	producer : ((String | Bytes) -> ()) <- (..N) -> (),
	kind     : String = "application/octet-stream",
	status   : Int = 200,
) -> #Response {
	typed(status, kind, parts(producer))
}

// An event of a stream of server-sent events. 'name' is what a browser listens for, and 'id' is where it asks to
// continue after it was disconnected.
#Event = (data = String, name = String, id = String)

event = (data : String, name : String = "message", id : String = "") -> #Event {
	#Event(data = data, name = name, id = id)
}

// A response that sends events as 'producer' writes them. A text is an event with the name "message".
events = [N](producer : ((String | #Event) -> ()) <- (..N) -> (), status : Int = 200) -> #Response {
	held = bound(producer)
	stream(
		(write : (String | Bytes) -> ()) { held((part : String | #Event) { write(framed(part)) }) },
		"text/event-stream",
		status,
	)
}

framed =
	  (data : String) -> String { framed(event(data)) }
	& (#Event(data, name, id)) -> String {
		named = @if(name == "message", "", "event: " <> name <> "\n")
		marked = @if(id == "", "", "id: " <> id <> "\n")
		lines = arrays.map(strings.split(data, "\n"), (line : String) -> String { "data: " <> line <> "\n" })
		named <> marked <> strings.join(lines, "") <> "\n"
	}

empty = (status : Int = 204) -> #Response { #Response(status = status, headers = arrays.of(), body = "") }

redirect = (location : String, status : Int = 302) -> #Response {
	#Response(status = status, headers = arrays.of(("Location", location)), body = "")
}

// ---- Requests ----

// The path of the address of a request, without the host and without the query, such as "/users/7".
path = (request : #Request) -> String {
	rest = after_host(request.url)
	strings.index_of(rest, "?") |> (#Some(at)) { strings.slice(rest, 0, at) } & (#None()) { rest }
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
	rest = after_host(request.url)
	strings.index_of(rest, "?")
	|> (#None()) { arrays.of() }
	 & (#Some(at)) {
		strings.split(strings.skip(rest, at + 1), "&")
		|> arrays.filter((pair : String) -> Bool { decoded_form(key_of(pair)) == name })
		|> arrays.map((pair : String) -> String {
			decoded_form(strings.skip(pair, strings.length(key_of(pair)) + 1))
		})
	 }
}

key_of = (pair : String) -> String {
	strings.index_of(pair, "=") |> (#Some(at)) { strings.slice(pair, 0, at) } & (#None()) { pair }
}

decoded = (part : String) -> String {
	encoding.from_url(part) |> (#Some(found)) { found } & (#None()) { part }
}

// In a query, '+' stands for a space.
decoded_form = (part : String) -> String { decoded(strings.replace(part, "+", " ")) }

after_host = (url : String) -> String {
	strings.index_of(url, "://")
	|> (#None()) { url }
	 & (#Some(scheme)) {
		rest = strings.skip(url, scheme + 3)
		strings.index_of(rest, "/")
		|> (#Some(slash)) { strings.skip(rest, slash) }
		 & (#None()) {
			strings.index_of(rest, "?") |> (#Some(at)) { "/" <> strings.skip(rest, at) } & (#None()) { "/" }
		 }
	 }
}

// ---- Clients ----

// Runs 'body' with a client that sends requests over the network. It follows redirects, decompresses responses, and
// uses its connections again. A request that gets no answer within 100 seconds of being sent is unreachable.
//
// 'authority' holds certificates in PEM, such as that of a private certificate authority. If it is given, the client
// trusts those in place of the authorities of the system.
online = [A, N](body : () <- (..N, #Http) -> A, authority : String = "") <- (network : #Network) -> A {
	body() <- (#Http(
		send = (message : #Request) <- (fail : #Fail[HttpError]) -> #Response {
			answered = (status : Int, found : Array[String], given : Array[String], content : Body) -> #Response {
				#Response(status = status, headers = arrays.zip(found, given), body = content)
			}
			exchange(
				authority,
				message.method,
				message.url,
				names_of(message.headers),
				values_of(message.headers),
				content_of(message.body),
				(kind : String) -> Bool { is_textual(kind) },
				(status : Int, found : Array[String], given : Array[String], content : String) -> #Response {
					answered(status, found, given, content)
				},
				(status : Int, found : Array[String], given : Array[String], content : Bytes) -> #Response {
					answered(status, found, given, content)
				},
				(kind : Int, reason : String) -> #Response { fail.raise(problem(message.url, kind, reason)) },
			)
		},
		receive = (message : #Request, consume : (#Response) -> ()) <- (fail : #Fail[HttpError]) {
			open(
				authority,
				message.method,
				message.url,
				names_of(message.headers),
				values_of(message.headers),
				content_of(message.body),
				(status : Int, found : Array[String], given : Array[String], source : System.IO.Stream) {
					broken = (reason : String) { fail.raise(problem(message.url, 0, reason)) }
					content = arriving(source, 9223372036854775807, broken, () { () })
					consume(#Response(status = status, headers = arrays.zip(found, given), body = content))
				},
				(kind : Int, reason : String) { fail.raise(problem(message.url, kind, reason)) },
			)
		},
	))
}

names_of = (headers : Array[(String, String)]) -> Array[String] {
	arrays.map(headers, (header : (String, String)) -> String { header.0 })
}

values_of = (headers : Array[(String, String)]) -> Array[String] {
	arrays.map(headers, (header : (String, String)) -> String { header.1 })
}

content_of =
	  (text : String) { text_content(text) }
	& (data : Bytes) { bytes_content(data) }
	& (stream : #Stream) { parts_content(stream.chunks) }

problem = (url : String, kind : Int, reason : String) -> HttpError {
	kind
	|> (0) { #Unreachable(url = url, message = reason) }
	 & (_) { #InvalidUrl(url = url) }
}

// Runs 'body' with a client whose requests 'handler' answers, without a network. What each side receives is what it
// would over a network: the handler gets a body in parts, and 'send' gives a text or bytes.
fixed = [A, N, M](handler : Handler[(..N)], body : () <- (..M, #Http) -> A) -> A {
	// The requests come from 'body', and the services of the handler from here.
	answer = bound((message : #Request) -> #Response {
		arrived = with_body(message, in_parts(message.body))
		catch(() { handler(arrived) }) |> (#Ok(response)) { response } & (#Error(response)) { response }
	})
	body() <- (#Http(
		send = (message : #Request) -> #Response { collected(answer(message)) },
		receive = (message : #Request, consume : (#Response) -> ()) {
			response = answer(message)
			consume(with_body(response, in_parts(response.body)))
		},
	))
}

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
	data = bytes_of(response.body)
	kind = header(response, "content-type") |> options.default_value("")
	binary.is_empty(data) || is_textual(kind)
	|> (#True()) { with_body(response, encoding.from_utf8_lossy(data)) }
	 & (#False()) { with_body(response, data) }
}
