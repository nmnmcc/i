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
// A body is a text or bytes. What arrives over the network is a text if its content type says so, and bytes otherwise;
// 'body_text' and 'body_bytes' give the one that you want, whichever it is.

(
	std/arrays,
	binary = (Bytes) = std/bytes,
	(bound, if, not) = std/core,
	std/encoding,
	(catch, raise) = std/failures,
	(#Network) = std/host,
	(Json) = std/json,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	data = std/schema,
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
	send,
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
	bytes,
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
using System.Security.Authentication;
using System.Security.Cryptography.X509Certificates;
using System.Text;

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
            throw new global::I.Runtime.ProgramStoppedException("http: 'authority' holds no certificate in PEM.");
        var policy = new X509ChainPolicy
        {
            TrustMode = X509ChainTrustMode.CustomRootTrust,
            RevocationMode = X509RevocationMode.NoCheck,
        };
        policy.CustomTrustStore.AddRange(roots);
        handler.SslOptions.CertificateChainPolicy = policy;
    }
    return new HttpClient(handler);
})).Value;

// Sends a request, whose body is a text or bytes, and waits for the whole answer. A failure is 0 when no answer came,
// and 1 when the request cannot be sent at all. A cancelled task abandons the request.
public static R Exchange<R>(
    string authority,
    string method,
    string url,
    string[] names,
    string[] values,
    string text,
    global::I.Runtime.Bytes bytes,
    bool binary,
    Func<string, bool> textual,
    Func<long, string[], string[], string, R> answeredText,
    Func<long, string[], string[], global::I.Runtime.Bytes, R> answeredBytes,
    Func<long, string, R> failed)
{
    var cancellation = global::I.Runtime.Cancellation.Current;
    long status;
    string content = "";
    byte[] data = null;
    var headers = new List<(string Name, string Value)>();
    try
    {
        using var request = new HttpRequestMessage(new HttpMethod(method), url);
        var body = binary ? bytes.Memory : Encoding.UTF8.GetBytes(text);
        if (binary || body.Length > 0 || method is "POST" or "PUT" or "PATCH")
            request.Content = new ReadOnlyMemoryContent(body);
        for (var i = 0; i < names.Length; i++)
            if (!request.Headers.TryAddWithoutValidation(names[i], values[i]))
                request.Content?.Headers.TryAddWithoutValidation(names[i], values[i]);
        if (request.Content is { Headers.ContentType: null } untyped && body.Length > 0)
            untyped.Headers.TryAddWithoutValidation(
                "Content-Type", binary ? "application/octet-stream" : "text/plain; charset=utf-8");
        using var response = Client(authority).SendAsync(request, cancellation).GetAwaiter().GetResult();
        status = (long)response.StatusCode;
        var received = response.Content.ReadAsByteArrayAsync(cancellation).GetAwaiter().GetResult();
        if (received.Length == 0 || textual(response.Content.Headers.ContentType?.ToString() ?? ""))
            content = response.Content.ReadAsStringAsync(cancellation).GetAwaiter().GetResult();
        else
            data = received;
        foreach (var header in response.Headers.Concat(response.Content.Headers))
            foreach (var value in header.Value)
                headers.Add((header.Key, value));
    }
    catch (Exception e) when (e is UriFormatException or InvalidOperationException or NotSupportedException
        or ArgumentException or FormatException)
    {
        return failed(1, e.Message);
    }
    catch (OperationCanceledException) when (!cancellation.IsCancellationRequested)
    {
        return failed(0, "The request took too long.");
    }
    catch (HttpRequestException e) when (e.InnerException is AuthenticationException cause)
    {
        return failed(0, cause.Message);
    }
    catch (Exception e) when (e is HttpRequestException or IOException)
    {
        return failed(0, e.Message);
    }
    var answeredNames = headers.Select(h => h.Name).ToArray();
    var answeredValues = headers.Select(h => h.Value).ToArray();
    return data == null
        ? answeredText(status, answeredNames, answeredValues, content)
        : answeredBytes(status, answeredNames, answeredValues, global::I.Runtime.Bytes.Own(data));
}

--- i

// What a message carries: a text, or bytes.
Body = String | Bytes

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

#Http = (send = (#Request) <- (#Fail[HttpError]) -> #Response)

send = (message : #Request) <- (http : #Http) -> #Response { http.send(message) }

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

bytes_of =
	  (text : String) -> Bytes { encoding.to_utf8(text) }
	& (data : Bytes) -> Bytes { data }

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

// ---- Tests ----

// Runs 'body' with a client that sends requests over the network. It follows redirects, decompresses responses, and
// uses its connections again. A request that gets no answer within 100 seconds is unreachable.
//
// 'authority' holds certificates in PEM, such as that of a private certificate authority. If it is given, the client
// trusts those in place of the authorities of the system.
online = [A, N](body : () <- (..N, #Http) -> A, authority : String = "") <- (network : #Network) -> A {
	body() <- (#Http(send = (message : #Request) <- (fail : #Fail[HttpError]) -> #Response {
		names = arrays.map(message.headers, (header : (String, String)) -> String { header.0 })
		values = arrays.map(message.headers, (header : (String, String)) -> String { header.1 })
		answered = (status : Int, found : Array[String], given : Array[String], content : Body) -> #Response {
			#Response(status = status, headers = arrays.zip(found, given), body = content)
		}
		sent = (text : String, data : Bytes, raw : Bool) -> #Response {
			exchange(
				authority,
				message.method,
				message.url,
				names,
				values,
				text,
				data,
				raw,
				(kind : String) -> Bool { is_textual(kind) },
				(status : Int, found : Array[String], given : Array[String], content : String) -> #Response {
					answered(status, found, given, content)
				},
				(status : Int, found : Array[String], given : Array[String], content : Bytes) -> #Response {
					answered(status, found, given, content)
				},
				(kind : Int, reason : String) -> #Response {
					kind
					|> (0) { fail.raise(#Unreachable(url = message.url, message = reason)) }
					 & (_) { fail.raise(#InvalidUrl(url = message.url)) }
				},
			)
		}
		message.body
		|> (text : String) { sent(text, binary.empty(), #False()) }
		 & (data : Bytes) { sent("", data, #True()) }
	}))
}

// Runs 'body' with a client whose requests 'handler' answers, without a network.
fixed = [A, N, M](handler : Handler[(..N)], body : () <- (..M, #Http) -> A) -> A {
	// The requests come from 'body', and the services of the handler from here.
	answer = bound((message : #Request) -> #Response {
		catch(() { handler(message) }) |> (#Ok(response)) { response } & (#Error(response)) { response }
	})
	body() <- (#Http(send = answer))
}
