// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/collections/maps,
	std/concurrency/states,
	(show) = std/core,
	(Json) = std/data/json,
	std/data/schema,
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

book = @schema.of(#Book(id = schema.int, title = schema.string |> schema.min_length(1)))
numbered = @schema.of((id = schema.int))
missing = rpc.errors(@schema.of(#NoSuchBook(id = schema.int)), status = 404)

refused = rpc.errors(
	@schema.of(#NoSuchBook(id = schema.int), #TitleTaken(title = schema.string)),
	statuses = arrays.of(("TitleTaken", 409), ("NoSuchBook", 404)),
)

find_book = rpc.query("find_book", numbered, book, missing, summary = "One book")

find_books = rpc.query(
	"find_books",
	@schema.of((
		title = schema.optional(schema.string),
		tag   = schema.default(schema.array(schema.string), arrays.of()),
	)),
	schema.array(book),
)

add_book = rpc.mutation("add_book", @schema.of((title = schema.string |> schema.min_length(1))), book, refused)

remove_book = rpc.mutation("remove_book", numbered, schema.nothing)

who_am_i = rpc.query("who_am_i", schema.nothing, schema.string, rpc.errors(@schema.of(#Anonymous()), status = 401))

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
		rpc.handle(find_book, (given) {
			maps.get(books.get(), given.id)
			|> (#Some(title)) { #Book(id = given.id, title = title) }
			 & (#None()) { raise(#NoSuchBook(id = given.id)) }
		}),
		rpc.handle(find_books, (given) {
			maps.to_array(books.get())
			|> arrays.map((pair : (Int, String)) -> #Book { #Book(id = pair.0, title = pair.1) })
			|> arrays.filter((each : #Book) {
				given.title |> (#Some(part)) { strings.contains(each.title, part) } & (#None()) { #True() }
			})
		}),
		rpc.handle(add_book, (given) {
			arrays.contains(maps.values(books.get()), given.title)
			|> (#True()) { raise(#TitleTaken(title = given.title)) }
			 & (#False()) {
				id = maps.size(books.get()) + 1
				_ = books.update((before) { maps.insert(before, id, given.title) })
				#Book(id = id, title = given.title)
			 }
		}),
		rpc.handle(remove_book, (given) {
			_ = books.update((before) { maps.remove(before, given.id) })
			()
		}),
		rpc.handle(who_am_i, (_) <- (visitor : #Visitor) {
			visitor.name |> (#Some(name)) { name } & (#None()) { raise(#Anonymous()) }
		}),
		rpc.publish(new_books, (given, send) {
			send(#Book(id = given.id, title = "Emma"))
			raise(#NoSuchBook(id = given.id + 1))
		}),
	)
}

// Runs 'body' with a library that has no books yet. Who calls is in a header.
library = [E](body : () <- (http.#Http, rpc.#Remote, #Fail[E]) -> ()) -> () {
	_ = states.run(maps.empty(), () {
		answer = api.router(handlers(), endpoints)
		named = (message : http.#Request) { answer(message) <- (#Visitor(name = http.header(message, "Authorization"))) }
		http.fixed(named, () { body() <- (api.client(base, endpoints)) })
	})
	()
}

base = "http://library"

http_carries_every_call = () {
	protocols.verify((handlers, body) { http.fixed(api.router(handlers), () { body(api.client(base)) }) })
}

http_carries_who_calls = () {
	protocols.verify_callers((handlers, token, body) {
		http.fixed(api.router(handlers), () <- (client : http.#Http) { body(api.client(base)) <- (http.authorized(client, token)) })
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
		signed = http.map_request(client, (message) { http.with_header(message, "Authorization", "Ada") })
		remote = api.client(base, endpoints) <- (signed)
		testing.equal(rpc.call(who_am_i, ()) <- (remote), "Ada")
	})
}

// Runs 'body' with a procedure at one endpoint.
at = [N](
	endpoint : api.#Endpoint,
	handler  : rpc.#Handler[()],
	body     : () <- (..N, http.#Http, rpc.#Remote) -> (),
) -> () {
	http.fixed(api.router(arrays.of(handler), arrays.of(endpoint)), () {
		body() <- (api.client(base, arrays.of(endpoint)))
	})
}

every_value_comes_through_the_address = () {
	given = @schema.of((
		word   = schema.string,
		number = schema.float,
		tags   = schema.array(schema.string),
		pair   = @schema.of((schema.int, schema.bool)),
		limit  = schema.optional(schema.int),
		state  = schema.default(schema.one_of("new", "used"), "new"),
	))
	echo = rpc.query("echo", given, given)
	most = (
		word   = "a/b c,d?#é+%",
		number = -1.5e-7,
		tags   = arrays.of("x,y", "z&=", ""),
		pair   = (3, #True()),
		limit  = #Some(3),
		state  = "used",
	)
	least = (word = " ", number = 1.0, tags = arrays.of(), pair = (0, #False()), limit = #None(), state = "new")
	at(api.get("/echo/{word}/{number}", echo), rpc.handle(echo, (given) { given }), () {
		testing.equal(rpc.call(echo, most), most)
		testing.equal(rpc.call(echo, least), least)
		// What the address does not say is what the schema says of it.
		found = http.fetch(base <> "/echo/%20/1?pair=0&pair=false&tags", given)
		testing.equal(found, (word = " ", number = 1.0, tags = arrays.of(""), pair = (0, #False()), limit = #None(), state = "new"))
	})
}

every_kind_of_value_comes_through = () {
	fields = @schema.of((
		word    = schema.string |> schema.min_length(1),
		number  = schema.int,
		ratio   = schema.float,
		flag    = schema.bool,
		tags    = schema.array(schema.string),
		numbers = schema.array(schema.int),
		pair    = @schema.of((schema.string, schema.int)),
		limit   = schema.optional(schema.int),
		data    = schema.bytes,
		other   = schema.array(book),
	))
	echo = rpc.query("echo", fields, fields)
	testing.each(arrays.of("get", "post", "post with a query"), (method) {
		endpoint = method
			|> ("get") { api.get("/echo/{word}/{number}", echo) }
			 & ("post") { api.post("/echo/{word}/{number}", echo) }
			 & (_) { api.post("/echo/{word}/{number}{?ratio,flag,tags,pair,limit,data}", echo) }
		at(endpoint, rpc.handle(echo, (given) { given }), () {
			testing.property(fields, (given) {
				given.word == "." || given.word == ".." |> (#True()) { testing.skip("It has no address.") } & (#False()) { () }
				testing.equal(rpc.call(echo, given), given)
			})
		})
	})
}

a_member_is_where_the_path_says = () {
	given = @schema.of((id = schema.int, title = schema.string, tags = schema.array(schema.string), note = schema.optional(schema.string)))
	change = rpc.mutation("change", given, schema.nothing)
	value = (id = 7, title = "Emma", tags = arrays.of("a", "b"), note = #None())
	sent = (endpoint : api.#Endpoint) {
		answer = (message : http.#Request) {
			http.text(message.method <> " " <> message.url <> " " <> http.body_text(message), status = 500)
		}
		raised = http.fixed(answer, () {
			testing.raises(() { rpc.call(change, value) <- (api.client(base <> "/v1/", arrays.of(endpoint))) })
		})
		raised |> (rpc.#Unexpected(message, ..)) { strings.replace(message, base, "") } & (other) { show(other) }
	}
	testing.equal(sent(api.put("/books/{id}", change)), "PUT /v1/books/7 {\"tags\":[\"a\",\"b\"],\"title\":\"Emma\"}")
	testing.equal(sent(api.patch("books/{id}{?title,note}", change)), "PATCH /v1/books/7?title=Emma {\"tags\":[\"a\",\"b\"]}")
	testing.equal(sent(api.delete("/books/{id}/{title}/", change)), "DELETE /v1/books/7/Emma?tags=a&tags=b ")
	testing.equal(sent(api.post("/books{?id}", change, body = "tags")), "POST /v1/books?id=7&title=Emma [\"a\",\"b\"]")
}

a_member_can_be_the_body = () {
	given = @schema.of((name = schema.string, page = schema.string, draft = schema.default(schema.bool, #False())))
	save = rpc.mutation("save", given, given)
	at(api.put("/pages/{name}", save, body = "page"), rpc.handle(save, (given) { given }), () {
		value = (name = "a b", page = "Hello \"you\"", draft = #True())
		testing.equal(rpc.call(save, value), value)
		wrong = http.put(base <> "/pages/a", "{", arrays.of(("Content-Type", "application/json")))
		testing.check(strings.contains(http.body_text(wrong), "$.page"), http.body_text(wrong))
	})
}

a_value_cannot_lead_to_another_address = () {
	remove = rpc.mutation("remove", @schema.of((name = schema.string)), schema.nothing)
	http.fixed((message : http.#Request) { http.text(http.path(message), status = 500) }, () {
		called = (name : String) {
			testing.raises(() { rpc.call(remove, (name = name)) <- (api.client(base, arrays.of(api.delete("/books/{name}/notes", remove)))) })
		}
		testing.each(arrays.of("", ".", ".."), (name : String) {
			issue = schema.#Issue(path = "$.name", message = "'" <> name <> "' cannot be a part of a path.")
			testing.equal(called(name), schema.#Invalid(issues = arrays.of(issue)))
		})
		testing.equal(called("../a"), rpc.#Unexpected(status = 500, message = "/books/..%2Fa/notes"))
	})
}

a_request_that_does_not_fit_is_refused = () {
	// The places and the messages of the issues.
	issues = (response : http.#Response) {
		testing.equal((response.status, http.header(response, "Content-Type")), (400, #Some("application/problem+json")))
		one = @schema.of((path = schema.string, message = schema.string))
		problem = schema.parse(@schema.of((status = schema.int, issues = schema.array(one))), http.body_text(response))
		arrays.map(problem.issues, (found) { found.path <> ": " <> found.message })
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
		broken = added("no")
		testing.equal((arrays.length(broken), strings.starts_with(arrays.at(broken, 0), "$: Expected JSON: ")), (1, #True()))
		// A page of another site can send this without asking.
		testing.equal(http.post(base <> "/books", "{\"title\": \"a\"}", arrays.of(("Content-Type", "text/plain"))).status, 415)
	})
}

// A procedure that answers with its own path.
named = (path : String) {
	procedure = rpc.query(path, schema.nothing, schema.string)
	(rpc.handle(procedure, (_) { path }), api.get(path, procedure))
}

word = (path : String) {
	procedure = rpc.query(path, @schema.of((word = schema.string)), schema.string)
	(rpc.handle(procedure, (given) { given.word }), api.get(path, procedure))
}

of_both = (..pairs : (rpc.#Handler[()], api.#Endpoint)) {
	all = arrays.of(..pairs)
	api.router(arrays.map(all, (pair) { pair.0 }), arrays.map(all, (pair) { pair.1 }))
}

a_path_chooses_the_most_specific_endpoint = () {
	handler = of_both(word("/{word}"), named("/a/b"), word("/a/{word}"), named("/"), named("/a"), named("/a%20b/c"), word("/{word}/c/d"))
	http.fixed(handler, () {
		answer = (path : String) { http.fetch(path, schema.string) }
		found = arrays.map(arrays.of("/", "/a", "/x%2Fy", "/a/b", "/a/c", "//a//b/", "/a b/c", "/a/c/d"), answer)
		testing.equal(found, arrays.of("/", "/a", "x/y", "/a/b", "c", "/a/b", "/a%20b/c", "a"))
		testing.equal(http.get("/a/b/c").status, 404)
	})
}

an_endpoint_answers_its_method = () {
	library(() <- (client : http.#Http) {
		wrong = http.put(base <> "/books", "")
		testing.equal((wrong.status, http.header(wrong, "Allow")), (405, #Some("GET, HEAD, POST")))
		testing.equal(http.put(base <> "/nothing", "").status, 404)
		head = client.send(http.request("HEAD", base <> "/books"))
		testing.equal((head.status, head.body), (200, ""))
	})
}

endpoints_that_conflict_stop_the_program = () {
	conflict = (one : String, other : String) -> String {
		"api: 'GET " <> one <> "' and 'GET " <> other <> "' answer the same request, and neither is more specific."
	}
	testing.equal(testing.panics(() { of_both(named("/a"), named("//a/")) }), conflict("/a", "/a"))
	testing.equal(testing.panics(() { of_both(word("/a/{word}"), word("/{word}/b")) }), conflict("/a/{word}", "/{word}/b"))
	testing.equal(testing.panics(() { api.router(arrays.of(named("/a").0, named("/a").0)) }), "rpc: there are two handlers for '/a'.")
	testing.equal(testing.panics(() { api.router(arrays.of[rpc.#Handler[()]](), endpoints) }), "api: nothing handles 'find_book' of 'GET /books/{id}'.")
}

an_endpoint_that_cannot_work_stops_the_program = () {
	panics = (path : String, message : String) {
		testing.equal(testing.panics(() { api.get(path, find_book) }), "api: 'GET " <> path <> "' " <> message)
	}
	panics("/books/{name}", "names 'name', which the input of 'find_book' does not have.")
	panics("/books/{id}{?name}", "names 'name', which the input of 'find_book' does not have.")
	panics("/books/{id}{?id}", "names 'id' twice.")
	panics("/books/{id}.json", "has a brace that is not around a whole part.")
	panics("/books{?id", "has a brace that is not around a whole part.")
	sum = rpc.query("sum", schema.array(schema.int), schema.int)
	message = "api: 'GET /sum' has no body, and the input of 'sum' has no members, which could be in the query."
	testing.equal(testing.panics(() { api.get("/sum", sum) }), message)
}

a_procedure_has_an_address_without_an_endpoint = () {
	library(() {
		response = http.post(base <> "/who_am_i", "", arrays.of(("Authorization", "Ada")))
		testing.equal((response.status, response.body), (200, "\"Ada\""))
		testing.equal(http.get(base <> "/who_am_i").status, 405)
	})
	odd = rpc.query("books/find all", schema.int, schema.int)
	http.fixed(api.router(arrays.of(rpc.handle(odd, (number) { number + 1 }))), () {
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
	send    = (message : http.#Request) { raise(http.#InvalidUrl(url = message.url)) },
	receive = [A, N](message : http.#Request, _ : (http.#Response) <- (..N) -> A) { raise(http.#InvalidUrl(url = message.url)) },
	connect = [A, N](message : http.#Request, _ : (http.#Socket) <- (..N) -> A) { raise(http.#InvalidUrl(url = message.url)) },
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
	quiet = rpc.subscription("quiet", schema.nothing, schema.int)
	at(api.get("/quiet", quiet), rpc.publish(quiet, (_, _) { () }), () {
		testing.equal(http.body_text(http.get(base <> "/quiet")), "event: end\ndata: null\n\n")
	})
}

a_stream_that_breaks_off_is_no_end = () {
	count = rpc.subscription("count", schema.nothing, schema.int)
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
	public = rpc.query("public", schema.nothing, schema.string)
	private = rpc.query("private", schema.nothing, schema.string, authenticated = #True())
	handlers = arrays.of(
		rpc.handle(public, (_) { "" }),
		rpc.handle_authenticated(private, () { "Ada" }, (_, name) { name }),
	)
	document = api.openapi("Library", "1.0", handlers)
	found = (names : Array[String]) -> Option[Json] {
		arrays.fold(names, #Some(document), (value : Option[Json], name : String) -> Option[Json] {
			options.bind(value, (value : Json) { json.get(value, name) })
		})
	}
	testing.equal(found(arrays.of("paths", "/private", "post", "security")), #Some(arrays.of(json.object(bearer = arrays.of[String]()))))
	testing.equal(found(arrays.of("paths", "/public", "post", "security")), #None())
	testing.equal(
		found(arrays.of("components", "securitySchemes", "bearer")),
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
