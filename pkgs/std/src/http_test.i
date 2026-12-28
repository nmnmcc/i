// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Messages, and the client that a function answers. 'server_test' has what needs a server.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	std/data/bytes,
	std/data/encoding,
	std/data/schemas,
	std/data/strings,
	(raise) = std/failures,
	std/http,
	(#None, #Some, Option) = std/options,
	std/system/time,
	std/testing,
)

(
	an_address_has_parts,
	parameters_are_added_to_an_address,
	headers_are_found_in_any_capitals,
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
	a_response_that_cannot_be_sent_is_a_mistake,
	a_body_comes_in_parts,
	lines_are_read_from_parts,
	events_are_read_as_browsers_do,
	events_are_written,
	an_event_cannot_have_another_field,
	cookies_are_read_from_a_request,
	a_response_sets_cookies,
	other_sites_are_allowed_as_cors_says,
	a_form_is_read_from_the_body,
)

get = (url : String) -> http.#Request { http.request("GET", url) }

an_address_has_parts = () {
	cases = arrays.of(
		("http://h/a/b?x=1", "/a/b", arrays.of("a", "b"), arrays.of("1")),
		("http://h", "/", arrays.of(), arrays.of()),
		("http://h?x=1", "/", arrays.of(), arrays.of("1")),
		("http://h?x=/a", "/", arrays.of(), arrays.of("/a")),
		("/a?x=http://b/c", "/a", arrays.of("a"), arrays.of("http://b/c")),
		("/a#x?x=1", "/a", arrays.of("a"), arrays.of()),
		("/a?x=1&y=2&x=3#x=4", "/a", arrays.of("a"), arrays.of("1", "3")),
		("//a//b%2Fc%20d/", "//a//b%2Fc%20d/", arrays.of("a", "b/c d"), arrays.of()),
		("/%zz", "/%zz", arrays.of("%zz"), arrays.of()),
		("/?x=a+b%2B%26&x&x=", "/", arrays.of(), arrays.of("a b+&", "", "")),
		("/?%78=1", "/", arrays.of(), arrays.of("1")),
	)
	testing.each(cases, ((url, path, segments, values)) {
		found = get(url)
		testing.equal((http.path(found), http.segments(found), http.queries(found, "x")), (path, segments, values))
	})
	testing.equal((http.query(get("/?a=1&a=2"), "a"), http.query(get("/"), "a")), (#Some("1"), #None()))
}

parameters_are_added_to_an_address = () {
	added = arrays.of(("q", "a b&é"), ("q", ""))
	testing.equal(http.with_query("/a", added), "/a?q=a%20b%26%C3%A9&q=")
	testing.equal(http.with_query("/a?x=1", added), "/a?x=1&q=a%20b%26%C3%A9&q=")
	testing.equal(http.with_query("/a?", arrays.of(("x", "1"))), "/a?x=1")
	testing.equal(http.with_query("/a#top?", arrays.of(("x", "1"))), "/a?x=1#top?")
	testing.equal(http.with_query("/a", arrays.of()), "/a")
	testing.equal(http.queries(get(http.with_query("/a?q=0", added)), "q"), arrays.of("0", "a b&é", ""))
}

a_request_prefers_a_type = () {
	rows : Array[(Array[(String, String)], Option[String])] = arrays.of(
		(arrays.of(), #Some("application/json")),
		(arrays.of(("Accept", "*/*")), #Some("application/json")),
		(arrays.of(("Accept", "text/event-stream")), #Some("text/event-stream")),
		(arrays.of(("Accept", "text/*, application/json;q=0.5")), #Some("text/event-stream")),
		(arrays.of(("Accept", "Application/JSON ; q=0.9, text/event-stream; charset=utf-8; q=0.8")), #Some("application/json")),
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

headers_are_found_in_any_capitals = () {
	response = http.with_header(http.text("a"), "content-TYPE", "text/x")
	testing.equal(response.headers, arrays.of(("content-TYPE", "text/x")))
	testing.equal((http.header(response, "Content-Type"), http.header(response, "Accept")), (#Some("text/x"), #None()))
	request = http.request("GET", "/", headers = arrays.of(("A", "1"), ("a", "2")))
	testing.equal(http.header(request, "a"), #Some("1"))
	testing.equal(http.with_header(request, "a", "3").headers, arrays.of(("a", "3")))
}

a_body_is_a_text_or_bytes = () {
	text = http.request("POST", "/", body = "é")
	testing.equal((http.body_text(text), http.body_bytes(text)), ("é", encoding.to_utf8("é")))
	data = http.bytes(bytes.from_array(arrays.of(104, 255)), media_type = "image/png")
	testing.equal((http.body_text(data), bytes.length(http.body_bytes(data))), ("h�", 2))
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
	testing.each(texts, (media_type : String) { testing.equal(http.is_textual(media_type), #True()) })
	others = arrays.of("", "image/png", "application/octet-stream", "application/json5; x=text/")
	testing.each(others, (media_type : String) { testing.equal(http.is_textual(media_type), #False()) })
}

responses_have_a_content_type = () {
	kind = (response : http.#Response) { (response.status, http.header(response, "Content-Type")) }
	testing.equal(kind(http.text("a", status = 400)), (400, #Some("text/plain; charset=utf-8")))
	testing.equal(kind(http.html("<a>")), (200, #Some("text/html; charset=utf-8")))
	testing.equal(kind(http.json(arrays.of(1))), (200, #Some("application/json; charset=utf-8")))
	testing.equal(kind(http.bytes(bytes.empty())), (200, #Some("application/octet-stream")))
	testing.equal(kind(http.empty()), (204, #None()))
	testing.equal(kind(http.events((_) { () })), (200, #Some("text/event-stream")))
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
	testing.equal(raised, http.#Status(status = 410, body = "gone"))
}

json_is_fetched = () {
	handler = (message : http.#Request) -> http.#Response {
		http.path(message)
		|> ("/numbers") { http.json(arrays.of(1, 2)) }
		 & (_) { http.text("no", status = 404) }
	}
	http.fixed(handler, () {
		numbers = schemas.array(schemas.int)
		testing.equal(http.fetch("http://h/numbers", numbers), arrays.of(1, 2))
		testing.equal(testing.raises(() { http.fetch("http://h/", numbers) }) |> (http.#Status(status, ..)) { status } & (_) { 0 }, 404)
	})
}

raising_a_response_answers_with_it = () {
	deep = (number : Int) <- (fail : #Fail[http.#Response]) -> Int {
		number == 0 |> (#True()) { fail.raise(http.text("deep", status = 418)) } & (#False()) { 1 + deep(number - 1) }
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
	handler = (message : http.#Request) -> http.#Response {
		http.text(options.default_value(http.header(message, "Authorization"), "nobody"))
	}
	http.fixed(handler, () <- (client : http.#Http) {
		signed = http.map_request(client, (message) { http.with_header(message, "Authorization", "Ada") })
		found = () <- (_ : http.#Http) { http.body_text(http.get("/")) }
		testing.equal((found(), found() <- (signed)), ("nobody", "Ada"))
		testing.equal(signed.receive(get("/"), http.body_text), "Ada")
	})
}

some_answers_have_no_body = () {
	http.fixed((message) { http.text("a", status = message.method |> ("PUT") { 304 } & (_) { 200 }) }, () <- (client : http.#Http) {
		testing.equal(client.send(http.request("HEAD", "/")).body, "")
		testing.equal(http.put("/", "x").body, "")
		testing.equal(http.post("/", "x").body, "a")
	})
}

// A line break in a header would start another header.
a_request_that_cannot_be_sent_fails = () {
	sent = (method : String, headers : Array[(String, String)]) {
		unexpected = (_ : http.#Request) -> http.#Response { panic("It has been sent.") }
		raised = testing.raises(() { http.fixed(unexpected, () <- (client : http.#Http) { client.send(http.request(method, "/", headers = headers)) }) })
		raised |> (http.#InvalidRequest(message)) { message } & (_) { "" }
	}
	broken = "The value of the header 'X-A' has a line break or another control character."
	testing.equal(sent("GET", arrays.of(("X-A", "a\r\nX-B: b"))), broken)
	testing.equal(sent("GET", arrays.of(("X-A: a\r\nX-B", "b"))), "'X-A: a\r\nX-B' is not the name of a header.")
	testing.equal(sent("GET", arrays.of(("", "b"))), "'' is not the name of a header.")
	testing.equal(sent("GET / HTTP/1.1\r\nX-B", arrays.of()), "'GET / HTTP/1.1\r\nX-B' is not a method.")
}

// A server answers with the status 500 in place of it.
a_response_that_cannot_be_sent_is_a_mistake = () {
	broken = "http: The value of the header 'X-A' has a line break or another control character."
	answered = (response : http.#Response) {
		testing.panics(() { http.fixed((_) { response }, () { http.get("/") }) })
	}
	testing.equal(answered(http.with_header(http.empty(), "X-A", "a\u{0}")), broken)
	testing.equal(answered(http.empty(status = 99)), "http: 99 is not the status of a response.")
	http.fixed((_) { http.with_header(http.empty(), "X-A", "é\t😀") }, () {
		testing.equal(http.header(http.get("/"), "x-a"), #Some("é\t😀"))
	})
}

a_body_comes_in_parts = () {
	taken = (message : http.#Request | http.#Response) {
		coroutines.collect((yield : (String) -> ()) {
			http.each_chunk(message, (part) { yield(encoding.from_utf8_lossy(part)) })
		})
	}
	testing.equal(taken(http.text("whole")), arrays.of("whole"))
	testing.equal(taken(http.text("")), arrays.of())
	parts = http.parts((write) { arrays.each(arrays.of("a", "b"), write) })
	testing.equal(taken(http.request("POST", "/", body = parts)), arrays.of("a", "b"))
	raised = testing.raises(() { http.each_chunk(http.text("a"), (_) { raise("stop") }) })
	testing.equal(raised, "stop")
}

// A body whose parts are these texts.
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

events_of = (texts : Array[String]) -> Array[(String, String, String)] {
	coroutines.collect((yield : ((String, String, String)) -> ()) {
		http.each_event(in_parts(texts), (found) { yield((found.name, found.data, found.id)) })
	})
}

events_are_read_as_browsers_do = () {
	cases = arrays.of(
		(arrays.of("data: a\n\n"), arrays.of(("message", "a", ""))),
		(arrays.of("data:a\ndata:  b\n\n"), arrays.of(("message", "a\n b", ""))),
		// A line ends with either of its characters or with both, also in two parts.
		(arrays.of("event: x\r\ndata: a\r", "\n\r\ndata: b\r\rdata: c\n\n"), arrays.of(("x", "a", ""), ("message", "b", ""), ("message", "c", ""))),
		(arrays.of("\u{feff}data: a\n\n"), arrays.of(("message", "a", ""))),
		// The place where a client continues is kept for the events that follow.
		(arrays.of("id: 1\ndata: a\n\ndata: b\n\n"), arrays.of(("message", "a", "1"), ("message", "b", "1"))),
		(arrays.of(": a comment\nretry: 10\nother: 1\ndata\n\n"), arrays.of(("message", "", ""))),
		// An event without data, or without its end, is none.
		(arrays.of("event: x\n\ndata: a\n\ndata: b\n"), arrays.of(("message", "a", ""))),
	)
	testing.each(cases, ((texts, expected)) { testing.equal(events_of(texts), expected) })
}

events_are_written = () {
	response = http.events((send) {
		send("one\r\ntwo\rthree")
		send(http.event("", name = "end", id = "7"))
	})
	testing.equal(http.body_text(response), "data: one\ndata: two\ndata: three\n\nevent: end\nid: 7\ndata: \n\n")
	testing.equal(events_of(arrays.of(http.body_text(response))), arrays.of(("message", "one\ntwo\nthree", ""), ("end", "", "7")))
}

an_event_cannot_have_another_field = () {
	testing.each(arrays.of("a\ndata: b", "a\rdata: b"), (name : String) {
		message = testing.panics(() { http.body_text(http.events((send) { send(http.event("x", name = name)) })) })
		testing.equal(message, "http: the name and the id of an event cannot have a line break.")
	})
}

cookies_are_read_from_a_request = () {
	request = http.with_header(get("http://a/"), "Cookie", "id=1%202; theme=\"dark\"; empty=; flag; raw=%zz")
	testing.equal(http.cookies(request), arrays.of(("id", "1 2"), ("theme", "dark"), ("empty", ""), ("raw", "%zz")))
	testing.equal((http.cookie(request, "theme"), http.cookie(request, "flag")), (#Some("dark"), #None()))
	testing.equal(http.cookies(get("http://a/")), arrays.of())
}

a_response_sets_cookies = () {
	set = (response : http.#Response) { http.header_values(response, "Set-Cookie") }
	response = http.with_cookie(http.empty(), "id", "a b;c")
	testing.equal(set(response), arrays.of("id=a%20b%3Bc; Path=/; Secure; HttpOnly; SameSite=Lax"))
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
	testing.equal(arrays.at(set(both), 1), "seen=1; Domain=example.com; Max-Age=86400; SameSite=Strict")
	testing.equal(set(http.without_cookie(http.empty(), "id")), arrays.of("id=; Path=/; Max-Age=0; Secure; HttpOnly; SameSite=Lax"))
	testing.equal(set(http.without_cookie(http.empty(), "id", secure = #False())), arrays.of("id=; Path=/; Max-Age=0; HttpOnly; SameSite=Lax"))
	testing.equal(testing.panics(() { http.with_cookie(http.empty(), "a b", "") }), "http: a cookie 'a b' has a name with a character that names cannot have.")
	testing.equal(
		testing.panics(() { http.with_cookie(http.empty(), "__Host-id", "1", path = "/a") }),
		"http: a cookie '__Host-id' has the prefix '__Host-', so it must be 'secure', with the path '/' and no domain.",
	)
}

other_sites_are_allowed_as_cors_says = () {
	handler = http.cors(
		(request) {
			http.path(request) == "/missing" |> (#True()) { raise(http.empty(404)) } & (#False()) { http.text("hi") }
		},
		arrays.of("https://app.example.com"),
		exposed = arrays.of("X-Total"),
		max_age = #Some(time.minutes(10)),
	)
	// The headers of CORS in an answer to a request from a site.
	answered = (method : String, path : String, origin : String, asks : Array[(String, String)]) {
		request = arrays.fold(asks, http.with_header(http.request(method, "http://a" <> path), "Origin", origin), (
			found : http.#Request,
			(name : String, value : String),
		) { http.with_header(found, name, value) })
		response = handler(request)
		(response.status, arrays.filter(response.headers, ((name, _)) { name == "Vary" || strings.starts_with(name, "Access-") }))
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
	sent = (media_type : String) { http.request("POST", "http://a/", "name=Ada+L&tag=a&tag=%26b&empty=", arrays.of(("Content-Type", media_type))) }
	form = sent("application/x-www-form-urlencoded; charset=UTF-8")
	testing.equal((http.form_value(form, "name"), http.form_value(form, "empty"), http.form_value(form, "none")), (#Some("Ada L"), #Some(""), #None()))
	testing.equal(http.form_values(form, "tag"), arrays.of("a", "&b"))
	testing.equal(http.form_value(sent("text/plain"), "name"), #None())
}
