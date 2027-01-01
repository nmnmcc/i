// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// HTTP: requests, responses, and the client. A function that sends a request needs '#Http', which 'live' provides
// with the network and 'fixed' with a function, such as the one that a server runs.
//
//     http.live(() {
//         page = http.get("https://example.com/")
//         names = http.fetch("https://example.com/names", schemas.array(schemas.string))
//         print(show((page.status, names)))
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
// encoding that the client does not know, and bytes otherwise. A server receives the body of a request in parts, and so does
// 'receive' that of a response. 'body_text' and 'body_bytes' give the whole body, whichever it is, and 'each_chunk',
// 'each_line', and 'each_event' take it as it comes, without keeping it.
//
// A body in parts is made by a function that passes each part to its argument, and returns after the last one:
//
//     video = (_ : #Request) <- (files : #Files) -> #Response {
//         http.stream((write) { or_panic(() { files.read_chunks("video.mp4", write) }) }, media_type = "video/mp4")
//     }
//     progress = http.events((send) {
//         send("started")
//         send("done")
//     })
//
// A WebSocket is a connection over which both sides send messages at any time. A server answers with one, after it has
// seen the request, and a client connects to it:
//
//     echo = (_ : #Request) -> #Response {
//         http.websocket((socket) { http.each_message(socket, socket.send) })
//     }
//     http.connect("http://localhost:8080", (socket) { socket.send("hello") })
//
// Both versions of HTTP work, and which one it is makes no difference to a program: the client uses HTTP/2 if a server
// that speaks HTTPS offers it, and otherwise HTTP/1.1. Without HTTPS nothing is offered, so the scheme 'h2c' stands for
// a server that is known to speak HTTP/2, as in "h2c://localhost:8080". Only there can a server send trailers, the
// headers that come after a body, which the function that makes a body in parts returns:
//
//     http.stream((write) {
//         write(data)
//         arrays.of(("Digest", encoding.to_hex(hashes.sha256(data))))
//     })
//
// The values of headers are UTF-8. What no header can hold, such as a line break, is never sent, because the receiver
// would read another header there: a request with it fails as '#InvalidRequest', and a server answers with the status
// 500 in place of a response with it.
//
// A browser lets any page connect, with the cookies of the server, so a server that trusts them looks at the header
// 'Origin' before it answers with a WebSocket.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	std/concurrency/queues,
	(ensure) = std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(bound, if, not, show) = std/core,
	binary = (Bytes) = std/data/bytes,
	std/data/encoding,
	json_data = (Json) = std/data/json,
	std/data/math,
	std/data/regex,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#Network) = std/host,
	std/http/tracing,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	std/system/time/time,
)

(
	Body,
	#Stream(..),
	#Request(..),
	#Response(..),
	#Upgrade(..),
	Message,
	#Socket(..),
	#Unreachable(..),
	#InvalidUrl(..),
	#InvalidRequest(..),
	#UnexpectedStatus(..),
	HttpError,
	Handler,
	#Http(..),
	#Event(..),
	map_request,
	authorized,
	request,
	get,
	post,
	put,
	patch,
	delete,
	fetch,
	body_text,
	body_bytes,
	each_chunk,
	each_line,
	each_event,
	parts,
	arriving,
	is_textual,
	header,
	header_values,
	media_type,
	preferred,
	with_header,
	cookies,
	cookie,
	with_cookie,
	without_cookie,
	cors,
	with_query,
	path,
	segments,
	query,
	queries,
	form_value,
	form_values,
	is_success,
	expect_success,
	text,
	html,
	json,
	bytes,
	stream,
	event,
	events,
	empty,
	redirect,
	verified,
	websocket,
	connect,
	each_message,
	from_websocket,
	live,
	fixed,
)

// Body is what a message carries: a text, bytes, or a body in parts.
Body = String | Bytes | #Stream

// A #Stream is a body in parts, which 'parts' makes.
#Stream = (
	// chunks passes each part to its argument, in order, and returns after the last one with the trailers: headers that
	// come after the body, because they were not known before.
	chunks = ((Bytes) -> ()) -> Array[(String, String)],
	// whole returns all parts in one.
	whole = () -> Bytes,
)

// A #Request is what a client sends and a server answers. 'url' is the whole address for a client, such as
// "https://example.com/users?page=2". Its scheme can be 'h2c' for a server that speaks HTTP/2 without HTTPS. A header
// can occur more than once.
#Request = (
	method  = String,
	url     = String,
	headers = Array[(String, String)],
	body    = Body,
)

// A #Response is the answer to a request. Its body can also turn the connection into a WebSocket, which 'websocket'
// says.
#Response = (status = Int, headers = Array[(String, String)], body = Body | #Upgrade)

// An #Upgrade is the body of a response that turns the connection into a WebSocket, over which 'serve' talks.
#Upgrade = (serve = (#Socket) -> ())

// Message is what a WebSocket sends and receives: a text or bytes.
Message = String | Bytes

// A #Socket is a WebSocket. Returning from the function that received it closes the connection. 'is_open' lets a
// function that only sends know when to stop:
//
//     tick = (socket : http.#Socket, count : Int) {
//         @if(socket.is_open(), {
//             socket.send(show(count))
//             time.sleep(time.seconds(1))
//             tick(socket, count + 1)
//         }, ())
//     }
#Socket = (
	// send sends a message, which is lost if the connection has closed.
	send = (Message) -> (),
	// receive waits for the next message, and returns '#None' when the connection has closed.
	receive = () -> Option[Message],
	// is_open reports whether a message can still be sent.
	is_open = () -> Bool,
	// close closes the connection. It can say why: with 'status', which is 1000 where nothing went wrong and from 4000
	// to 4999 for reasons of your own, and with 'reason', of which the first 123 bytes arrive. A status that no side
	// can send, which is one outside 1000 to 1003, 1007 to 1014, and 3000 to 4999, is a mistake and panics.
	close = (status : Int = _, reason : String = _) -> (),
	// closed returns the status and the reason of the other side, if it has closed the connection.
	closed = () -> Option[(Int, String)],
)

// #Unreachable says that no answer came: the name is not known, the connection was refused, or it was lost.
#Unreachable = (url = String, message = String)

// #InvalidUrl says that no request can be sent to the address.
#InvalidUrl = (url = String)

// #InvalidRequest says that the method, or a header, is not one that a request can have, so nothing has been sent.
#InvalidRequest = (message = String)

// #UnexpectedStatus says that the status of an answer is not a success.
#UnexpectedStatus = (status = Int, body = String)

