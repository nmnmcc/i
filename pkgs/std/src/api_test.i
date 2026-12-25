// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/api,
	std/arrays,
	(show) = std/core,
	(raise) = std/failures,
	std/http,
	std/json,
	std/maps,
	(#None, #Some, Option) = std/options,
	std/schema,
	std/states,
	std/strings,
	std/testing,
)

(
	a_client_calls_what_a_server_answers,
	every_value_comes_through_the_address,
	a_value_cannot_lead_to_another_address,
	a_request_that_does_not_fit_is_refused,
	a_path_chooses_the_most_specific_route,
	a_route_answers_its_method,
	routes_that_conflict_stop_the_program,
	an_unknown_answer_is_raised_with_its_status,
	a_document_describes_the_routes,
	a_route_answers_with_the_document,
	every_kind_of_value_comes_through,
)

#Book = (id = Int, title = String)
#NoSuchBook = (id = Int)
#TitleTaken = (title = String)
#Anonymous = ()

book = @schema.of(#Book(id = schema.int, title = schema.string |> schema.min_length(1)))
draft = @schema.of((title = schema.string |> schema.min_length(1)))
missing = @schema.of(#NoSuchBook(id = schema.int))
refused = @schema.of(#NoSuchBook(id = schema.int), #TitleTaken(title = schema.string))

get_book = api.get("/books/{id}", book)
	|> api.parameters(@schema.of((id = schema.int)))
	|> api.failing(missing, status = 404)
	|> api.summary("One book")

list_books = api.get("/books", schema.array(book))
	|> api.parameters(@schema.of((
		title = schema.optional(schema.string),
		tag   = schema.default(schema.array(schema.string), arrays.of()),
	)))

add_book = api.post("/books", draft, book)
	|> api.status(201)
	|> api.failing(refused, statuses = arrays.of(("TitleTaken", 409), ("NoSuchBook", 404)))

remove_book = api.delete("/books/{id}", schema.nothing) |> api.parameters(@schema.of((id = schema.int)))

whoami = api.get("/whoami", schema.string) |> api.failing(@schema.of(#Anonymous()), status = 401)

Books = states.#State[maps.#Map[Int, String]]

routes = () <- (books : Books) {
	arrays.of(
		api.handle(get_book, (found, _) {
			maps.get(books.get(), found.id)
			|> (#Some(title)) { #Book(id = found.id, title = title) }
			 & (#None()) { raise(#NoSuchBook(id = found.id)) }
		}),
		api.handle(list_books, (found, _) {
			maps.to_array(books.get())
			|> arrays.map((pair : (Int, String)) -> #Book { #Book(id = pair.0, title = pair.1) })
			|> arrays.filter((each : #Book) -> Bool {
				found.title |> (#Some(part)) { strings.contains(each.title, part) } & (#None()) { #True() }
			})
		}),
		api.handle(add_book, (_, content) {
			arrays.contains(maps.values(books.get()), content.title)
			|> (#True()) { raise(#TitleTaken(title = content.title)) }
			 & (#False()) {
				id = maps.size(books.get()) + 1
				_ = books.update((before) { maps.insert(before, id, content.title) })
				#Book(id = id, title = content.title)
			 }
		}),
		api.handle(remove_book, (found, _) {
			_ = books.update((before) { maps.remove(before, found.id) })
			()
		}),
		api.handle(whoami, (_, _) <- (message : http.#Request) {
			http.header(message, "Authorization") |> (#Some(name)) { name } & (#None()) { raise(#Anonymous()) }
		}),
	)
}

// Runs 'body' with a library that has no books yet.
library = [E](body : () <- (http.#Http, #Fail[E]) -> ()) -> () {
	_ = states.run(maps.empty(), () { http.fixed(api.router(..routes()), body) })
	()
}

base = "http://library"

a_client_calls_what_a_server_answers = () {
	library(() <- (client : http.#Http) {
		emma = api.call(add_book, base, (), (title = "Emma"))
		testing.equal(emma, #Book(id = 1, title = "Emma"))
		dune = api.call(add_book, base, (), (title = "Dune & more/é"))
		testing.equal(api.call(get_book, base, (id = 2), ()), dune)
		testing.equal(api.call(list_books, base, (title = #None(), tag = arrays.of()), ()), arrays.of(emma, dune))
		found = api.call(list_books, base, (title = #Some("Dune"), tag = arrays.of("a", "b")), ())
		testing.equal(found, arrays.of(dune))
		testing.equal(api.call(remove_book, base, (id = 1), ()), ())
		// The client raises the error of the endpoint that the handler raised.
		testing.equal(testing.raises(() { api.call(get_book, base, (id = 1), ()) }), #NoSuchBook(id = 1))
		taken = testing.raises(() { api.call(add_book, base, (), (title = "Dune & more/é")) })
		testing.equal(taken, #TitleTaken(title = "Dune & more/é"))
		testing.equal(testing.raises(() { api.call(whoami, base, (), ()) }), #Anonymous())
		signed = http.map_request(client, (message) { http.with_header(message, "Authorization", "Ada") })
		testing.equal(api.call(whoami, base, (), ()) <- (signed), "Ada")
	})
}

every_value_comes_through_the_address = () {
	echo = api.get("/echo/{word}/{number}", schema.anything)
		|> api.parameters(@schema.of((
			word   = schema.string,
			number = schema.float,
			tags   = schema.array(schema.string),
			pair   = @schema.of((schema.int, schema.bool)),
			limit  = schema.optional(schema.int),
			state  = schema.default(schema.one_of("new", "used"), "new"),
		)))
	handler = api.router(api.handle(echo, (found, _) { show(found) }))
	given = (
		word   = "a/b c,d?#é+%",
		number = -1.5e-7,
		tags   = arrays.of("x,y", "z&=", ""),
		pair   = (3, #True()),
		limit  = #Some(3),
		state  = "used",
	)
	least = (word = " ", number = 1.0, tags = arrays.of(), pair = (0, #False()), limit = #None(), state = "new")
	http.fixed(handler, () {
		testing.equal(api.call(echo, base, given, ()), show(given))
		testing.equal(api.call(echo, base, least, ()), show(least))
		// What the address does not say is what the schema says of it.
		found = http.body_text(http.get(base <> "/echo/%20/1?pair=0&pair=false&tags"))
		testing.equal(json.parse(found), show((word = " ", number = 1.0, tags = arrays.of(""), pair = (0, #False()), limit = #None(), state = "new")))
	})
}

a_value_cannot_lead_to_another_address = () {
	remove = api.delete("/books/{name}/notes", schema.nothing) |> api.parameters(@schema.of((name = schema.string)))
	http.fixed((message : http.#Request) { http.text(http.path(message), status = 500) }, () {
		testing.each(arrays.of("", ".", ".."), (name : String) {
			raised = testing.raises(() { api.call(remove, base, (name = name), ()) })
			testing.equal(raised, http.#InvalidUrl(url = "http://library/books/" <> name <> "/notes"))
		})
		raised = testing.raises(() { api.call(remove, base, (name = "../a"), ()) })
		testing.equal(raised, http.#Status(status = 500, body = "/books/..%2Fa/notes"))
	})
}

a_request_that_does_not_fit_is_refused = () {
	// The places and the messages of the issues.
	issues = (response : http.#Response) {
		testing.equal(response.status, 400)
		one = @schema.of((path = schema.string, message = schema.string))
		schema.parse(@schema.of((issues = schema.array(one))), http.body_text(response)).issues
		|> arrays.map((found) { found.path <> ": " <> found.message })
	}
	library(() {
		testing.equal(issues(http.get(base <> "/books/abc")), arrays.of("$.id: Expected an integer, but found a string."))
		testing.equal(issues(http.post(base <> "/books", "{\"title\": \"\"}")), arrays.of("$.title: Expected at least 1 character."))
		testing.equal(issues(http.post(base <> "/books", "{}")), arrays.of("$.title: This member is required."))
		broken = issues(http.post(base <> "/books", "no"))
		testing.equal((arrays.length(broken), strings.starts_with(arrays.at(broken, 0), "$: Expected JSON: ")), (1, #True()))
	})
}

// An endpoint that answers with its own name.
named = (name : String) { api.handle(api.get(name, schema.string), (_, _) { name }) }

word = (path : String) {
	endpoint = api.get(path, schema.string) |> api.parameters(@schema.of((word = schema.string)))
	api.handle(endpoint, (found, _) { found.word })
}

a_path_chooses_the_most_specific_route = () {
	handler = api.router(word("/{word}"), named("/a/b"), word("/a/{word}"), named("/"), named("/a"))
	http.fixed(handler, () {
		answer = (path : String) { http.fetch(path, schema.string) }
		found = arrays.map(arrays.of("/", "/a", "/x%2Fy", "/a/b", "/a/c", "//a//b/"), answer)
		testing.equal(found, arrays.of("/", "/a", "x/y", "/a/b", "c", "/a/b"))
		testing.equal(http.get("/a/b/c").status, 404)
	})
}

a_route_answers_its_method = () {
	library(() {
		wrong = http.put(base <> "/books", "")
		testing.equal((wrong.status, http.header(wrong, "Allow")), (405, #Some("GET, HEAD, POST")))
		testing.equal(http.put(base <> "/nothing", "").status, 404)
		head = http.send(http.request("HEAD", base <> "/books"))
		testing.equal((head.status, head.body), (200, ""))
	})
}

routes_that_conflict_stop_the_program = () {
	conflict = (one : String, other : String) -> String {
		"api: 'GET " <> one <> "' and 'GET " <> other <> "' answer the same request, and neither is more specific."
	}
	testing.equal(testing.panics(() { api.router(named("/a"), named("//a/")) }), conflict("/a", "//a/"))
	testing.equal(testing.panics(() { api.router(word("/a/{word}"), word("/{word}/b")) }), conflict("/a/{word}", "/{word}/b"))
	unknown = "api: the parameters of 'GET /{id}' do not have 'id'."
	testing.equal(testing.panics(() { api.router(named("/{id}")) }), unknown)
	http.fixed(api.router(), () {
		testing.equal(testing.panics(() { api.call(api.get("/{id}", schema.string), base, (), ()) }), unknown)
	})
}

an_unknown_answer_is_raised_with_its_status = () {
	answers = (response : http.#Response) {
		http.fixed((_) { response }, () { testing.raises(() { api.call(whoami, base, (), ()) }) })
	}
	testing.equal(answers(http.text("busy", status = 503)), http.#Status(status = 503, body = "busy"))
	// This object could be read as the error of the endpoint, whose status is another one.
	testing.equal(answers(http.text("{}", status = 500)), http.#Status(status = 500, body = "{}"))
	testing.equal(answers(http.text("{}", status = 401)), #Anonymous())
	testing.equal(answers(http.text("7")) |> (schema.#Invalid(issues)) { schema.report(issues) } & (_) { "" }, "$: Expected a string, but found an integer.")
}

// The value at a place of a JSON document.
at = (document : json.Json, path : Array[String]) -> Option[json.Json] {
	arrays.fold(path, #Some(document), (found : Option[json.Json], name : String) -> Option[json.Json] {
		options.bind(found, (inside) { json.get(inside, name) })
	})
}

typed = (kind : String) -> json.Json { json.object(("type", kind)) }

a_document_describes_the_routes = () {
	(document, _) = states.run(maps.empty(), () { api.openapi("Library", "1.0", ..routes()) })
	testing.equal(at(document, arrays.of("openapi")), #Some("3.1.0"))
	testing.equal(at(document, arrays.of("info")), #Some(json.object(("title", "Library"), ("version", "1.0"))))
	defined = at(document, arrays.of("components", "schemas")) |> (#Some(all : maps.#Map[String, json.Json])) { maps.keys(all) } & (_) { arrays.of() }
	testing.equal(defined, arrays.of("Anonymous", "Book", "NoSuchBook"))
	content = (schema : json.Json) -> json.Json { json.object(("application/json", json.object(("schema", schema)))) }
	reference = (name : String) -> json.Json { json.object(("$ref", "#/components/schemas/" <> name)) }
	testing.equal(
		at(document, arrays.of("paths", "/books/{id}", "get")),
		#Some(json.object(
			("summary", "One book"),
			("parameters", arrays.of(json.object(("name", "id"), ("in", "path"), ("required", #True()), ("schema", typed("integer"))))),
			("responses", json.object(
				("200", json.object(("description", "Success."), ("content", content(reference("Book"))))),
				("400", json.object(("description", "The request is not valid."))),
				("404", json.object(("description", "An error."), ("content", content(reference("NoSuchBook"))))),
			)),
		)),
	)
	added = arrays.of("paths", "/books", "post")
	testing.equal(at(document, arrays.append(added, arrays.of("requestBody", "required"))), #Some(#True()))
	statuses = at(document, arrays.append(added, arrays.of("responses")))
		|> (#Some(all : maps.#Map[String, json.Json])) { maps.keys(all) }
		 & (_) { arrays.of() }
	testing.equal(statuses, arrays.of("201", "400", "404", "409"))
	// Nothing in a query has to be given if it is optional, has a default, or is a sequence.
	listed = at(document, arrays.of("paths", "/books", "get", "parameters"))
		|> (#Some(all : Array[json.Json])) { arrays.map(all, (one) { at(one, arrays.of("required")) }) }
		 & (_) { arrays.of() }
	testing.equal(listed, arrays.of(#Some(#False()), #Some(#False())))
	testing.equal(
		at(document, arrays.of("paths", "/books/{id}", "delete", "responses", "204")),
		#Some(json.object(("description", "Success."))),
	)
}

a_route_answers_with_the_document = () {
	_ = states.run(maps.empty(), () {
		document = api.openapi("Library", "1.0", ..routes())
		handler = api.router(..routes(), api.described("Library", "1.0", ..routes()))
		http.fixed(handler, () {
			testing.equal(json.parse(http.body_text(http.get("/openapi.json"))), document)
		})
	})
	()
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
	))
	echo = api.post("/echo/{word}/{number}", schema.anything, fields) |> api.parameters(fields)
	handler = api.router(api.handle(echo, (found, _) { found }))
	http.fixed(handler, () {
		testing.property(@schema.of((fields, schema.anything)), ((given, body)) {
			given.word == "." || given.word == ".." |> (#True()) { testing.skip("It has no address.") } & (#False()) { () }
			testing.equal(api.call(echo, base, given, body), given)
		})
	})
}
