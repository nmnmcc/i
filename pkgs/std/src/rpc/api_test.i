// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/collections/maps,
	std/concurrency/states,
	(if, show) = std/core,
	(Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(raise) = std/failures,
	std/http,
	(#None, #Some, Option) = std/options,
	std/rpc,
	std/rpc/api,
	std/rpc/protocols,
	std/testing,
)

(
	http_carries_every_call,
	http_carries_who_calls,
	a_client_calls_what_a_server_answers,
	every_value_comes_through_the_address,
	every_kind_of_value_comes_through,
	a_member_is_where_the_path_says,
	a_member_can_be_the_body,
	a_value_cannot_lead_to_another_address,
	a_request_that_does_not_fit_is_refused,
	a_path_chooses_the_most_specific_endpoint,
	an_endpoint_answers_its_method,
	endpoints_that_conflict_stop_the_program,
	an_endpoint_that_cannot_work_stops_the_program,
	a_procedure_has_an_address_without_an_endpoint,
	an_unknown_answer_is_raised_with_its_status,
	a_subscription_is_a_stream_of_events,
	a_stream_that_breaks_off_is_no_end,
	a_document_describes_the_endpoints,
	the_document_says_which_operations_need_a_caller,
	a_server_answers_with_the_document,
)

#Book = (id = Int, title = String)
#NoSuchBook = (id = Int)
#TitleTaken = (title = String)
#Anonymous = ()
#Visitor = (name = Option[String])

book = @schemas.of(#Book(id = schemas.int, title = schemas.string |> schemas.min_length(1)))
numbered = @schemas.of((id = schemas.int))
missing = rpc.errors(@schemas.of(#NoSuchBook(id = schemas.int)), status = 404)

refused = rpc.errors(
	@schemas.of(#NoSuchBook(id = schemas.int), #TitleTaken(title = schemas.string)),
	statuses = arrays.of(("TitleTaken", 409), ("NoSuchBook", 404)),
)

find_book = rpc.query("find_book", numbered, book, missing, summary = "One book")

find_books = rpc.query(
	"find_books",
	@schemas.of((
		title = schemas.optional(schemas.string),
		tag   = schemas.default(schemas.array(schemas.string), arrays.of()),
	)),
	schemas.array(book),
)

add_book = rpc.mutation("add_book", @schemas.of((title = schemas.string |> schemas.min_length(1))), book, refused)

remove_book = rpc.mutation("remove_book", numbered, schemas.nothing)

who_am_i = rpc.query("who_am_i", schemas.nothing, schemas.string, rpc.errors(@schemas.of(#Anonymous()), status = 401))

new_books = rpc.subscription("new_books", numbered, book, missing)

endpoints = arrays.of(
	api.get("/books/{id}", find_book),
	api.get("/books", find_books),
	api.post("/books", add_book, status = 201),
	api.delete("/books/{id}", remove_book),
	api.get("/books/{id}/next", new_books),
)

Books = states.#State[maps.#Map[Int, String]]

handlers = () <- (books : Books) {
	arrays.of(
		rpc.handle(find_book, (input) {
			maps.get(books.get(), input.id)
			|> (#Some(title)) { #Book(id = input.id, title = title) }
			 & (#None()) { raise(#NoSuchBook(id = input.id)) }
		}),
		rpc.handle(find_books, (input) {
			maps.to_array(books.get())
			|> arrays.map(((id, title)) { #Book(id = id, title = title) })
			|> arrays.filter((candidate : #Book) {
				input.title |> (#Some(part)) { strings.contains(candidate.title, part) } & (#None()) { #True() }
			})
		}),
		rpc.handle(add_book, (input) {
			@if(arrays.contains(maps.values(books.get()), input.title), raise(#TitleTaken(title = input.title)), {
				id = maps.size(books.get()) + 1
				_ = books.update((before) { maps.insert(before, id, input.title) })
				#Book(id = id, title = input.title)
			})
		}),
		rpc.handle(remove_book, (input) {
			_ = books.update((before) { maps.remove(before, input.id) })
			()
		}),
		rpc.handle(who_am_i, (_) <- (visitor : #Visitor) {
			visitor.name |> (#Some(name)) { name } & (#None()) { raise(#Anonymous()) }
		}),
		rpc.publish(new_books, (input, send) {
			send(#Book(id = input.id, title = "Emma"))
			raise(#NoSuchBook(id = input.id + 1))
		}),
	)
}

// library runs 'body' with a library that has no books yet. Who calls is in a header.
library = [E](body : () <- (http.#Http, rpc.#Remote, #Fail[E]) -> ()) -> () {
	_ = states.run(maps.empty(), () {
		answer = api.handler(handlers(), endpoints)
		visited = (request : http.#Request) { answer(request) <- (#Visitor(name = http.header(request, "Authorization"))) }
		http.fixed(visited, () { body() <- (api.client(base, endpoints)) })
	})
	()
}

base = "http://library"

http_carries_every_call = () {
	protocols.verify((handlers, body) { http.fixed(api.handler(handlers), () { body(api.client(base)) }) })
}

http_carries_who_calls = () {
	protocols.verify_callers((handlers, token, body) {
		http.fixed(api.handler(handlers), () <- (client : http.#Http) { body(api.client(base)) <- (http.authorized(client, token)) })
	})
}

a_client_calls_what_a_server_answers = () {
	library(() <- (client : http.#Http) {
		emma = rpc.call(add_book, (title = "Emma"))
		testing.equal(emma, #Book(id = 1, title = "Emma"))
		dune = rpc.call(add_book, (title = "Dune & more/é"))
		testing.equal(rpc.call(find_book, (id = 2)), dune)
		testing.equal(rpc.call(find_books, (title = #None(), tag = arrays.of())), arrays.of(emma, dune))
		testing.equal(rpc.call(find_books, (title = #Some("Dune"), tag = arrays.of("a", "b"))), arrays.of(dune))
		testing.equal(rpc.call(remove_book, (id = 1)), ())
		// The client raises the error that the handler raised.
		testing.equal(testing.raises(() { rpc.call(find_book, (id = 1)) }), #NoSuchBook(id = 1))
		taken = testing.raises(() { rpc.call(add_book, (title = "Dune & more/é")) })
		testing.equal(taken, #TitleTaken(title = "Dune & more/é"))
		testing.equal(testing.raises(() { rpc.call(who_am_i, ()) }), #Anonymous())
		signed = http.map_request(client, (request) { http.with_header(request, "Authorization", "Ada") })
		remote = api.client(base, endpoints) <- (signed)
		testing.equal(rpc.call(who_am_i, ()) <- (remote), "Ada")
	})
}

// with_endpoint runs 'body' with a procedure at one endpoint.
with_endpoint = [N](
	endpoint : api.#Endpoint,
	handler  : rpc.#Handler[()],
	body     : () <- (..N, http.#Http, rpc.#Remote) -> (),
) -> () {
	http.fixed(api.handler(arrays.of(handler), arrays.of(endpoint)), () {
		body() <- (api.client(base, arrays.of(endpoint)))
	})
}

every_value_comes_through_the_address = () {
	input_schema = @schemas.of((
		word   = schemas.string,
		number = schemas.float,
		tags   = schemas.array(schemas.string),
		pair   = @schemas.of((schemas.int, schemas.bool)),
		limit  = schemas.optional(schemas.int),
		state  = schemas.default(schemas.one_of("new", "used"), "new"),
	))
	echo = rpc.query("echo", input_schema, input_schema)
	most = (
		word   = "a/b c,d?#é+%",
		number = -1.5e-7,
		tags   = arrays.of("x,y", "z&=", ""),
		pair   = (3, #True()),
		limit  = #Some(3),
		state  = "used",
	)
	least = (word = " ", number = 1.0, tags = arrays.of(), pair = (0, #False()), limit = #None(), state = "new")
	with_endpoint(api.get("/echo/{word}/{number}", echo), rpc.handle(echo, (input) { input }), () {
		testing.equal(rpc.call(echo, most), most)
		testing.equal(rpc.call(echo, least), least)
		// What the address does not say is what the schema says of it.
		fetched = http.fetch(base <> "/echo/%20/1?pair=0&pair=false&tags", input_schema)
		testing.equal(fetched, (word = " ", number = 1.0, tags = arrays.of(""), pair = (0, #False()), limit = #None(), state = "new"))
	})
}

every_kind_of_value_comes_through = () {
	fields = @schemas.of((
		word    = schemas.string |> schemas.min_length(1),
		number  = schemas.int,
		ratio   = schemas.float,
		flag    = schemas.bool,
		tags    = schemas.array(schemas.string),
		numbers = schemas.array(schemas.int),
		pair    = @schemas.of((schemas.string, schemas.int)),
		limit   = schemas.optional(schemas.int),
		data    = schemas.bytes,
		other   = schemas.array(book),
	))
	echo = rpc.query("echo", fields, fields)
	testing.each(arrays.of("get", "post", "post with a query"), (method) {
		endpoint = method
			|> ("get") { api.get("/echo/{word}/{number}", echo) }
			 & ("post") { api.post("/echo/{word}/{number}", echo) }
			 & (_) { api.post("/echo/{word}/{number}{?ratio,flag,tags,pair,limit,data}", echo) }
		with_endpoint(endpoint, rpc.handle(echo, (input) { input }), () {
			testing.property(fields, (value) {
				@if(value.word == "." || value.word == "..", testing.skip("It has no address."), ())
				testing.equal(rpc.call(echo, value), value)
			})
		})
	})
}

a_member_is_where_the_path_says = () {
	input_schema = @schemas.of((id = schemas.int, title = schemas.string, tags = schemas.array(schemas.string), note = schemas.optional(schemas.string)))
	change = rpc.mutation("change", input_schema, schemas.nothing)
	value = (id = 7, title = "Emma", tags = arrays.of("a", "b"), note = #None())
	sent = (endpoint : api.#Endpoint) {
		echoing = (request : http.#Request) {
			http.text(request.method <> " " <> request.url <> " " <> http.body_text(request), status = 500)
		}
		raised = http.fixed(echoing, () {
			testing.raises(() { rpc.call(change, value) <- (api.client(base <> "/v1/", arrays.of(endpoint))) })
		})
		raised
		|> (rpc.#Unexpected(message, ..)) { strings.replace(message, base, "") }
		 & (other) { testing.fail("Expected '#Unexpected', but got " <> show(other) <> ".") }
	}
	testing.equal(sent(api.put("/books/{id}", change)), "PUT /v1/books/7 {\"tags\":[\"a\",\"b\"],\"title\":\"Emma\"}")
	testing.equal(sent(api.patch("books/{id}{?title,note}", change)), "PATCH /v1/books/7?title=Emma {\"tags\":[\"a\",\"b\"]}")
	testing.equal(sent(api.delete("/books/{id}/{title}/", change)), "DELETE /v1/books/7/Emma?tags=a&tags=b ")
	testing.equal(sent(api.post("/books{?id}", change, body = "tags")), "POST /v1/books?id=7&title=Emma [\"a\",\"b\"]")
}

a_member_can_be_the_body = () {
	input_schema = @schemas.of((name = schemas.string, page = schemas.string, draft = schemas.default(schemas.bool, #False())))
	save = rpc.mutation("save", input_schema, input_schema)
	with_endpoint(api.put("/pages/{name}", save, body = "page"), rpc.handle(save, (input) { input }), () {
		value = (name = "a b", page = "Hello \"you\"", draft = #True())
		testing.equal(rpc.call(save, value), value)
		response = http.put(base <> "/pages/a", "{", arrays.of(("Content-Type", "application/json")))
		testing.contains(http.body_text(response), "$.page")
	})
}

a_value_cannot_lead_to_another_address = () {
	remove = rpc.mutation("remove", @schemas.of((name = schemas.string)), schemas.nothing)
	http.fixed((request : http.#Request) { http.text(http.path(request), status = 500) }, () {
		called = (name : String) {
			testing.raises(() { rpc.call(remove, (name = name)) <- (api.client(base, arrays.of(api.delete("/books/{name}/notes", remove)))) })
		}
		testing.each(arrays.of("", ".", ".."), (name : String) {
			issue = schemas.#Issue(path = "$.name", message = "'" <> name <> "' cannot be a part of a path.")
			testing.equal(called(name), schemas.#Invalid(issues = arrays.of(issue)))
		})
		testing.equal(called("../a"), rpc.#Unexpected(status = 500, message = "/books/..%2Fa/notes"))
	})
}

a_request_that_does_not_fit_is_refused = () {
	// The places and the messages of the issues.
	issues = (response : http.#Response) {
		testing.equal((response.status, http.header(response, "Content-Type")), (400, #Some("application/problem+json")))
		issue_schema = @schemas.of((path = schemas.string, message = schemas.string))
		problem = schemas.parse(@schemas.of((status = schemas.int, issues = schemas.array(issue_schema))), http.body_text(response))
		arrays.map(problem.issues, (issue) { issue.path <> ": " <> issue.message })
	}
	library(() {
		added = (body : String) {
			issues(http.post(base <> "/books", body, arrays.of(("Content-Type", "application/json; charset=utf-8"))))
		}
		testing.equal(issues(http.get(base <> "/books/abc")), arrays.of("$.id: Expected an integer, but found a string."))
		testing.equal(added("{\"title\": \"\"}"), arrays.of("$.title: Expected at least 1 character."))
		testing.equal(added("{}"), arrays.of("$.title: This member is required."))
		testing.equal(added(""), arrays.of("$.title: This member is required."))
		testing.equal(added("[1]"), arrays.of("$: Expected an object, but found an array."))
		messages = added("no")
		testing.equal(arrays.length(messages), 1)
		testing.contains(arrays.at(messages, 0), "$: Expected JSON: ")
		// A page of another site can send this without asking.
		testing.equal(http.post(base <> "/books", "{\"title\": \"a\"}", arrays.of(("Content-Type", "text/plain"))).status, 415)
	})
}

// named returns a procedure at 'path' that answers with the path.
named = (path : String) {
	procedure = rpc.query(path, schemas.nothing, schemas.string)
	(rpc.handle(procedure, (_) { path }), api.get(path, procedure))
}

// word returns a procedure at 'path' that answers with the word of the path.
word = (path : String) {
	procedure = rpc.query(path, @schemas.of((word = schemas.string)), schemas.string)
	(rpc.handle(procedure, (input) { input.word }), api.get(path, procedure))
}

// handler_of returns the handler of these procedures at these endpoints.
handler_of = (..pairs : (rpc.#Handler[()], api.#Endpoint)) {
	all = arrays.of(..pairs)
	api.handler(arrays.map(all, ((procedure, _)) { procedure }), arrays.map(all, ((_, endpoint)) { endpoint }))
}

a_path_chooses_the_most_specific_endpoint = () {
	handler = handler_of(word("/{word}"), named("/a/b"), word("/a/{word}"), named("/"), named("/a"), named("/a%20b/c"), word("/{word}/c/d"))
	http.fixed(handler, () {
		answer = (path : String) { http.fetch(path, schemas.string) }
		answers = arrays.map(arrays.of("/", "/a", "/x%2Fy", "/a/b", "/a/c", "//a//b/", "/a b/c", "/a/c/d"), answer)
		testing.equal(answers, arrays.of("/", "/a", "x/y", "/a/b", "c", "/a/b", "/a%20b/c", "a"))
		testing.equal(http.get("/a/b/c").status, 404)
	})
}

an_endpoint_answers_its_method = () {
	library(() <- (client : http.#Http) {
		refusal = http.put(base <> "/books", "")
		testing.equal((refusal.status, http.header(refusal, "Allow")), (405, #Some("GET, HEAD, POST")))
		testing.equal(http.put(base <> "/nothing", "").status, 404)
		head = client.send(http.request("HEAD", base <> "/books"))
		testing.equal((head.status, head.body), (200, ""))
	})
}

endpoints_that_conflict_stop_the_program = () {
	conflict = (first : String, second : String) -> String {
		"api.handler: 'GET " <> first <> "' and 'GET " <> second <> "' answer the same request, and neither is more specific."
	}
	testing.equal(testing.panics(() { handler_of(named("/a"), named("//a/")) }), conflict("/a", "/a"))
	testing.equal(testing.panics(() { handler_of(word("/a/{word}"), word("/{word}/b")) }), conflict("/a/{word}", "/{word}/b"))
	twice = testing.panics(() { api.handler(arrays.of(named("/a").0, named("/a").0)) })
	testing.equal(twice, "rpc.by_name: there are two handlers for '/a'.")
	nothing = "nothing handles 'find_book' of 'GET /books/{id}'."
	served = testing.panics(() { api.handler(arrays.of[rpc.#Handler[()]](), endpoints) })
	testing.equal(served, "api.handler: " <> nothing)
	documented = testing.panics(() { api.openapi("Library", "1.0", arrays.of[rpc.#Handler[()]](), endpoints) })
	testing.equal(documented, "api.openapi: " <> nothing)
}

an_endpoint_that_cannot_work_stops_the_program = () {
	panics = (path : String, message : String) {
		testing.equal(testing.panics(() { api.get(path, find_book) }), "api.get: 'GET " <> path <> "' " <> message)
	}
	panics("/books/{name}", "names 'name', which the input of 'find_book' does not have.")
	panics("/books/{id}{?name}", "names 'name', which the input of 'find_book' does not have.")
	panics("/books/{id}{?id}", "names 'id' twice.")
	panics("/books/{id}.json", "has a brace that is not around a whole part.")
	panics("/books{?id", "has a brace that is not around a whole part.")
	sum = rpc.query("sum", schemas.array(schemas.int), schemas.int)
	message = "api.get: 'GET /sum' has no body, and the input of 'sum' has no members, which could be in the query."
	testing.equal(testing.panics(() { api.get("/sum", sum) }), message)
}

a_procedure_has_an_address_without_an_endpoint = () {
	library(() {
		response = http.post(base <> "/who_am_i", "", arrays.of(("Authorization", "Ada")))
		testing.equal((response.status, response.body), (200, "\"Ada\""))
		testing.equal(http.get(base <> "/who_am_i").status, 405)
	})
	odd = rpc.query("books/find all", schemas.int, schemas.int)
	http.fixed(api.handler(arrays.of(rpc.handle(odd, (number) { number + 1 }))), () {
		testing.equal(rpc.call(odd, 1) <- (api.client(base)), 2)
	})
}

an_unknown_answer_is_raised_with_its_status = () {
	answers = (response : http.#Response) {
		http.fixed((_) { response }, () { testing.raises(() { rpc.call(who_am_i, ()) <- (api.client(base)) }) })
	}
	testing.equal(answers(http.text("busy", status = 503)), rpc.#Unexpected(status = 503, message = "busy"))
	// This object could be read as the error of the procedure, whose status is another one.
	testing.equal(answers(http.text("{}", status = 500)), rpc.#Unexpected(status = 500, message = "{}"))
	testing.equal(answers(http.text("{}", status = 401)), #Anonymous())
	testing.equal(answers(http.text("7")), rpc.#Unexpected(status = 200, message = "$: Expected a string, but found an integer."))
	testing.equal(answers(http.text("<html>")), rpc.#Unexpected(status = 200, message = "<html>"))
	unreachable = testing.raises(() { rpc.call(who_am_i, ()) <- (api.client("library") <- (offline)) })
	testing.equal(unreachable, rpc.#Unreachable(message = "'library/who_am_i' is not an address."))
}

offline = http.#Http(
	send    = (request : http.#Request) { raise(http.#InvalidUrl(url = request.url)) },
	receive = [A, N](request : http.#Request, _ : (http.#Response) <- (..N) -> A) { raise(http.#InvalidUrl(url = request.url)) },
	connect = [A, N](request : http.#Request, _ : (http.#Socket) <- (..N) -> A) { raise(http.#InvalidUrl(url = request.url)) },
)

a_subscription_is_a_stream_of_events = () {
	library(() {
		response = http.get(base <> "/books/3/next")
		testing.equal((response.status, http.header(response, "Content-Type")), (200, #Some("text/event-stream")))
		expected = "data: {\"id\":3,\"title\":\"Emma\"}\n\nevent: failure\ndata: {\"error\":{\"$type\":\"NoSuchBook\",\"id\":4},\"status\":404}\n\n"
		testing.equal(http.body_text(response), expected)
		// The input is read before the stream begins.
		testing.equal(http.get(base <> "/books/x/next").status, 400)
	})
	quiet = rpc.subscription("quiet", schemas.nothing, schemas.int)
	with_endpoint(api.get("/quiet", quiet), rpc.publish(quiet, (_, _) { () }), () {
		testing.equal(http.body_text(http.get(base <> "/quiet")), "event: end\ndata: null\n\n")
	})
}

a_stream_that_breaks_off_is_no_end = () {
	count = rpc.subscription("count", schemas.nothing, schemas.int)
	follow = (events : String) {
		seen = states.run(arrays.of[Int](), () <- (state : states.#State[Array[Int]]) {
			http.fixed((_) { http.with_header(http.text(events), "Content-Type", "text/event-stream") }, () {
				testing.raises(() {
					rpc.subscribe(count, (), (number) {
						_ = state.update((before) { arrays.append(before, arrays.of(number)) })
						()
					}) <- (api.client(base))
				})
			})
		})
		seen
	}
	lost = rpc.#Unreachable(message = "The connection was lost before the end of 'count'.")
	testing.equal(follow("data: 1\n\ndata: 2\n\n"), (lost, arrays.of(1, 2)))
	testing.equal(follow("event: later\ndata: 5\n\ndata: x\n\n"), (rpc.#Unexpected(status = 200, message = "x"), arrays.of()))
}

a_document_describes_the_endpoints = () {
	(document, _) = states.run(maps.empty(), () { api.openapi("Library", "1.0", handlers(), endpoints) })
	testing.snapshot(json.stringify(document, indent = "\t") <> "\n", "openapi.json")
}

the_document_says_which_operations_need_a_caller = () {
	public = rpc.query("public", schemas.nothing, schemas.string)
	private = rpc.query("private", schemas.nothing, schemas.string, authenticated = #True())
	handlers = arrays.of(
		rpc.handle(public, (_) { "" }),
		rpc.handle_authenticated(private, () { "Ada" }, (_, name) { name }),
	)
	document = api.openapi("Library", "1.0", handlers)
	member_at = (names : Array[String]) -> Option[Json] {
		arrays.fold(names, #Some(document), (value : Option[Json], name : String) -> Option[Json] {
			options.flat_map(value, (value : Json) { json.get(value, name) })
		})
	}
	testing.equal(member_at(arrays.of("paths", "/private", "post", "security")), #Some(arrays.of(json.object(bearer = arrays.of[String]()))))
	testing.equal(member_at(arrays.of("paths", "/public", "post", "security")), #None())
	testing.equal(
		member_at(arrays.of("components", "securitySchemes", "bearer")),
		#Some(json.object(type = "http", scheme = "bearer")),
	)
}

a_server_answers_with_the_document = () {
	(handler, endpoint) = named("/a")
	document = api.openapi("Library", "1.0", arrays.of(handler), arrays.of(endpoint))
	http.fixed(api.described("Library", "1.0", arrays.of(handler), arrays.of(endpoint)), () {
		testing.equal(json.parse(http.body_text(http.get("/openapi.json"))), document)
		testing.equal(http.get("/a").body, "\"/a\"")
	})
}