// HttpError is what sending a request can raise.
HttpError = #Unreachable | #InvalidUrl | #InvalidRequest

// Handler is what answers requests: a server, or a test in place of one. Raising a response answers with it at once,
// from any depth of calls.
Handler = [N](#Request) <- (..N, #Fail[#Response]) -> #Response

// #Http sends requests. 'live' and 'fixed' provide it.
#Http = (
	// send sends a request and waits for the whole response.
	send = (#Request) <- (#Fail[HttpError]) -> #Response,
	// receive sends a request and passes the response to a function as soon as it starts to arrive, such as a large
	// file or a stream of events. The body can be read only inside the function, whose result is that of the call.
	receive = [A, N](#Request, (#Response) <- (..N) -> A) <- (..N, #Fail[HttpError]) -> A,
	// connect asks for a WebSocket with a request and passes it to a function. The connection closes when the function
	// returns.
	connect = [A, N](#Request, (#Socket) <- (..N) -> A) <- (..N, #Fail[HttpError]) -> A,
)

Headers = Array[(String, String)]
Payload = String | Bytes | { ((Bytes) -> ()) -> Headers }
Reader = ((Bytes) -> ()) -> String

to_location : (String) -> String = @extern("i_p_http_location", pure = #True())
truncated : (String) -> String = @extern("i_p_ws_truncated", pure = #True())

read_lines : (source : ((Bytes) -> ()) -> (), accepts_bare_returns : Bool, action : (String) -> ()) -> () =
	@extern("i_p_http_lines", pure = #True())

decoded_text : (Bytes, String) -> Bytes | String = @extern("i_p_http_text", pure = #True())
client_of : (String) -> Any = @extern("i_p_http_client", pure = #True())

exchange : [A, N](Any, String, String, Headers, Payload, (String) -> Never, (Int, Headers, Reader, () -> Headers) <- (..N) -> A) <- (..N, #Network) -> A =
	@extern("i_p_http_request", pure = #True())

dial : [A](Any, String, Headers, (String) -> Never, (Any) -> A) <- (#Network) -> A =
	@extern("i_p_http_dial", pure = #True())

wrap : (Any, Int) -> ((Message) -> (), () -> Array[Message], () -> Bool, (Int, String) -> (), () -> Array[(Int, String)]) =
	@extern("i_p_http_wrap", pure = #True())

// A token is made up of visible ASCII characters other than the HTTP separators.
token = (value : String) -> Bool {
	value != "" && not(regex.is_match(value, "[^!#$%&'*+.^_|~0-9A-Za-z\u{60}-]"))
}

flaw_of_method = (method : String) -> String {
	@if(token(method), "", "'" <> method <> "' is not a method.")
}

// A header value can be a secret. A diagnostic only says which header.
flaw_of_headers = (headers : Headers) -> String {
	arrays.find(headers, ((name, _)) { not(token(name)) })
	|> (#Some((name, _))) { "'" <> name <> "' is not the name of a header." }
	 & (#None()) {
		arrays.find(headers, ((_, value)) { regex.is_match(value, "[^\\t\\P{Cc}]") })
		|> (#Some((name, _))) { "The value of the header '" <> name <> "' has a line break or another control character." }
		 & (#None()) { "" }
	 }
}

// Server-sent events can span several lines. Only the id survives an empty line.
read_events = (source : ((Bytes) -> ()) -> (), action : (String, String, String) -> ()) -> () {
	Fields = (data = Option[String], name = String, id = String, first = Bool)
	empty : Fields = (data = #None(), name = "", id = "", first = #True())
	states.cell(empty, (get, put, _) {
		read_lines(source, #True(), (raw : String) {
			seen = get()
			line = @if(seen.first && strings.starts_with(raw, "\u{feff}"), strings.skip(raw, 1), raw)
			fields = (..seen, first = #False())
			@if(line == "", {
				put((..empty, first = #False(), id = fields.id))
				options.each(fields.data, (data) { action(data, @if(fields.name == "", "message", fields.name), fields.id) })
			}, {
				at = strings.index_of(line, ":") |> options.default_value(strings.length(line))
				value = strings.skip(line, at + 1)
				text = @if(strings.starts_with(value, " "), strings.skip(value, 1), value)
				strings.take(line, at)
				|> ("data") {
					more = fields.data |> (#Some(before)) { before <> "\n" <> text } & (#None()) { text }
					put((..fields, data = #Some(more)))
				}
				 & ("event") { put((..fields, name = text)) }
				 & ("id" ? not(strings.contains(text, "\u{0}"))) { put((..fields, id = text)) }
				 & (_) { put(fields) }
			})
		})
	})
}

// ---- Sending requests ----

// map_request returns a client that sends every request of 'client' as 'change' returns it, such as with a header that
// authorizes it. 'change' runs with the services of this call:
//
//     signed = http.map_request(client, (request : #Request) { http.with_header(request, "Authorization", token) })
//     list() <- (signed)
map_request = [N](client : #Http, change : (#Request) <- (..N) -> #Request) -> #Http {
	changed = bound(change)
	#Http(
		send = (request : #Request) -> #Response { client.send(changed(request)) },
		receive = [A, N](request : #Request, action : (#Response) <- (..N) -> A) -> A {
			client.receive(changed(request), action)
		},
		connect = [A, N](request : #Request, talk : (#Socket) <- (..N) -> A) -> A {
			client.connect(changed(request), talk)
		},
	)
}

// authorized returns a client that sends 'token' with every request of 'client', as 'Authorization: Bearer <token>',
// which 'rpc.token' reads.
authorized = (client : #Http, token : String) -> #Http {
	map_request(client, (request : #Request) { with_header(request, "Authorization", "Bearer " <> token) })
}

// request returns a request with 'method', such as "GET", to send with 'send' or 'receive' of a client.
request = (
	method  : String,
	url     : String,
	body    : Body = "",
	headers : Array[(String, String)] = arrays.of(),
) -> #Request {
	#Request(method = method, url = url, headers = headers, body = body)
}

// get sends a GET request to 'url' and returns the response, whatever its status.
get = (url : String, headers : Array[(String, String)] = arrays.of()) <- (client : #Http) -> #Response {
	client.send(request("GET", url, headers = headers))
}

// post sends 'body' to 'url' with a POST request and returns the response, whatever its status.
post = (url : String, body : Body, headers : Array[(String, String)] = arrays.of()) <- (client : #Http) -> #Response {
	client.send(request("POST", url, body = body, headers = headers))
}

// put sends 'body' to 'url' with a PUT request and returns the response, whatever its status.
put = (url : String, body : Body, headers : Array[(String, String)] = arrays.of()) <- (client : #Http) -> #Response {
	client.send(request("PUT", url, body = body, headers = headers))
}

// patch sends 'body' to 'url' with a PATCH request and returns the response, whatever its status.
patch = (url : String, body : Body, headers : Array[(String, String)] = arrays.of()) <- (client : #Http) -> #Response {
	client.send(request("PATCH", url, body = body, headers = headers))
}

// delete sends a DELETE request to 'url' and returns the response, whatever its status.
delete = (url : String, headers : Array[(String, String)] = arrays.of()) <- (client : #Http) -> #Response {
	client.send(request("DELETE", url, headers = headers))
}

// fetch sends a GET request to 'url' and returns its JSON as 'schema' reads it. It raises '#UnexpectedStatus' for a
// status that is not a success, so that the body of an error is not read as data.
fetch = [A](url : String, schema : schemas.#Schema[A], headers : Array[(String, String)] = arrays.of()) -> A {
	response = expect_success(get(url, headers = headers))
	schemas.parse(schema, text_of(response.body))
}

// ---- Bodies ----

// body_text returns the body of a request or a response as a text. Bytes are read as UTF-8, and what is not UTF-8
// becomes U+FFFD. A response that turns the connection into a WebSocket has no text.
body_text = (message : #Request | #Response) -> String { text_of(message.body) }

// body_bytes returns the body of a request or a response as bytes. A text is its UTF-8. A response that turns the
// connection into a WebSocket has none.
body_bytes = (message : #Request | #Response) -> Bytes { bytes_of(message.body) }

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

// each_chunk calls 'action' with each part of the body of a request or a response as it comes. A text or bytes are one
// part, and empty ones none. A body that arrives is kept only when it is taken whole: taken in parts, it can be taken
// once, and to take it again is a mistake.
each_chunk = [N](message : #Request | #Response, action : (Bytes) <- (..N) -> ()) -> () {
	each_chunk_of(message.body, action)
}

// each_line calls 'action' with each line of a body of UTF-8 as soon as the line is complete, without its end, "\n" or
// "\r\n".
each_line = [N](message : #Request | #Response, action : (String) <- (..N) -> ()) -> () {
	read_lines(
		(emit : (Bytes) -> ()) { each_chunk_of(message.body, emit) },
		accepts_bare_returns = #False(),
		bound(action),
	)
}

// each_event calls 'action' with each event of a stream of server-sent events, as soon as it has arrived.
each_event = [N](message : #Request | #Response, action : (#Event) <- (..N) -> ()) -> () {
	held = bound(action)
	read_events((emit : (Bytes) -> ()) { each_chunk_of(message.body, emit) }, (data : String, name : String, id : String) {
		held(#Event(data = data, name = name, id = id))
	})
}

// each_chunk_of calls 'action' with each part of a body.
each_chunk_of = [N](body : Body | #Upgrade, action : (Bytes) <- (..N) -> ()) -> () {
	body
	|> (stream : #Stream) {
		_ = stream.chunks(bound(action))
		()
	}
	 & (whole : String | Bytes | #Upgrade) {
		data = bytes_of(whole)
		@if(binary.is_empty(data), (), action(data))
	 }
}

// parts returns a body that 'producer' writes in parts, which are sent or read one at a time. 'producer' runs each time
// the body is sent or read, with the services of this call. If it returns headers, they are the trailers of the body,
// which only a server can send, and only with HTTP/2. A client that would get them with HTTP/1.1 is disconnected
// instead, so that it does not take the response for complete. A trailer that no header can be is a mistake and panics.
parts = [N](producer : ((String | Bytes) -> ()) <- (..N) -> () | Array[(String, String)]) -> #Stream {
	held = bound(producer)
	from_chunks((emit : (Bytes) -> ()) -> Array[(String, String)] {
		held((part : String | Bytes) { emit(bytes_of(part)) })
		|> (()) { arrays.of() }
		 & (trailers : Array[(String, String)]) {
			flaw = flaw_of_headers(trailers)
			@if(flaw == "", trailers, panic("http.parts: " <> flaw))
		 }
	})
}

// from_chunks returns the body whose parts 'chunks' gives.
from_chunks = (chunks : ((Bytes) -> ()) -> Array[(String, String)]) -> #Stream {
	whole = () -> Bytes {
		binary.concat(coroutines.collect((yield : (Bytes) -> ()) {
			_ = chunks(yield)
			()
		}))
	}
	#Stream(chunks = chunks, whole = whole)
}

// arriving returns a body that reads its source on demand. The source returns
// an empty string on success. 'lost' and 'oversized' end an unsuccessful read.
arriving = (
	source    : Reader,
	body_size : Int,
	lost      : (String) -> (),
	oversized : () -> (),
	trailers  : () -> Headers,
) -> #Stream {
	stream = from_chunks((emit : (Bytes) -> ()) -> Headers {
		message = source(emit)
		@if(message == "", trailers(), {
			lost(message)
			panic("http.arriving: " <> message)
		})
	})
	once(stream, body_size, oversized).0
}

// ---- Headers ----

// is_textual reports whether a media type says that a body is text.
is_textual = (media_type : String) -> Bool {
	lower = strings.to_lower(media_type)
	essence = strings.index_of(lower, ";")
		|> (#Some(index)) { strings.trim(strings.take(lower, index)) }
		 & (#None()) { lower }
	strings.starts_with(essence, "text/")
		|| strings.contains(lower, "charset=")
		|| arrays.exists(
			arrays.of("json", "xml", "yaml", "javascript", "x-www-form-urlencoded"),
			(ending) { strings.ends_with(essence, ending) },
		)
}

// header returns the value of the first header with this name, in any capitals.
header = (message : #Request | #Response, name : String) -> Option[String] {
	lower = strings.to_lower(name)
	arrays.find(message.headers, ((key, _)) { strings.to_lower(key) == lower })
	|> options.map(((_, value)) { value })
}

// header_values returns the items of a header that is a list, such as 'Accept', in order. Such a header can occur
// several times.
header_values = (message : #Request | #Response, name : String) -> Array[String] {
	lower = strings.to_lower(name)
	arrays.filter(message.headers, ((key, _)) { strings.to_lower(key) == lower })
	|> arrays.flat_map(((_, value)) { strings.split(value, ",") })
	|> arrays.map(strings.trim)
}

// media_type returns the type of the body, in lower case and without parameters, such as "application/json", or
// '#None' if the message has no header 'Content-Type'.
media_type = (message : #Request | #Response) -> Option[String] {
	header(message, "Content-Type")
	|> options.map((content_type) { arrays.at(strings.split(content_type, ";"), 0) |> strings.trim |> strings.to_lower })
}

// preferred returns the one of 'media_types', such as "application/json", that the request would rather have as its
// answer, or '#None' if it wants none of them. The header 'Accept' says that, and of two that are as good, the earlier
// one is chosen.
preferred = (request : #Request, media_types : Array[String]) -> Option[String] {
	accepted = header_values(request, "Accept")
	ranges = @if(arrays.is_empty(accepted), arrays.of("*/*"), arrays.map(accepted, strings.to_lower))
	weighted = arrays.map(ranges, (range) {
		fields = arrays.map(strings.split(range, ";"), strings.trim)
		weight = arrays.find(fields, (field) { strings.starts_with(field, "q=") })
			|> options.flat_map((field) { strings.parse_float(strings.skip(field, 2)) })
			|> options.default_value(1.0)
		(arrays.at(fields, 0), weight)
	})
	// The range that says the most about a type counts.
	weight_of = (media_type : String) -> Float {
		matching = arrays.of(media_type, arrays.at(strings.split(media_type, "/"), 0) <> "/*", "*/*")
		arrays.choose(matching, (range) {
			arrays.find(weighted, ((other, _)) { other == range }) |> options.map(((_, weight)) { weight })
		})
		|> arrays.first
		|> options.default_value(0.0)
	}
	arrays.fold(media_types, (#None(), 0.0), (best : (Option[String], Float), media_type : String) {
		weight = weight_of(media_type)
		@if(weight > best.1, (#Some(media_type), weight), best)
	}).0
}

// with_header returns the message with a header in place of any that has its name, in any capitals.
with_header =
	  (message : #Request, name : String, value : String) -> #Request {
		#Request(..message, headers = replaced(message.headers, name, value))
	  }
	& (message : #Response, name : String, value : String) -> #Response {
		#Response(..message, headers = replaced(message.headers, name, value))
	}

// replaced returns the headers with 'value' as the only value of 'name'.
replaced = (headers : Array[(String, String)], name : String, value : String) -> Array[(String, String)] {
	lower = strings.to_lower(name)
	others = arrays.filter(headers, ((key, _)) { strings.to_lower(key) != lower })
	arrays.append(others, arrays.of((name, value)))
}

// ---- Cookies ----

// cookies returns the cookies that a request sends, as pairs of a name and a value, in order.
cookies = (request : #Request) -> Array[(String, String)] {
	items = arrays.filter(request.headers, ((key, _)) { strings.to_lower(key) == "cookie" })
		|> arrays.flat_map(((_, value)) { strings.split(value, ";") })
	arrays.choose(items, (item) -> Option[(String, String)] {
		strings.index_of(item, "=")
		|> (#Some(index)) {
			(name, value) = (strings.trim(strings.take(item, index)), strings.trim(strings.skip(item, index + 1)))
			@if(name == "", #None(), #Some((name, decoded_cookie(value))))
		}
		 & (#None()) { #None() }
	})
}

// cookie returns the value of the cookie with 'name' that a request sends, if it sends one.
cookie = (request : #Request, name : String) -> Option[String] {
	arrays.find(cookies(request), ((key, _)) { key == name }) |> options.map(((_, value)) { value })
}

// decoded_cookie returns the value of a cookie as it was before it was encoded. One that another program has set as it
// is stays so.
decoded_cookie = (value : String) -> String {
	is_quoted = strings.length(value) > 1 && strings.starts_with(value, "\"") && strings.ends_with(value, "\"")
	bare = @if(is_quoted, strings.slice(value, 1, strings.length(value) - 2), value)
	encoding.from_url(bare) |> options.default_value(bare)
}

// with_cookie returns the response with a cookie that the client keeps and sends back. By default it lasts until the
// browser is closed, is sent for every path of the host that set it, only over HTTPS, and only with requests of pages
// of that site, except when a user follows a link to it, and no script of a page can read it. 'max_age' says how long
// the browser keeps it. The value is percent-encoded, which 'cookie' undoes. A cookie that browsers would ignore or
// change, such as one whose name has a space, is a mistake and panics.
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
	#Response(..response, headers = arrays.append(response.headers, arrays.of(("Set-Cookie", line))))
}

// without_cookie returns the response that makes the client forget a cookie that it set with this path and domain.
without_cookie = (
	response : #Response,
	name     : String,
	path     : String = "/",
	domain   : String = "",
	secure   : Bool = #True(),
) -> #Response {
	at_once = #Some(time.#Duration(milliseconds = 0))
	with_cookie(response, name, "", path = path, domain = domain, max_age = at_once, secure = secure)
}

// check_cookie panics for a cookie that browsers would ignore, or whose meaning they would change.
check_cookie = (name : String, path : String, domain : String, secure : Bool, same_site : String) {
	reject = (flaw : String) { panic("http.with_cookie: a cookie '" <> name <> "' " <> flaw) }
	@if(regex.is_match(name, "^[!#$%&'*+.^_`|~0-9A-Za-z-]+$"), (), reject("has a name with a character that names cannot have."))
	@if(regex.is_match(path <> domain, "^[ -:<-~]*$"), (), reject("has a path or a domain with ';' or a control character."))
	@if(same_site != "None" || secure, (), reject("is sent with requests of other sites, so it must be 'secure'."))
	@if(
		strings.starts_with(name, "__Host-") && not(secure && path == "/" && domain == ""),
		reject("has the prefix '__Host-', so it must be 'secure', with the path '/' and no domain."),
		(),
	)
	@if(strings.starts_with(name, "__Secure-") && not(secure), reject("has the prefix '__Secure-', so it must be 'secure'."), ())
}

// ---- Cross-origin requests ----

// cors returns 'handler' so that pages of other sites can call it too (CORS). A browser asks a server before it sends a
// request that a page could not have made with a form, and gives a page the answer only if the server allows its site.
// 'origins' are those sites, such as "https://app.example.com", or "*" for every one. 'methods' and 'headers' are what
// their requests may use, where no 'headers' means those that they ask for, and 'exposed' are the headers of answers
// that the pages may read. 'allows_credentials' lets them send the cookies of their user, which cannot be allowed for
// every site, so with "*" it is a mistake and panics. 'max_age' is how long a browser remembers what was allowed.
cors = [N](
	handler            : Handler[(..N)],
	origins            : Array[String],
	methods            : Array[String] = arrays.of("GET", "HEAD", "PUT", "PATCH", "POST", "DELETE"),
	headers            : Array[String] = arrays.of(),
	exposed            : Array[String] = arrays.of(),
	allows_credentials : Bool = #False(),
	max_age            : Option[time.#Duration] = #None(),
) -> Handler[(..N)] {
	allows_every_site = arrays.contains(origins, "*")
	@if(allows_every_site && allows_credentials, panic("http.cors: credentials cannot be allowed for every site."), ())
	// What the answer says about the site of a request, and whether it depends on it.
	site_headers = (origin : Option[String]) -> Array[(String, String)] {
		origin
		|> (#Some(site) ? allows_every_site || arrays.contains(origins, site)) {
			arrays.concat(arrays.of(
				arrays.of(("Access-Control-Allow-Origin", @if(allows_every_site, "*", site))),
				@if(allows_credentials, arrays.of(("Access-Control-Allow-Credentials", "true")), arrays.of()),
			))
		}
		 & (_) { arrays.of() }
	}
	vary = @if(allows_every_site, arrays.of(), arrays.of(("Vary", "Origin")))
	preflight = (request : #Request, origin : String) -> #Response {
		granted = site_headers(#Some(origin))
		asked = header(request, "Access-Control-Request-Headers") |> options.default_value("")
		rules = @if(arrays.is_empty(granted), arrays.of(), {
			allowed_names = @if(arrays.is_empty(headers), asked, strings.join(headers, ", "))
			arrays.concat(arrays.of(
				granted,
				arrays.of(("Access-Control-Allow-Methods", strings.join(methods, ", "))),
				@if(allowed_names == "", arrays.of(), arrays.of(("Access-Control-Allow-Headers", allowed_names))),
				max_age
				|> (#Some(length)) { arrays.of(("Access-Control-Max-Age", show(length.milliseconds / 1000))) }
				 & (#None()) { arrays.of() },
				@if(arrays.is_empty(headers), arrays.of(("Vary", "Access-Control-Request-Headers")), arrays.of()),
			))
		})
		#Response(status = 204, headers = arrays.concat(arrays.of(rules, vary)), body = "")
	}
	(request : #Request) -> #Response {
		origin = header(request, "Origin")
		(request.method, origin, header(request, "Access-Control-Request-Method"))
		|> (("OPTIONS", #Some(site), #Some(_))) { preflight(request, site) }
		 & (_) {
			// A response that the handler raises answers as well, so it needs the same headers.
			response = catch(() { handler(request) }) |> (#Ok(answered)) { answered } & (#Error(raised : #Response)) { raised }
			granted = site_headers(origin)
			exposure = @if(
				arrays.is_empty(granted) || arrays.is_empty(exposed),
				arrays.of(),
				arrays.of(("Access-Control-Expose-Headers", strings.join(exposed, ", "))),
			)
			#Response(..response, headers = arrays.concat(arrays.of(response.headers, granted, exposure, vary)))
		 }
	}
}

// ---- Addresses and forms ----

// with_query returns 'url' with 'parameters' after those that it has, encoded.
with_query = (url : String, parameters : Array[(String, String)]) -> String {
	(address, _) = cut(url, "#")
	(_, existing) = cut(url, "?")
	separator = existing
		|> (#None()) { "?" }
		 & (#Some("")) { "" }
		 & (#Some(_)) { "&" }
	added = arrays.map(parameters, ((name, value)) { encoding.to_url(name) <> "=" <> encoding.to_url(value) })
		|> strings.join("&")
	@if(arrays.is_empty(parameters), url, address <> separator <> added <> strings.skip(url, strings.length(address)))
}

// path returns the path of the address of a request, without the host and without the query, such as "/users/7".
path = (request : #Request) -> String {
	(address, _) = cut(request.url, "?")
	(before, after) = cut(address, "://")
	after
	|> (#None()) { before }
	 & (#Some(rest)) {
		strings.index_of(rest, "/") |> (#Some(index)) { strings.skip(rest, index) } & (#None()) { "/" }
	 }
}

// cut returns the address in two at the first 'mark', if there is one, without the fragment after '#', which is only
// for the client.
cut = (url : String, mark : String) -> (String, Option[String]) {
	address = strings.index_of(url, "#") |> (#Some(index)) { strings.take(url, index) } & (#None()) { url }
	strings.index_of(address, mark)
	|> (#Some(index)) { (strings.take(address, index), #Some(strings.skip(address, index + strings.length(mark)))) }
	 & (#None()) { (address, #None()) }
}

// segments returns the parts of the path, decoded: "/users/7" is 'arrays.of("users", "7")'.
segments = (request : #Request) -> Array[String] {
	strings.split(path(request), "/")
	|> arrays.filter((segment) { segment != "" })
	|> arrays.map(decoded)
}

// query returns the first value of the parameter 'name' of the query, decoded, if there is one.
query = (request : #Request, name : String) -> Option[String] { arrays.get(queries(request, name), 0) }

// queries returns every value of the parameter 'name' of the query, decoded, in order.
queries = (request : #Request, name : String) -> Array[String] {
	(_, parameters) = cut(request.url, "?")
	parameters |> (#None()) { arrays.of() } & (#Some(encoded)) { field_values(encoded, name) }
}

// form_value returns the first value of the field 'name' of a form that a request sends as
// 'application/x-www-form-urlencoded', as a browser sends the one of a page.
form_value = (request : #Request, name : String) -> Option[String] { arrays.get(form_values(request, name), 0) }

// form_values returns every value of the field 'name' of such a form, in order. A request whose body is of another type
// has none.
form_values = (request : #Request, name : String) -> Array[String] {
	is_form = media_type(request) == #Some("application/x-www-form-urlencoded")
	@if(is_form, field_values(body_text(request), name), arrays.of())
}

// field_values returns the values of the field 'name' in 'encoded', such as "a=1&b=2".
field_values = (encoded : String, name : String) -> Array[String] {
	strings.split(encoded, "&")
	|> arrays.filter((pair) { decoded_form(key_of(pair)) == name })
	|> arrays.map((pair) { decoded_form(strings.skip(pair, strings.length(key_of(pair)) + 1)) })
}

key_of = (pair : String) -> String {
	strings.index_of(pair, "=") |> (#Some(index)) { strings.take(pair, index) } & (#None()) { pair }
}

// decoded returns 'part' without its percent-encoding, or as it is where that is not valid.
decoded = (part : String) -> String { encoding.from_url(part) |> options.default_value(part) }

// decoded_form returns 'part' decoded as in a query or a form, in which '+' stands for a space.
decoded_form = (part : String) -> String { decoded(strings.replace(part, "+", " ")) }

// ---- Responses ----

// is_success reports whether the status of a response is from 200 to 299.
is_success = (response : #Response) -> Bool { response.status >= 200 && response.status < 300 }

// expect_success returns the response if its status is a success, and otherwise raises '#UnexpectedStatus' with its
// body.
expect_success = (response : #Response) <- (_ : #Fail[#UnexpectedStatus]) -> #Response {
	@if(is_success(response), response, raise(#UnexpectedStatus(status = response.status, body = text_of(response.body))))
}

// typed_response returns a response with a body of 'media_type'.
typed_response = (status : Int, media_type : String, body : Body) -> #Response {
	#Response(status = status, headers = arrays.of(("Content-Type", media_type)), body = body)
}

// text returns a response with 'body' as plain text in UTF-8.
text = (body : String, status : Int = 200) -> #Response { typed_response(status, "text/plain; charset=utf-8", body) }

// html returns a response with 'body' as a page of HTML in UTF-8.
html = (body : String, status : Int = 200) -> #Response { typed_response(status, "text/html; charset=utf-8", body) }

// json returns a response with 'value' as JSON.
json = (value : Json, status : Int = 200) -> #Response {
	typed_response(status, "application/json; charset=utf-8", json_data.stringify(value))
}

// bytes returns a response with bytes, such as an image, of the media type 'media_type'.
bytes = (data : Bytes, media_type : String = "application/octet-stream", status : Int = 200) -> #Response {
	typed_response(status, media_type, data)
}

// stream returns a response whose body 'producer' writes in parts, each of which is sent at once. It suits what is
// large, or what is not known yet. 'producer' runs after the handler has returned, with the services of the handler. It
// can return trailers, as with 'parts'.
stream = [N](
	producer   : ((String | Bytes) -> ()) <- (..N) -> () | Array[(String, String)],
	media_type : String = "application/octet-stream",
	status     : Int = 200,
) -> #Response {
	typed_response(status, media_type, parts(producer))
}

// An #Event is an event of a stream of server-sent events. 'name' is what a browser listens for, and 'id' is where it
// asks to continue after it was disconnected. Both are one line. 'data' can have several, whose ends all arrive as
// "\n".
#Event = (data = String, name = String, id = String)

// event returns an event, for 'events' to send.
event = (data : String, name : String = "message", id : String = "") -> #Event {
	#Event(data = data, name = name, id = id)
}

// events returns a response that sends events as 'producer' writes them. A text is an event with the name "message".
// Its headers say that what is between the server and the client keeps nothing back. A name or an id of more than one
// line is a mistake and panics.
events = [N](producer : ((String | #Event) -> ()) <- (..N) -> (), status : Int = 200) -> #Response {
	held = bound(producer)
	stream(
		(write : (String | Bytes) -> ()) { held((part : String | #Event) { write(to_event_lines(part)) }) },
		media_type = "text/event-stream",
		status     = status,
	)
	|> with_header("Cache-Control", "no-cache")
	|> with_header("X-Accel-Buffering", "no")
}

// to_event_lines returns an event as the lines of a stream of events, with an empty line after it.
to_event_lines =
	  (data : String) -> String { to_event_lines(event(data)) }
	& (#Event(data, name, id)) -> String {
		named = @if(name == "message", "", "event: " <> single_line(name) <> "\n")
		marked = @if(id == "", "", "id: " <> single_line(id) <> "\n")
		unified = strings.replace(strings.replace(data, "\r\n", "\n"), "\r", "\n")
		lines = arrays.map(strings.split(unified, "\n"), (line) { "data: " <> line <> "\n" })
		named <> marked <> strings.join(lines, "") <> "\n"
	}

// single_line returns 'line', which must be one line: what comes after a line break would be read as another field.
single_line = (line : String) -> String {
	@if(
		strings.contains(line, "\n") || strings.contains(line, "\r"),
		panic("http.events: the name and the id of an event cannot have a line break."),
		line,
	)
}

// empty returns a response without a body.
empty = (status : Int = 204) -> #Response { #Response(status = status, headers = arrays.of(), body = "") }

// redirect returns a response that sends the client to 'address', in which what is not ASCII is percent-encoded.
redirect = (address : String, status : Int = 302) -> #Response {
	#Response(status = status, headers = arrays.of(("Location", to_location(address))), body = "")
}

// verified returns the response, if it can be sent. A server looks at each one, and 'fixed' as well, so that a test
// finds the mistake. It panics for a status that no response has, which is one outside 200 to 599 or, for an upgrade,
// other than 101, and for headers that cannot be sent.
verified = (response : #Response) -> #Response {
	valid = response.body
		|> (_ : #Upgrade) { response.status == 101 }
		 & (_) { response.status >= 200 && response.status < 600 }
	flaw = @if(valid, flaw_of_headers(response.headers), show(response.status) <> " is not the status of a response.")
	@if(flaw == "", response, panic("http.verified: " <> flaw))
}

// ---- WebSockets ----

// Side is one of the two ends of a connection.
Side = "server" | "client"

// Closing is which side has closed a connection, and what it said.
Closing = (closed_by = Side, status = Int, reason = String)

// websocket returns a response that turns the connection into a WebSocket and runs 'serve' with it, with the services
// of the handler. The connection closes when 'serve' returns. The headers of the request have been seen by then, so the
// handler can refuse with another response first. A request that does not ask for a WebSocket gets the status 426.
// 'protocol' is what the messages mean, if the request lists what it knows in the header 'Sec-WebSocket-Protocol': the
// one of them that this side has chosen. A browser accepts no other answer.
websocket = [N](serve : (#Socket) <- (..N) -> (), protocol : String = "") -> #Response {
	held = bound(serve)
	headers = @if(protocol == "", arrays.of(), arrays.of(("Sec-WebSocket-Protocol", protocol)))
	#Response(status = 101, headers = headers, body = #Upgrade(serve = held))
}

// connect returns the result of 'talk', which it runs with a WebSocket to 'url'. The connection closes when 'talk'
// returns. 'headers' go with the request that asks for the connection. It raises '#Unreachable' also where the server
// does not answer with a WebSocket.
connect = [A, N](
	url     : String,
	talk    : (#Socket) <- (..N) -> A,
	headers : Array[(String, String)] = arrays.of(),
) <- (client : #Http) -> A {
	client.connect(request("GET", url, headers = headers), talk)
}

// each_message calls 'action' with each message until the connection closes.
each_message = [N](socket : #Socket, action : (Message) <- (..N) -> ()) -> () {
	socket.receive()
	|> (#Some(message)) {
		action(message)
		each_message(socket, action)
	}
	 & (#None()) { () }
}

// from_websocket returns the native WebSocket as one of i. A message of more than 'message_size' bytes closes the
// connection.
from_websocket = (socket : Any, message_size : Int) -> #Socket {
	(send, receive, is_open, close, closed) = wrap(socket, message_size)
	#Socket(
		send    = send,
		receive = () { arrays.first(receive()) },
		is_open = is_open,
		close   = (status : Int = 1000, reason : String = "") { close(closing_status(status), truncated(reason)) },
		closed  = () { arrays.first(closed()) },
	)
}

// meet returns the result of 'talk', which it runs at the same time as 'serve', over a connection in memory. Closing
// either side closes the connection, as it does over a network; a side that returns, or fails, closes it too.
meet = [A, N](serve : (#Socket) -> (), talk : (#Socket) <- (..N) -> A) -> A {
	talking = bound(talk)
	up = queues.unbounded[Message]()
	down = queues.unbounded[Message]()
	initial : Option[Closing] = #None()
	states.cell(initial, (read, _, update) {
		// 'update' lets one caller at a time in, so nothing is offered to a queue that another is closing.
		sender = (queue : queues.#Queue[Message]) -> (Message) -> () {
			(message : Message) {
				_ = update((closing) {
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
		end_of = (own : Side, outbound : queues.#Queue[Message], inbound : queues.#Queue[Message]) -> #Socket {
			#Socket(
				send    = sender(outbound),
				receive = inbound.take,
				is_open = () -> Bool { read() == #None() },
				close = (status : Int = 1000, reason : String = "") {
					shut((closed_by = own, status = closing_status(status), reason = truncated(reason)))
					// What arrived before the side that closes received it is not wanted.
					_ = queues.drain(inbound)
					()
				},
				closed = () -> Option[(Int, String)] {
					read()
					|> (#Some(closing) ? closing.closed_by != own) { #Some((closing.status, closing.reason)) }
					 & (_) { #None() }
				},
			)
		}
		leave = (own : Side) { shut((closed_by = own, status = 1000, reason = "")) }
		scopes.run(() {
			serving = tasks.start(() { ensure(() { serve(end_of("server", down, up)) }, () { leave("server") }) })
			// A client that has gone, for whatever reason, does not cancel what the server has left to do.
			scopes.defer(() {
				_ = serving.await()
				()
			})
			ensure(() { talking(end_of("client", up, down)) }, () { leave("client") })
		})
	})
}

// closing_status returns 'status', with which a side closes a connection. The other statuses mean that there was none,
// or are not given out.
closing_status = (status : Int) -> Int {
	is_known = status >= 1000 && status <= 1003 || status >= 1007 && status <= 1014 || status >= 3000 && status <= 4999
	@if(is_known, status, panic("http.close: a connection cannot be closed with the status " <> show(status) <> "."))
}

// ---- Clients ----

// sendable returns the request as it can be sent, and raises '#InvalidRequest' if it cannot be.
sendable = (request : #Request) <- (_ : #Fail[HttpError]) -> #Request {
	flaw = flaw_of_method(request.method)
		|> ("") { flaw_of_headers(request.headers) }
		 & (invalid) { invalid }
	@if(flaw == "", with_body(request, without_trailers(request.body)), raise(#InvalidRequest(message = flaw)))
}

// without_trailers returns the body as the client can send it, which is without trailers. A body with them is a
// mistake and panics.
without_trailers =
	  (stream : #Stream) -> Body {
		from_chunks((emit : (Bytes) -> ()) -> Array[(String, String)] {
			trailers = stream.chunks(emit)
			@if(arrays.is_empty(trailers), trailers, panic("http.request: a request cannot have trailers."))
		})
	  }
	& (whole : String | Bytes) -> Body { whole }

// live runs 'body' with a client that sends requests over the network. It follows redirects, decompresses responses,
// and uses its connections again. A request that gets no answer within 100 seconds of being sent is unreachable.
//
// 'authority' holds certificates in PEM, such as that of a private certificate authority. If it is given, the client
// trusts those in place of the authorities of the system. A text that holds no certificate is a mistake and panics.
live = [A, N](body : () <- (..N, #Http) -> A, authority : String = "") <- (network : #Network) -> A {
	client = client_of(authority)
	receive = [B, M](request : #Request, action : (#Response) <- (..M) -> B) <- (fail : #Fail[HttpError]) -> B {
		sent = sendable(request)
		lost = (message : String) -> Never {
			@if(message == "", fail.raise(#InvalidUrl(url = sent.url)), fail.raise(#Unreachable(url = sent.url, message = message)))
		}
		use = (status : Int, headers : Headers, source : Reader, trailers : () -> Headers) -> B {
			content = arriving(source, math.max_int, lost, () { panic("http.receive: the body is too large.") }, trailers)
			action(#Response(status = status, headers = headers, body = content))
		}
		tracing.request(sent.method, #None(), (context : String) {
			headers = @if(context == "", sent.headers, replaced(sent.headers, "traceparent", context))
			exchange(client, sent.method, sent.url, headers, payload_of(sent.body), lost, use) <- (network)
		})
	}
	body() <- (#Http(
		send    = (request : #Request) -> #Response { receive(request, collected) },
		receive = receive,
		connect = [B, M](request : #Request, talk : (#Socket) <- (..M) -> B) <- (fail : #Fail[HttpError]) -> B {
			sent = sendable(request)
			lost = (message : String) -> Never {
				@if(message == "", fail.raise(#InvalidUrl(url = sent.url)), fail.raise(#Unreachable(url = sent.url, message = message)))
			}
			use = (raw : Any) -> B {
				socket = from_websocket(raw, math.max_int)
				ensure(() { talk(socket) }, () { socket.close() })
			}
			dial(client, sent.url, sent.headers, lost, bound(use)) <- (network)
		},
	))
}

// payload_of returns what the client sends for a body.
payload_of = (stream : #Stream) { stream.chunks } & (whole : String | Bytes) { whole }

// fixed runs 'body' with a client whose requests 'handler' answers, without a network. What each side receives is what
// it would over a network: the handler gets a body in parts, 'send' gives a text or bytes, and the answer to a request
// with the method HEAD has no body. A body in parts can be read in parts once, and 'receive' gives a response whose
// body is gone when its function has returned.
fixed = [A, N, M](handler : Handler[(..N)], body : () <- (..M, #Http) -> A) -> A {
	// The requests come from 'body', and the services of the handler from here.
	answer = bound((arrived : #Request) -> #Response {
		response = catch(() { handler(arrived) })
			|> (#Ok(answered)) { verified(answered) }
			 & (#Error(raised)) { verified(raised) }
		is_bodiless = arrived.method == "HEAD" || response.status == 204 || response.status == 304
		received(@if(is_bodiless, with_body(response, ""), response))
	})
	// 'sendable' runs in the operations, so that a request that cannot be sent fails where it is sent, as with 'live',
	// and not where 'fixed' was called.
	body() <- (#Http(
		send = (request : #Request) -> #Response { while_answering(answer, sendable(request), collected) },
		receive = [A, N](request : #Request, action : (#Response) <- (..N) -> A) -> A {
			while_answering(answer, sendable(request), (response) {
				response.body
				|> (_ : #Upgrade) { action(upgrade_required()) }
				 & (content : Body) { lend(to_parts(content), (parts) { action(with_body(response, parts)) }) }
			})
		},
		connect = [A, N](request : #Request, talk : (#Socket) <- (..N) -> A) <- (_ : #Fail[HttpError]) -> A {
			while_answering(answer, sendable(request), (response) {
				response.body
				|> (upgrade : #Upgrade) { meet(upgrade.serve, talk) }
				 & (_ : Body) {
					raise(#Unreachable(url = request.url, message = "The server does not answer with a WebSocket."))
				 }
			})
		},
	))
}

// while_answering returns what 'use' makes of the response that 'answer' gives to 'sent', whose body is there for as
// long, as a server holds a request while it answers it.
while_answering = [A, N](answer : (#Request) -> #Response, sent : #Request, use : (#Response) <- (..N) -> A) -> A {
	arrived = received(with_body(sent, to_parts(sent.body)))
	lend(arrived.body, (parts) { use(answer(with_body(arrived, parts))) })
}

// What has become of a body that 'lend' passes on: what is kept of it once it has been read whole, with its trailers,
// whether it has been read in parts, and whether it is gone.
Arrival = (kept = Option[(data = Bytes, trailers = Array[(String, String)])], is_taken = Bool, is_gone = Bool)

// lend returns what 'use' makes of a body as it arrives over a network, which 'fixed' stands in for: a body in parts
// can be read in parts once, or whole any number of times, and once 'use' has returned it is gone, unless it was read
// whole.
lend = [A, N](body : Body, use : (Body) <- (..N) -> A) -> A {
	body
	|> (whole : String | Bytes) { use(whole) }
	 & (stream : #Stream) {
		(parts, close) = once(stream, math.max_int, () { panic("http.fixed: the body is too large.") })
		ensure(() { use(parts) }, close)
	 }
}

// A network and an in-memory exchange share the same rules for taking a body.
once = (stream : #Stream, limit : Int, oversized : () -> ()) -> (#Stream, () -> ()) {
	unread : Arrival = (kept = #None(), is_taken = #False(), is_gone = #False())
	states.cell(unread, (_, _, update) {
		// Takes the body off the connection, which fails once it has been taken or is gone.
		take = (arrival : Arrival) -> Arrival {
			@if(arrival.is_taken, panic("http.each_chunk: the body has been read in parts already."), ())
			@if(arrival.is_gone, panic("http.arriving: the body is gone, because its connection has been closed."), ())
			(..arrival, is_taken = #True())
		}
		chunks = (emit : (Bytes) -> ()) -> Array[(String, String)] {
			arrival = update((before) { @if(options.is_some(before.kept), before, take(before)) })
			arrival.kept
			|> (#Some((data, trailers))) {
				@if(binary.is_empty(data), (), emit(data))
				trailers
			}
			 & (#None()) { stream.chunks(emit) }
		}
		whole = () -> Bytes {
			// The body is held while it is read, so that the tasks that share it wait for it, as with a server.
			arrival = update((before) {
				@if(options.is_some(before.kept), before, {
					taken = take(before)
					parts = queues.unbounded[Bytes]()
					trailers = states.cell(0, (read, put, _) {
						stream.chunks((chunk : Bytes) {
							length = read() + binary.length(chunk)
							@if(length > limit, oversized(), ())
							put(length)
							parts.offer(chunk)
						})
					})
					parts.close()
					(..taken, kept = #Some((data = binary.concat(queues.drain(parts)), trailers = trailers)))
				})
			})
			// The update has kept the body, so there is one.
			options.or_panic(arrival.kept).data
		}
		close = () {
			_ = update((arrival) { (..arrival, is_gone = #True()) })
			()
		}
		(#Stream(chunks = chunks, whole = whole), close)
	})
}

// upgrade_required returns what a server says to a request for a WebSocket that does not ask for one.
upgrade_required = () -> #Response { text("Upgrade Required", status = 426) }

// received returns a message as it arrives: a network loses the spaces around the value of a header.
received =
	  (message : #Request) -> #Request { #Request(..message, headers = arrays.map(message.headers, trimmed)) }
	& (message : #Response) -> #Response { #Response(..message, headers = arrays.map(message.headers, trimmed)) }

// trimmed returns a header without the spaces and tabs around its value.
trimmed = ((name : String, value : String)) -> (String, String) {
	(name, regex.replace(value, "^[ \t]+|[ \t]+$", ""))
}

// with_body returns the message with 'body' in place of its own.
with_body =
	  (message : #Request, body : Body) -> #Request { #Request(..message, body = body) }
	& (message : #Response, body : Body) -> #Response { #Response(..message, body = body) }

// to_parts returns a body as it arrives: nothing is an empty text, and anything else comes in parts.
to_parts =
	  (stream : #Stream) -> Body { stream }
	& (whole : String | Bytes) -> Body {
		data = bytes_of(whole)
		@if(binary.is_empty(data), "", parts((write : (String | Bytes) -> ()) { write(data) }))
	}

// collected returns a response as 'send' gives it.
collected = (response : #Response) -> #Response {
	response.body |> (_ : #Upgrade) { upgrade_required() } & (content : Body) { with_whole_body(response, content) }
}

// with_whole_body returns the response with 'content' as a text, if its content type says so, and as bytes otherwise.
with_whole_body = (response : #Response, content : Body) -> #Response {
	data = bytes_of(content)
	content_type = header(response, "content-type") |> options.default_value("")
	is_text = binary.is_empty(data) || is_textual(content_type)
	with_body(response, @if(is_text, decoded_text(data, content_type), data))
}
