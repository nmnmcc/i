// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Messages, and the client that a function answers. 'server_test' has what needs a server.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	std/concurrency/queues,
	(if, not) = std/core,
	std/data/bytes,
	std/data/encoding,
	std/data/math,
	std/data/schemas,
	std/data/strings,
	(raise) = std/failures,
	std/http,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	std/system/time,
	std/testing,
)

(
	an_address_has_parts,
	parameters_are_added_to_an_address,
	headers_are_found_in_any_capitals,
	the_media_type_is_the_type_of_the_body,
	a_request_prefers_a_type,
	a_body_is_a_text_or_bytes,
	a_content_type_says_what_is_text,
	responses_have_a_content_type,
	a_response_is_a_success_or_a_failure,
	json_is_fetched,
	raising_a_response_answers_with_it,
	a_client_changes_requests,
	some_answers_have_no_body,
	a_request_that_cannot_be_sent_fails,
	a_request_that_cannot_be_sent_fails_where_it_is_sent,
	a_response_that_cannot_be_sent_is_a_mistake,
	a_trailer_that_no_header_can_be_is_a_mistake,
	a_broken_body_whose_loss_returns_is_a_mistake,
	a_body_comes_in_parts,
	a_body_in_parts_is_read_in_parts_once_without_a_network_too,
	a_body_is_gone_once_its_exchange_is_over_without_a_network_too,
	lines_are_read_from_parts,
	events_are_read_as_browsers_do,
	events_are_written,
	an_event_cannot_have_another_field,
	cookies_are_read_from_a_request,
	a_response_sets_cookies,
	other_sites_are_allowed_as_cors_says,
	a_form_is_read_from_the_body,
)

--- csharp pure
using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;

// A stream that cannot be read.
public static Stream Broken() => new BrokenStream();

private sealed class BrokenStream : MemoryStream
{
    public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellation = default) =>
        throw new IOException("The stream is broken.");
}

--- i
// request_to returns a GET request to 'url'.
request_to = (url : String) -> http.#Request { http.request("GET", url) }

an_address_has_parts = () {
	rows = arrays.of(
		(url = "http://h/a/b?x=1", path = "/a/b", segments = arrays.of("a", "b"), values = arrays.of("1")),
		(url = "http://h", path = "/", segments = arrays.of(), values = arrays.of()),
		(url = "http://h?x=1", path = "/", segments = arrays.of(), values = arrays.of("1")),
		(url = "http://h?x=/a", path = "/", segments = arrays.of(), values = arrays.of("/a")),
		(url = "/a?x=http://b/c", path = "/a", segments = arrays.of("a"), values = arrays.of("http://b/c")),
		(url = "/a#x?x=1", path = "/a", segments = arrays.of("a"), values = arrays.of()),
		(url = "/a?x=1&y=2&x=3#x=4", path = "/a", segments = arrays.of("a"), values = arrays.of("1", "3")),
		(url = "//a//b%2Fc%20d/", path = "//a//b%2Fc%20d/", segments = arrays.of("a", "b/c d"), values = arrays.of()),
		(url = "/%zz", path = "/%zz", segments = arrays.of("%zz"), values = arrays.of()),
		(url = "/?x=a+b%2B%26&x&x=", path = "/", segments = arrays.of(), values = arrays.of("a b+&", "", "")),
		(url = "/?%78=1", path = "/", segments = arrays.of(), values = arrays.of("1")),
	)
	testing.each(rows, ((url, path, segments, values)) {
		request = request_to(url)
		testing.equal((http.path(request), http.segments(request), http.queries(request, "x")), (path, segments, values))
	})
	testing.equal((http.query(request_to("/?a=1&a=2"), "a"), http.query(request_to("/"), "a")), (#Some("1"), #None()))
}

parameters_are_added_to_an_address = () {
	added = arrays.of(("q", "a b&é"), ("q", ""))
	testing.equal(http.with_query("/a", added), "/a?q=a%20b%26%C3%A9&q=")
	testing.equal(http.with_query("/a?x=1", added), "/a?x=1&q=a%20b%26%C3%A9&q=")
	testing.equal(http.with_query("/a?", arrays.of(("x", "1"))), "/a?x=1")
	testing.equal(http.with_query("/a#top?", arrays.of(("x", "1"))), "/a?x=1#top?")
	testing.equal(http.with_query("/a", arrays.of()), "/a")
	testing.equal(http.queries(request_to(http.with_query("/a?q=0", added)), "q"), arrays.of("0", "a b&é", ""))
}

headers_are_found_in_any_capitals = () {
	response = http.with_header(http.text("a"), "content-TYPE", "text/x")
	testing.equal(response.headers, arrays.of(("content-TYPE", "text/x")))
	testing.equal((http.header(response, "Content-Type"), http.header(response, "Accept")), (#Some("text/x"), #None()))
	request = http.request("GET", "/", headers = arrays.of(("A", "1"), ("a", "2")))
	testing.equal(http.header(request, "a"), #Some("1"))
	testing.equal(http.with_header(request, "a", "3").headers, arrays.of(("a", "3")))
}

the_media_type_is_the_type_of_the_body = () {
	typed = http.request("POST", "/", headers = arrays.of(("content-type", "Text/HTML ; charset=utf-8")))
	testing.equal(http.media_type(typed), #Some("text/html"))
	testing.equal(http.media_type(http.request("GET", "/")), #None())
}

a_request_prefers_a_type = () {
	rows : Array[(Array[(String, String)], Option[String])] = arrays.of(
		(arrays.of(), #Some("application/json")),
		(arrays.of(("Accept", "*/*")), #Some("application/json")),
		(arrays.of(("Accept", "text/event-stream")), #Some("text/event-stream")),
		(arrays.of(("Accept", "text/*, application/json;q=0.5")), #Some("text/event-stream")),
		(
			arrays.of(("Accept", "Application/JSON ; q=0.9, text/event-stream; charset=utf-8; q=0.8")),
			#Some("application/json"),
		),
		(arrays.of(("Accept", "*/*;q=0.1, application/json;q=0")), #Some("text/event-stream")),
		(arrays.of(("Accept", "text/html, image/*")), #None()),
		(arrays.of(("Accept", "")), #None()),
		(arrays.of(("Accept", "text/html"), ("accept", "text/event-stream")), #Some("text/event-stream")),
	)
	testing.each(rows, ((headers, media_type)) {
		request = http.request("GET", "/", headers = headers)
		testing.equal(http.preferred(request, arrays.of("application/json", "text/event-stream")), media_type)
	})
}

a_body_is_a_text_or_bytes = () {
	text = http.request("POST", "/", body = "é")
	testing.equal((http.body_text(text), http.body_bytes(text)), ("é", encoding.to_utf8("é")))
	image = http.bytes(bytes.from_array(arrays.of(104, 255)), media_type = "image/png")
	testing.equal((http.body_text(image), bytes.length(http.body_bytes(image))), ("h�", 2))
	parts = http.stream((write) {
		write("a")
		write(encoding.to_utf8("b"))
	})
	testing.equal((http.body_text(parts), http.body_text(parts)), ("ab", "ab"))
}

a_content_type_says_what_is_text = () {
	texts = arrays.of(
		"text/plain",
		"TEXT/HTML; charset=utf-8",
		"application/json",
		"application/problem+json",
		"image/svg+xml",
		"application/x; charset=utf-8",
		"application/x-www-form-urlencoded",
	)
	testing.each(texts, (media_type) {
		testing.check(http.is_textual(media_type), "'" <> media_type <> "' is not taken for text.")
	})
	others = arrays.of("", "image/png", "application/octet-stream", "application/json5; x=text/")
	testing.each(others, (media_type) {
		testing.check(not(http.is_textual(media_type)), "'" <> media_type <> "' is taken for text.")
	})
}

responses_have_a_content_type = () {
	status_and_type = (response : http.#Response) { (response.status, http.header(response, "Content-Type")) }
	testing.equal(status_and_type(http.text("a", status = 400)), (400, #Some("text/plain; charset=utf-8")))
	testing.equal(status_and_type(http.html("<a>")), (200, #Some("text/html; charset=utf-8")))
	testing.equal(status_and_type(http.json(arrays.of(1))), (200, #Some("application/json; charset=utf-8")))
	testing.equal(status_and_type(http.bytes(bytes.empty())), (200, #Some("application/octet-stream")))
	testing.equal(status_and_type(http.empty()), (204, #None()))
	testing.equal(status_and_type(http.events((_) { () })), (200, #Some("text/event-stream")))
	moved = http.redirect("/é b?q=\r\nX: y")
	testing.equal((moved.status, http.header(moved, "Location")), (302, #Some("/%C3%A9%20b?q=%0D%0AX:%20y")))
}

a_response_is_a_success_or_a_failure = () {
	statuses = arrays.filter(arrays.of(200, 204, 299, 300, 404, 500), (status) {
		http.is_success(http.text("", status = status))
	})
	testing.equal(statuses, arrays.of(200, 204, 299))
	testing.equal(http.body_text(http.expect_success(http.text("a"))), "a")
	raised = testing.raises(() { http.expect_success(http.text("gone", status = 410)) })
	testing.equal(raised, http.#UnexpectedStatus(status = 410, body = "gone"))
}

json_is_fetched = () {
	handler = (request : http.#Request) -> http.#Response {
		http.path(request)
		|> ("/numbers") { http.json(arrays.of(1, 2)) }
		 & (_) { http.text("no", status = 404) }
	}
	http.fixed(handler, () {
		numbers = schemas.array(schemas.int)
		testing.equal(http.fetch("http://h/numbers", numbers), arrays.of(1, 2))
		missing = http.#UnexpectedStatus(status = 404, body = "no")
		testing.equal(testing.raises(() { http.fetch("http://h/", numbers) }), missing)
	})
}

raising_a_response_answers_with_it = () {
	// It is not a tail call, so that the response is raised from deep in the stack.
	deep = (depth : Int) <- (_ : #Fail[http.#Response]) -> Int {
		@if(depth == 0, raise(http.text("deep", status = 418)), 1 + deep(depth - 1))
	}
	http.fixed((_) {
		_ = deep(100)
		http.empty()
	}, () {
		response = http.get("/")
		testing.equal((response.status, http.body_text(response)), (418, "deep"))
	})
}

a_client_changes_requests = () {
	handler = (request : http.#Request) -> http.#Response {
		http.text(options.default_value(http.header(request, "Authorization"), "nobody"))
	}
	http.fixed(handler, () <- (client : http.#Http) {
		signed = http.map_request(client, (request) { http.with_header(request, "Authorization", "Ada") })
		ask = () <- (_ : http.#Http) { http.body_text(http.get("/")) }
		testing.equal((ask(), ask() <- (signed)), ("nobody", "Ada"))
		testing.equal(signed.receive(request_to("/"), http.body_text), "Ada")
	})
}

some_answers_have_no_body = () {
	http.fixed((request) { http.text("a", status = request.method |> ("PUT") { 304 } & (_) { 200 }) }, () <- (
		client : http.#Http,
	) {
		testing.equal(client.send(http.request("HEAD", "/")).body, "")
		testing.equal(http.put("/", "x").body, "")
		testing.equal(http.post("/", "x").body, "a")
	})
}

a_request_that_cannot_be_sent_fails = () {
	rejected = (method : String, headers : Array[(String, String)]) {
		unexpected = (_ : http.#Request) -> http.#Response { panic("http_test.unexpected: the request was sent.") }
		testing.raises(() {
			http.fixed(unexpected, () <- (client : http.#Http) {
				client.send(http.request(method, "/", headers = headers))
			})
		})
	}
	// A line break in a header would start another header.
	broken = "The value of the header 'X-A' has a line break or another control character."
	testing.equal(rejected("GET", arrays.of(("X-A", "a\r\nX-B: b"))), http.#InvalidRequest(message = broken))
	testing.equal(
		rejected("GET", arrays.of(("X-A: a\r\nX-B", "b"))),
		http.#InvalidRequest(message = "'X-A: a\r\nX-B' is not the name of a header."),
	)
	testing.equal(
		rejected("GET", arrays.of(("", "b"))),
		http.#InvalidRequest(message = "'' is not the name of a header."),
	)
	testing.equal(
		rejected("GET / HTTP/1.1\r\nX-B", arrays.of()),
		http.#InvalidRequest(message = "'GET / HTTP/1.1\r\nX-B' is not a method."),
	)
}

a_request_that_cannot_be_sent_fails_where_it_is_sent = () {
	// A 'catch' in the body answers it, as it does with a client of the network.
	http.fixed((_) { http.empty() }, () <- (client : http.#Http) {
		request = http.request("GET\r\n", "/")
		broken = http.#InvalidRequest(message = "'GET\r\n' is not a method.")
		testing.equal(testing.raises(() { client.send(request) }), broken)
		testing.equal(testing.raises(() { client.receive(request, http.body_text) }), broken)
		testing.equal(testing.raises(() { client.connect(request, (_) { () }) }), broken)
	})
}

a_response_that_cannot_be_sent_is_a_mistake = () {
	broken = "http.verified: The value of the header 'X-A' has a line break or another control character."
	panic_of = (response : http.#Response) {
		testing.panics(() { http.fixed((_) { response }, () { http.get("/") }) })
	}
	// A server answers with the status 500 in place of such a response.
	testing.equal(panic_of(http.with_header(http.empty(), "X-A", "a\u{0}")), broken)
	testing.equal(panic_of(http.empty(status = 99)), "http.verified: 99 is not the status of a response.")
	http.fixed((_) { http.with_header(http.empty(), "X-A", "é\t😀") }, () {
		testing.equal(http.header(http.get("/"), "x-a"), #Some("é\t😀"))
	})
}

a_trailer_that_no_header_can_be_is_a_mistake = () {
	response = http.stream((write) {
		write("a")
		arrays.of(("X-A", "a\r\nX-B: b"))
	})
	testing.equal(
		testing.panics(() { http.body_text(response) }),
		"http.parts: The value of the header 'X-A' has a line break or another control character.",
	)
}

a_broken_body_whose_loss_returns_is_a_mistake = () {
	// 'lost' is meant to stop the program or the request, and this one returns.
	body = http.arriving(broken(), math.max_int, (_) { () }, () { () }, () { arrays.of() })
	testing.equal(
		testing.panics(() { http.body_text(http.request("POST", "/", body = body)) }),
		"http.arriving: The stream is broken.",
	)
}

a_body_comes_in_parts = () {
	chunks_of = (message : http.#Request | http.#Response) {
		coroutines.collect((yield : (String) -> ()) {
			http.each_chunk(message, (part) { yield(encoding.from_utf8_lossy(part)) })
		})
	}
	testing.equal(chunks_of(http.text("whole")), arrays.of("whole"))
	testing.equal(chunks_of(http.text("")), arrays.of())
	parts = http.parts((write) { arrays.each(arrays.of("a", "b"), write) })
	testing.equal(chunks_of(http.request("POST", "/", body = parts)), arrays.of("a", "b"))
	raised = testing.raises(() { http.each_chunk(http.text("a"), (_) { raise("stop") }) })
	testing.equal(raised, "stop")
}

a_body_in_parts_is_read_in_parts_once_without_a_network_too = () {
	twice = (request : http.#Request) -> http.#Response {
		http.each_chunk(request, (_) { () })
		http.each_chunk(request, (_) { () })
		http.empty()
	}
	taken_and_whole = (request : http.#Request) -> http.#Response {
		http.each_chunk(request, (_) { () })
		http.text(http.body_text(request))
	}
	// A body that has been read whole stays, and can be read in parts as often as whole.
	whole_first = (request : http.#Request) -> http.#Response {
		text = http.body_text(request)
		parts = coroutines.collect((yield : (String) -> ()) {
			http.each_chunk(request, (part) { yield(encoding.from_utf8_lossy(part)) })
		})
		http.text(text <> "," <> strings.join(parts, "+") <> "," <> http.body_text(request))
	}
	message = "http.each_chunk: the body has been read in parts already."
	testing.each(arrays.of(twice, taken_and_whole), (handler) {
		testing.equal(testing.panics(() { http.fixed(handler, () { http.post("/", "a") }) }), message)
	})
	http.fixed(whole_first, () { testing.equal(http.body_text(http.post("/", "a")), "a,a,a") })
}

a_body_is_gone_once_its_exchange_is_over_without_a_network_too = () {
	gone = "http.arriving: the body is gone, because its connection has been closed."
	received = queues.unbounded[http.#Request]()
	handler = (request : http.#Request) -> http.#Response {
		received.offer(request)
		http.text("a")
	}
	http.fixed(handler, () <- (client : http.#Http) {
		kept = client.receive(http.request("POST", "/", body = "b"), (response) { response })
		testing.equal(testing.panics(() { http.body_text(kept) }), gone)
		testing.equal(testing.panics(() { http.body_text(options.or_panic(received.take())) }), gone)
		taken = client.receive(http.request("GET", "/"), (response) {
			_ = http.body_text(response)
			response
		})
		testing.equal(http.body_text(taken), "a")
	})
}

// in_parts returns a response whose body arrives in these parts.
in_parts = (texts : Array[String]) -> http.#Response { http.stream((write) { arrays.each(texts, write) }) }

lines_are_read_from_parts = () {
	lines = (texts : Array[String]) {
		coroutines.collect((yield : (String) -> ()) { http.each_line(in_parts(texts), yield) })
	}
	testing.equal(lines(arrays.of("one\r\ntw", "o\n\nlas", "t")), arrays.of("one", "two", "", "last"))
	testing.equal(lines(arrays.of("a\r", "\nb\rc\n")), arrays.of("a", "b\rc"))
	testing.equal(lines(arrays.of()), arrays.of())
	// A character can be divided between two parts.
	word = encoding.to_utf8("é\n")
	divided = http.stream((write) {
		write(bytes.take(word, 1))
		write(bytes.skip(word, 1))
	})
	testing.equal(coroutines.collect((yield : (String) -> ()) { http.each_line(divided, yield) }), arrays.of("é"))
}

// events_of returns the events of a response that arrives in these parts.
events_of = (texts : Array[String]) -> Array[http.#Event] {
	coroutines.collect((yield : (http.#Event) -> ()) { http.each_event(in_parts(texts), yield) })
}

events_are_read_as_browsers_do = () {
	rows = arrays.of(
		(arrays.of("data: a\n\n"), arrays.of(http.event("a"))),
		(arrays.of("data:a\ndata:  b\n\n"), arrays.of(http.event("a\n b"))),
		// A line ends with either of its characters or with both, also in two parts.
		(
			arrays.of("event: x\r\ndata: a\r", "\n\r\ndata: b\r\rdata: c\n\n"),
			arrays.of(http.event("a", name = "x"), http.event("b"), http.event("c")),
		),
		(arrays.of("\u{feff}data: a\n\n"), arrays.of(http.event("a"))),
		// The place where a client continues is kept for the events that follow.
		(arrays.of("id: 1\ndata: a\n\ndata: b\n\n"), arrays.of(http.event("a", id = "1"), http.event("b", id = "1"))),
		(arrays.of(": a comment\nretry: 10\nother: 1\ndata\n\n"), arrays.of(http.event(""))),
		// An event without data, or without its end, is none.
		(arrays.of("event: x\n\ndata: a\n\ndata: b\n"), arrays.of(http.event("a"))),
	)
	testing.each(rows, ((texts, events)) { testing.equal(events_of(texts), events) })
}

events_are_written = () {
	response = http.events((send) {
		send("one\r\ntwo\rthree")
		send(http.event("", name = "end", id = "7"))
	})
	testing.equal(http.body_text(response), "data: one\ndata: two\ndata: three\n\nevent: end\nid: 7\ndata: \n\n")
	testing.equal(
		events_of(arrays.of(http.body_text(response))),
		arrays.of(http.event("one\ntwo\nthree"), http.event("", name = "end", id = "7")),
	)
}

an_event_cannot_have_another_field = () {
	testing.each(arrays.of("a\ndata: b", "a\rdata: b"), (name) {
		message = testing.panics(() { http.body_text(http.events((send) { send(http.event("x", name = name)) })) })
		testing.equal(message, "http.events: the name and the id of an event cannot have a line break.")
	})
}

cookies_are_read_from_a_request = () {
	request = http.with_header(request_to("http://a/"), "Cookie", "id=1%202; theme=\"dark\"; empty=; flag; raw=%zz")
	testing.equal(http.cookies(request), arrays.of(("id", "1 2"), ("theme", "dark"), ("empty", ""), ("raw", "%zz")))
	testing.equal((http.cookie(request, "theme"), http.cookie(request, "flag")), (#Some("dark"), #None()))
	testing.equal(http.cookies(request_to("http://a/")), arrays.of())
}

a_response_sets_cookies = () {
	cookies_set = (response : http.#Response) { http.header_values(response, "Set-Cookie") }
	response = http.with_cookie(http.empty(), "id", "a b;c")
	testing.equal(cookies_set(response), arrays.of("id=a%20b%3Bc; Path=/; Secure; HttpOnly; SameSite=Lax"))
	both = http.with_cookie(
		response,
		"seen",
		"1",
		path      = "",
		domain    = "example.com",
		max_age   = #Some(time.days(1)),
		secure    = #False(),
		http_only = #False(),
		same_site = "Strict",
	)
	testing.equal(arrays.at(cookies_set(both), 1), "seen=1; Domain=example.com; Max-Age=86400; SameSite=Strict")
	testing.equal(
		cookies_set(http.without_cookie(http.empty(), "id")),
		arrays.of("id=; Path=/; Max-Age=0; Secure; HttpOnly; SameSite=Lax"),
	)
	testing.equal(
		cookies_set(http.without_cookie(http.empty(), "id", secure = #False())),
		arrays.of("id=; Path=/; Max-Age=0; HttpOnly; SameSite=Lax"),
	)
	testing.equal(
		testing.panics(() { http.with_cookie(http.empty(), "a b", "") }),
		"http.with_cookie: a cookie 'a b' has a name with a character that names cannot have.",
	)
	host_only = "so it must be 'secure', with the path '/' and no domain."
	testing.equal(
		testing.panics(() { http.with_cookie(http.empty(), "__Host-id", "1", path = "/a") }),
		"http.with_cookie: a cookie '__Host-id' has the prefix '__Host-', " <> host_only,
	)
}

other_sites_are_allowed_as_cors_says = () {
	handler = http.cors(
		(request) {
			@if(http.path(request) == "/missing", raise(http.empty(status = 404)), http.text("hi"))
		},
		arrays.of("https://app.example.com"),
		exposed = arrays.of("X-Total"),
		max_age = #Some(time.minutes(10)),
	)
	// answered returns the status and the headers of CORS in the answer to a request from a site.
	answered = (method : String, path : String, origin : String, asks : Array[(String, String)]) {
		request = arrays.fold(
			asks,
			http.with_header(http.request(method, "http://a" <> path), "Origin", origin),
			(request : http.#Request, (name : String, value : String)) { http.with_header(request, name, value) },
		)
		response = handler(request)
		(
			response.status,
			arrays.filter(response.headers, ((name, _)) { name == "Vary" || strings.starts_with(name, "Access-") }),
		)
	}
	asking = arrays.of(("Access-Control-Request-Method", "PUT"), ("Access-Control-Request-Headers", "x-token"))
	testing.equal(
		answered("OPTIONS", "/", "https://app.example.com", asking),
		(204, arrays.of(
			("Access-Control-Allow-Origin", "https://app.example.com"),
			("Access-Control-Allow-Methods", "GET, HEAD, PUT, PATCH, POST, DELETE"),
			("Access-Control-Allow-Headers", "x-token"),
			("Access-Control-Max-Age", "600"),
			("Vary", "Access-Control-Request-Headers"),
			("Vary", "Origin"),
		)),
	)
	testing.equal(answered("OPTIONS", "/", "https://evil.example.com", asking), (204, arrays.of(("Vary", "Origin"))))
	allowed = arrays.of(
		("Access-Control-Allow-Origin", "https://app.example.com"),
		("Access-Control-Expose-Headers", "X-Total"),
		("Vary", "Origin"),
	)
	testing.equal(answered("GET", "/", "https://app.example.com", arrays.of()), (200, allowed))
	testing.equal(answered("GET", "/missing", "https://app.example.com", arrays.of()), (404, allowed))
	testing.equal(answered("GET", "/", "https://evil.example.com", arrays.of()), (200, arrays.of(("Vary", "Origin"))))
	open = http.cors((_) { http.text("") }, arrays.of("*"))
	testing.equal(
		open(http.with_header(http.request("GET", "http://a/"), "Origin", "null")).headers,
		arrays.concat(arrays.of(http.text("").headers, arrays.of(("Access-Control-Allow-Origin", "*")))),
	)
	testing.equal(
		testing.panics(() { http.cors((_) { http.text("") }, arrays.of("*"), allows_credentials = #True()) }),
		"http.cors: credentials cannot be allowed for every site.",
	)
}

a_form_is_read_from_the_body = () {
	sent = (media_type : String) {
		headers = arrays.of(("Content-Type", media_type))
		http.request("POST", "http://a/", body = "name=Ada+L&tag=a&tag=%26b&empty=", headers = headers)
	}
	form = sent("application/x-www-form-urlencoded; charset=UTF-8")
	testing.equal(
		(http.form_value(form, "name"), http.form_value(form, "empty"), http.form_value(form, "none")),
		(#Some("Ada L"), #Some(""), #None()),
	)
	testing.equal(http.form_values(form, "tag"), arrays.of("a", "&b"))
	testing.equal(http.form_value(sent("text/plain"), "name"), #None())
}
