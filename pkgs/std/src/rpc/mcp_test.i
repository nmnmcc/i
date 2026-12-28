// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/collections/maps,
	std/concurrency/queues,
	(ensure) = std/concurrency/scopes,
	std/concurrency/tasks,
	std/concurrency/topics,
	(bound, if, show) = std/core,
	std/data/encoding,
	(Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(raise) = std/failures,
	(#Http) = std/http,
	(#None, #Some, Option) = std/options,
	std/rpc,
	std/rpc/json_rpc/peers,
	std/rpc/mcp,
	std/rpc/mcp/client,
	std/rpc/protocols,
	(#Console) = std/system/console,
	std/system/time,
	std/testing,
)

(
	http_carries_every_call,
	a_channel_carries_every_call,
	a_tool_knows_who_calls_it,
	a_server_says_what_it_offers,
	a_result_has_contents,
	a_link_says_only_what_is_known_of_it,
	a_resource_has_an_address,
	a_prompt_is_a_beginning,
	an_argument_has_suggestions,
	a_handler_can_ask,
	questions_can_be_asked_together,
	a_question_needs_a_capability,
	a_question_of_your_own_says_what_it_needs,
	what_a_client_keeps_is_signed,
	a_handler_tells_how_far_it_is,
	a_client_hears_what_changes,
	an_older_client_is_answered,
	a_request_says_what_it_follows,
	headers_repeat_the_request,
	a_header_can_repeat_an_argument,
	a_page_of_another_site_is_refused,
	what_a_handler_prints_is_no_message,
	a_description_that_cannot_be_right_stops_the_program,
	a_list_of_several_pages_is_read_to_its_end,
	an_answer_that_is_not_json_is_a_failure,
)

address = "http://library/mcp"

// over_http runs 'body' with a connection over HTTP to a server.
over_http = [A, N, M](
	server     : mcp.#Server[(..N, mcp.#Client, rpc.#Caller)],
	body       : (client.#Connection) <- (..M) -> A,
	respondent : client.#Respondent = client.nobody,
) -> A {
	talk = bound(body)
	http.fixed(mcp.handler(server), () { talk(client.connect(address, "test", "1.0.0", respondent)) })
}

// over_channel runs 'body' with a connection over a channel to a server.
over_channel = [A, N, M](
	server     : mcp.#Server[(..N, mcp.#Client)],
	body       : (client.#Connection) <- (..M) -> A,
	respondent : client.#Respondent = client.nobody,
) -> A {
	(near, far, close) = peers.pair()
	(_, result) = tasks.both(
		() { mcp.serve(server, far) },
		() { ensure(() { client.over(near, "test", "1.0.0", body, respondent) }, close) },
	)
	result
}

http_carries_every_call = () {
	protocols.verify((handlers, body) {
		over_http(mcp.server("test", "1.0.0", handlers), (connection) { body(client.remote(connection)) })
	})
}

a_channel_carries_every_call = () {
	protocols.verify((handlers, body) {
		over_channel(mcp.server("test", "1.0.0", handlers), (connection) { body(client.remote(connection)) })
	})
}

// ---- A library ----

#NoSuchBook = (id = Int)
#Book = (id = Int, title = String)

book = @schemas.of(#Book(id = schemas.int, title = schemas.string |> schemas.describe("As on the cover")))
one_book = @schemas.of((id = schemas.int |> schemas.describe("The number in the catalog")))
missing = rpc.errors(@schemas.of(#NoSuchBook(id = schemas.int)), arrays.of(("NoSuchBook", 404)))

find_book = rpc.query("find_book", one_book, book, missing, "Finds a book by its number.")
burn_book = rpc.mutation("burn_book", one_book, schemas.nothing, missing, "Burns a book.")
cover = rpc.query("cover", one_book, schemas.bytes, missing)
count_books = rpc.query("count_books", schemas.nothing, schemas.int)
say = rpc.query("say", schemas.string, schemas.string)
pages = rpc.subscription("pages", one_book, mcp.content)

review = rpc.query(
	"review",
	@schemas.of((title = schemas.string, tone = schemas.optional(schemas.one_of("kind", "harsh")))),
	schemas.string,
	summary = "Begins a review.",
)

lookup = (id : Int) { @if(id == 1, #Book(id = 1, title = "Emma"), raise(#NoSuchBook(id = id))) }

handlers = arrays.of(
	rpc.handle(find_book, (input) { lookup(input.id) }),
	rpc.handle(burn_book, (input) {
		_ = lookup(input.id)
		()
	}),
	rpc.handle(cover, (_) { encoding.to_utf8("png") }),
	rpc.handle(count_books, (_) { 2 }),
	rpc.handle(say, (word) { word <> "!" }),
	rpc.publish(pages, (_, send) {
		send(mcp.#Text(text = "one"))
		send(mcp.#Image(data = encoding.to_utf8("two"), media_type = "image/png"))
	}),
	rpc.handle(review, (input) {
		"Review '" <> input.title <> "', and be " <> options.default_value(input.tone, "fair") <> "."
	}),
)

places = arrays.of(
	mcp.resource("books://{id}", find_book),
	mcp.resource("books://{id}/cover", cover, media_type = "image/png"),
	mcp.resource("books://count", count_books, title = "How many", fresh_for = time.seconds(10)),
	mcp.prompt(review),
)

tools = arrays.of(mcp.tool(burn_book, title = "Burn a book", idempotent = #True()), mcp.tool(find_book))

library = mcp.server(
	"library",
	"1.0.0",
	handlers,
	arrays.append(tools, places),
	instructions = "Ask for one book at a time.",
)

#Unknown = ()

whoami = rpc.query("whoami", schemas.nothing, schemas.string, rpc.errors(@schemas.of[#Unknown](), status = 401), authenticated = #True())

a_tool_knows_who_calls_it = () {
	authenticate = () { rpc.token() |> (#Some("sesame")) { "Ada" } & (_) { raise(#Unknown()) } }
	server = mcp.server("test", "1", arrays.of(rpc.handle_authenticated(whoami, authenticate, (_, name) { name })))
	called_with = (token : String) {
		http.fixed(mcp.handler(server), () <- (network : http.#Http) {
			calling = () <- (_ : http.#Http) {
				connection = client.connect(address, "test", "1.0.0")
				result = client.call(connection, tool_of(connection, "whoami"), json.object())
				(result.failed, result.contents)
			}
			calling() <- (http.authorized(network, token))
		})
	}
	testing.equal(called_with("sesame"), (#False(), arrays.of(mcp.#Text(text = "Ada"))))
	testing.equal(called_with("guess"), (#True(), arrays.of(mcp.#Text(text = "#Unknown()"))))
}

a_server_says_what_it_offers = () {
	lists = arrays.of("server/discover", "tools/list", "resources/list", "resources/templates/list", "prompts/list")
	over_http(library, (connection) {
		answers = arrays.map(lists, (method) -> (String, Json) { (method, client.request(connection, method)) })
		testing.snapshot(json.stringify(maps.from_array(answers), "\t") <> "\n", "mcp.json")
		discovered = client.discover(connection)
		testing.equal((discovered.name, discovered.version), ("library", "1.0.0"))
		testing.raises(() { client.request(connection, "tools/list", json.object(cursor = "x")) })
		|> (schemas.#Invalid(issues)) { testing.equal(arrays.at(issues, 0).message, "There is no such cursor.") }
		 & (other) { testing.fail("Expected '#Invalid', but got " <> show(other) <> ".") }
	})
}

tool_of = (connection : client.#Connection, name : String) {
	options.or_panic(arrays.find(client.tools(connection), (tool) { tool.name == name }))
}

a_result_has_contents = () {
	over_http(library, (connection) {
		call_tool = (name : String, arguments : Json) { client.call(connection, tool_of(connection, name), arguments) }
		one = json.object(id = 1)
		testing.equal(call_tool("say", json.object(value = "hi")).contents, arrays.of(mcp.#Text(text = "hi!")))
		emma = call_tool("find_book", one)
		testing.equal(emma.data, #Some(json.object(id = 1, title = "Emma")))
		testing.equal(emma.contents, arrays.of(mcp.#Text(text = "{\"id\":1,\"title\":\"Emma\"}")))
		testing.equal(
			call_tool("pages", one).contents,
			arrays.of(mcp.#Text(text = "one"), mcp.#Image(data = encoding.to_utf8("two"), media_type = "image/png")),
		)
		testing.equal(call_tool("burn_book", one).contents, arrays.of())
		// A tool that fails says why, so that a model can do better.
		failed = call_tool("find_book", json.object(id = 7))
		testing.equal((failed.failed, failed.contents), (#True(), arrays.of(mcp.#Text(text = "#NoSuchBook(id = 7)"))))
		wrong = call_tool("find_book", json.object(id = "x"))
		testing.equal(
			(wrong.failed, wrong.contents),
			(#True(), arrays.of(mcp.#Text(text = "$.id: Expected an integer, but found a string."))),
		)
	})
}

a_link_says_only_what_is_known_of_it = () {
	links = rpc.query("links", schemas.nothing, schemas.array(mcp.content))
	known = mcp.#Link(uri = "books://1", name = "Emma", description = #Some("A novel."), media_type = #Some("text/plain"))
	unknown = mcp.#Link(uri = "books://2", name = "Poems", description = #None(), media_type = #None())
	answering = rpc.handle(links, (_) { arrays.of[mcp.Content](known, unknown) })
	over_http(mcp.server("test", "1", arrays.of(answering)), (connection) {
		result = client.call(connection, tool_of(connection, "links"), json.object())
		testing.equal(result.contents, arrays.of[mcp.Content](known, unknown))
	})
}

a_resource_has_an_address = () {
	over_http(library, (connection) {
		file = (uri : String, text : String) { arrays.of(mcp.#File(uri = uri, text = text, media_type = "application/json")) }
		testing.equal(client.read(connection, "books://1"), file("books://1", "{\"id\":1,\"title\":\"Emma\"}"))
		testing.equal(client.read(connection, "books://count"), file("books://count", "2"))
		testing.equal(
			client.read(connection, "books://1/cover"),
			arrays.of(mcp.#Blob(uri = "books://1/cover", data = encoding.to_utf8("png"), media_type = "image/png")),
		)
		status = (uri : String) -> Int {
			testing.raises(() { client.read(connection, uri) })
			|> (rpc.#Unexpected(status, ..)) { status }
			 & (other) { testing.fail("Expected '#Unexpected', but got " <> show(other) <> ".") }
		}
		testing.equal(arrays.map(arrays.of("books://x", "books://1/2", "other://1"), status), arrays.of(404, 404, 404))
		// With the descriptions, a call has the types and the errors of the procedure.
		typed = () {
			testing.equal(rpc.call(find_book, (id = 1)), #Book(id = 1, title = "Emma"))
			testing.equal(testing.raises(() { rpc.call(find_book, (id = 7)) }), #NoSuchBook(id = 7))
			testing.equal(rpc.call(cover, (id = 1)), encoding.to_utf8("png"))
			testing.equal(rpc.call(count_books, ()), 2)
			testing.equal(rpc.call(review, (title = "Emma", tone = #None())), "Review 'Emma', and be fair.")
			testing.equal(rpc.call(review, (title = "Emma", tone = #Some("kind"))), "Review 'Emma', and be kind.")
		}
		typed() <- (client.remote(connection, places))
	})
}

a_prompt_is_a_beginning = () {
	begin = rpc.query("begin", schemas.nothing, schemas.array(mcp.message))
	messages = arrays.of(
		mcp.#Message(role = "user", content = mcp.#File(uri = "books://1", text = "Emma", media_type = "text/plain")),
		mcp.#Message(role = "assistant", content = mcp.#Text(text = "What about it?")),
	)
	server = mcp.server("test", "1", arrays.of(rpc.handle(begin, (_) { messages })), arrays.of(mcp.prompt(begin)))
	over_http(server, (connection) {
		testing.equal(client.prompt(connection, "begin"), messages)
		testing.raises(() { client.tools(connection) })
		|> (rpc.#Unexpected(status, ..)) { testing.equal(status, 404) }
		 & (other) { testing.fail("Expected '#Unexpected', but got " <> show(other) <> ".") }
	})
	over_http(library, (connection) {
		testing.equal(
			client.prompt(connection, "review", maps.from_array(arrays.of(("title", "Emma")))),
			arrays.of(mcp.#Message(role = "user", content = mcp.#Text(text = "Review 'Emma', and be fair."))),
		)
		testing.raises(() { client.prompt(connection, "review") })
		|> (schemas.#Invalid(issues)) { testing.equal(arrays.length(issues), 1) }
		 & (other) { testing.fail("Expected '#Invalid', but got " <> show(other) <> ".") }
	})
}

an_argument_has_suggestions = () {
	titles = mcp.completion(review, "title", (start, known) {
		arrays.of("Emma", "Persuasion", show(maps.size(known)))
		|> arrays.filter((title) { strings.starts_with(title, start) })
	})
	many = mcp.completion(cover, "id", (_, _) { arrays.init(150, show) })
	server = mcp.server("library", "1.0.0", handlers, places, arrays.of(titles, many))
	over_http(server, (connection) {
		prompt = arrays.at(client.prompts(connection), 0)
		template = (name : String) { options.or_panic(arrays.find(client.templates(connection), (one) { one.name == name })) }
		testing.equal(client.complete(connection, prompt, "title", "E"), arrays.of("Emma"))
		testing.equal(
			client.complete(connection, prompt, "title", "1", maps.from_array(arrays.of(("tone", "kind")))),
			arrays.of("1"),
		)
		// What a schema says is known without a function.
		testing.equal(client.complete(connection, prompt, "tone", ""), arrays.of("kind", "harsh"))
		testing.equal(client.complete(connection, prompt, "tone", "h"), arrays.of("harsh"))
		testing.equal(client.complete(connection, template("find_book"), "id", "1"), arrays.of())
		testing.equal(arrays.length(client.complete(connection, template("cover"), "id", "")), 100)
	})
}

// ---- Questions ----

name_form = mcp.form("name", "Who are you?", @schemas.of((
	name = schemas.string |> schemas.min_length(1) |> schemas.describe("As on your card"),
	age  = schemas.optional(schemas.int |> schemas.minimum(0)),
	mood = schemas.default(schemas.one_of("good", "bad"), "good"),
)))

color_form = mcp.form("color", "Which color?", @schemas.of((color = schemas.string)))

greet = rpc.query("greet", schemas.string, schemas.string)

greeting = rpc.handle(greet, (word) {
	mcp.ask(name_form)
	|> (mcp.#Accepted(who)) {
		color = mcp.ask(color_form)
			|> (mcp.#Accepted(choice)) { choice.color }
			 & (mcp.#Declined()) { "no" }
			 & (mcp.#Cancelled()) { "?" }
		word <> ", " <> who.name <> " (" <> show(who.age) <> ", " <> who.mood <> ", " <> color <> ")"
	}
	 & (mcp.#Declined()) { "Declined" }
	 & (mcp.#Cancelled()) { "Cancelled" }
})

forms = json.object(elicitation = json.object())

accepted = (..members : (String, Json)) -> Json {
	json.object(action = "accept", content = json.object(..members))
}

// A respondent that gives these answers one after another, and what it was asked until then.
respondent = (capabilities : maps.#Map[String, Json], ..answers : Json) {
	remaining = queues.unbounded[Json]()
	asked = queues.unbounded[String]()
	arrays.each(arrays.of(..answers), remaining.offer)
	(
		client.#Respondent(capabilities = capabilities, answer = (method, params) {
			asked.offer(json.get(params, "message") |> options.map(schemas.to_text) |> options.default_value(method))
			options.or_panic(remaining.take())
		}),
		() {
			asked.close()
			queues.drain(asked)
		},
	)
}

a_handler_can_ask = () {
	server = mcp.server("test", "1", arrays.of(greeting))
	greeted = (..answers : Json) {
		(answering_with, asked) = respondent(forms, ..answers)
		result = over_http(server, (connection) { rpc.call(greet, "Hello") <- (client.remote(connection)) }, answering_with)
		(result, asked())
	}
	name = accepted(("name", "Ada"), ("age", 36))
	color = accepted(("color", "red"))
	testing.equal(greeted(name, color), ("Hello, Ada (#Some(36), good, red)", arrays.of("Who are you?", "Which color?")))
	testing.equal(greeted(json.object(action = "decline")), ("Declined", arrays.of("Who are you?")))
	testing.equal(greeted(name, json.object(action = "cancel")).0, "Hello, Ada (#Some(36), good, ?)")
	// What does not fit is no answer, so the question comes again.
	testing.equal(greeted(accepted(("name", "")), json.object(), name, color).1, arrays.of(
		"Who are you?",
		"Who are you?",
		"Who are you?",
		"Which color?",
	))
	// A channel does the same.
	(answering_with, _) = respondent(forms, name, color)
	testing.equal(
		over_channel(server, (connection) { rpc.call(greet, "Hi") <- (client.remote(connection)) }, answering_with),
		"Hi, Ada (#Some(36), good, red)",
	)
}

questions_can_be_asked_together = () {
	rounds = queues.unbounded[()]()
	both = rpc.handle(greet, (word) {
		rounds.offer(())
		_ = mcp.ask_all(arrays.of(name_form, color_form))
		(mcp.ask(name_form), mcp.ask(color_form))
		|> ((mcp.#Accepted(who), mcp.#Accepted(choice))) { word <> ", " <> who.name <> " in " <> choice.color }
		 & (_) { "No" }
	})
	(answering_with, asked) = respondent(forms, accepted(("color", "red")), accepted(("name", "Ada")))
	result = over_http(mcp.server("test", "1", arrays.of(both)), (connection) {
		rpc.call(greet, "Hello") <- (client.remote(connection))
	}, answering_with)
	rounds.close()
	testing.equal(result, "Hello, Ada in red")
	testing.equal(asked(), arrays.of("Which color?", "Who are you?"))
	testing.equal(arrays.length(queues.drain(rounds)), 2)
}

a_question_needs_a_capability = () {
	page = mcp.visit("page", "Please sign in.", "https://example.com/in")
	enter = rpc.handle(greet, (word) {
		@if(mcp.can_ask(page) || word == "force", mcp.ask(page) |> (mcp.#Accepted(_)) { "in" } & (_) { "out" }, "cannot")
	})
	server = mcp.server("test", "1", arrays.of(enter))
	tried = (capabilities : maps.#Map[String, Json], word : String) {
		(answering_with, _) = respondent(capabilities, json.object(action = "accept"))
		over_http(server, (connection) { rpc.call(greet, word) <- (client.remote(connection)) }, answering_with)
	}
	pages = json.object(elicitation = json.object(url = json.object()))
	testing.equal(tried(pages, "in"), "in")
	testing.equal(tried(forms, "in"), "cannot")
	testing.equal(tried(json.object(), "in"), "cannot")
	testing.raises(() { tried(forms, "force") })
	|> (rpc.#Unexpected(status, message)) {
		testing.equal((status, message), (-32021, "This needs what the client cannot do: elicitation."))
	}
	 & (other) { testing.fail("Expected '#Unexpected', but got " <> show(other) <> ".") }
}

a_question_of_your_own_says_what_it_needs = () {
	roots = (member : String) -> mcp.#Question[Json] {
		needs = (capability = "roots", member = member)
		mcp.question("roots", "roots/list", json.object(), needs, (answer : Json) -> Option[Json] { json.get(answer, "roots") })
	}
	client = mcp.#Client(..mcp.no_client, capabilities = maps.of(roots = json.object()))
	can_answer = (member : String) -> Bool { mcp.can_ask(roots(member)) <- (client) }
	testing.equal((can_answer(""), can_answer("listChanged")), (#True(), #False()))
}

// ---- Messages ----

metadata = (capabilities : Json) -> Json {
	json.object(
		("io.modelcontextprotocol/protocolVersion", "2026-07-28"),
		("io.modelcontextprotocol/clientCapabilities", capabilities),
	)
}

// sent returns the status of the answer to a request, and what it says.
sent = (method : String, params : Json, headers : Array[(String, String)]) -> (Int, Json) {
	posted(json.stringify(peers.call(1, method, #Some(params))), headers)
}

posted = (body : String, headers : Array[(String, String)]) <- (network : #Http) -> (Int, Json) {
	response = network.send(http.request("POST", address, body = body, headers = headers))
	is_json = http.media_type(response) == #Some("application/json")
	(response.status, @if(is_json, json.parse(http.body_text(response)), json.object()))
}

result_of = (answer : (Int, Json), name : String) -> Option[Json] {
	options.flat_map(json.get(answer.1, "result"), (result : Json) -> Option[Json] { json.get(result, name) })
}

headers_of = (method : String, ..more : (String, String)) {
	arrays.append(
		arrays.of(("Content-Type", "application/json"), ("MCP-Protocol-Version", "2026-07-28"), ("Mcp-Method", method)),
		arrays.of(..more),
	)
}

// status_and_code returns the status of an answer and the code of its error, which is 0 if there is none.
status_and_code = (answer : (Int, Json)) -> (Int, Int) {
	json.get(answer.1, "error")
	|> options.flat_map((error : Json) -> Option[Json] { json.get(error, "code") })
	|> (#Some(code : Int)) { (answer.0, code) }
	 & (_) { (answer.0, 0) }
}

what_a_client_keeps_is_signed = () {
	server = mcp.server("test", "1", arrays.of(greeting))
	http.fixed(mcp.handler(server), () {
		calling = (word : String, ..more : (String, Json)) {
			arguments = json.object(value = word)
			params = maps.from_array(arrays.append(
				arrays.of(("_meta", metadata(forms)), ("name", "greet"), ("arguments", arguments)),
				arrays.of(..more),
			))
			sent("tools/call", params, headers_of("tools/call", ("Mcp-Name", "greet")))
		}
		kept = (..more : (String, Json)) {
			options.or_panic(result_of(calling("Hello", ..more), "requestState"))
		}
		answers = json.object(name = accepted(("name", "Ada")))
		first = kept()
		second = kept(("inputResponses", answers), ("requestState", first))
		rest = ("inputResponses", json.object(color = accepted(("color", "red")), other = 1))
		testing.equal(status_and_code(calling("Hello", rest, ("requestState", second))), (200, 0))
		// It is good for this request, for a while, and as it is.
		testing.equal(status_and_code(calling("Bye", rest, ("requestState", second))), (400, -32602))
		testing.equal(status_and_code(calling("Hello", rest, ("requestState", schemas.to_text(second) <> "x"))), (400, -32602))
		testing.equal(status_and_code(calling("Hello", rest, ("requestState", "x"))), (400, -32602))
		testing.equal(status_and_code(calling("Hello", rest, ("requestState", 1))), (400, -32602))
		testing.equal(status_and_code(calling("Hello", ("inputResponses", 1))), (400, -32602))
		time.sleep(time.minutes(61))
		testing.equal(status_and_code(calling("Hello", rest, ("requestState", second))), (400, -32602))
	})
}

a_handler_tells_how_far_it_is = () {
	work = rpc.handle(greet, (word) {
		mcp.progress(1.0, 2.0, "half")
		mcp.progress(2.0)
		word
	})
	server = mcp.server("test", "1", arrays.of(work))
	heard = (connection : client.#Connection) {
		arrived = queues.unbounded[String]()
		note = (progress : Json) {
			parts = arrays.choose(arrays.of("progress", "total", "message"), (name) { json.get(progress, name) })
			arrived.offer(strings.join(arrays.map(parts, schemas.to_text), " "))
		}
		result = client.call(connection, tool_of(connection, "greet"), json.object(value = "hi"), #Some(note))
		testing.equal(result.contents, arrays.of(mcp.#Text(text = "hi")))
		arrived.close()
		queues.drain(arrived)
	}
	testing.equal(over_http(server, heard), arrays.of("1.0 2.0 half", "2.0"))
	testing.equal(over_channel(server, heard), arrays.of("1.0 2.0 half", "2.0"))
}

a_client_hears_what_changes = () {
	changes = topics.unbounded[mcp.Change]()
	server = mcp.server("library", "1.0.0", handlers, places, changes = #Some(changes))
	heard = queues.unbounded[Option[String]]()
	over_http(server, (connection) {
		scopes.run(() {
			listening = tasks.start(() { client.listen(connection, arrays.of("books://1"), heard.offer) })
			// The server subscribes before it says so, but the client does not say when that was.
			wait = () -> () {
				changes.publish(mcp.#ResourcesChanged())
				@if(options.is_none(tasks.timeout(time.milliseconds(1), heard.take)), wait(), ())
			}
			wait()
			changes.publish(mcp.#ResourceUpdated(uri = "books://2"))
			changes.publish(mcp.#ResourceUpdated(uri = "books://1"))
			// A change of which resources there are says no address.
			next = () -> Option[Option[String]] { heard.take() |> (#Some(#None())) { next() } & (other) { other } }
			testing.equal(next(), #Some(#Some("books://1")))
			changes.close()
			_ = listening.await()
			()
		})
	})
}

an_older_client_is_answered = () {
	http.fixed(mcp.handler(library), () {
		json_only = arrays.of(("Content-Type", "application/json"))
		old = arrays.append(json_only, arrays.of(("MCP-Protocol-Version", "2025-06-18")))
		hello = json.object(("protocolVersion", "2025-06-18"), ("capabilities", json.object()), ("clientInfo", json.object()))
		begun = sent("initialize", hello, json_only)
		testing.equal(result_of(begun, "protocolVersion"), #Some("2025-06-18"))
		testing.equal(result_of(begun, "instructions"), #Some("Ask for one book at a time."))
		testing.equal(
			result_of(sent("initialize", json.object(("protocolVersion", "2024-01-01")), json_only), "protocolVersion"),
			#Some("2025-11-25"),
		)
		testing.equal(status_and_code(sent("ping", json.object(), old)), (200, 0))
		testing.equal(status_and_code(sent("server/discover", json.object(), old)), (200, -32601))
		book_answer = sent("tools/call", json.object(name = "find_book", arguments = json.object(id = 1)), old)
		testing.equal(result_of(book_answer, "structuredContent"), #Some(json.object(id = 1, title = "Emma")))
	})
	// On a channel, the first message says it for all.
	(near, far, close) = peers.pair()
	send_call = (method : String) { near.send(json.stringify(peers.call(1, method, #Some(json.object())))) }
	error_code = () -> Option[Json] {
		answer = json.parse(options.or_panic(near.receive()))
		options.flat_map(json.get(answer, "error"), (error : Json) -> Option[Json] { json.get(error, "code") })
	}
	_ = tasks.both(() { mcp.serve(library, far) }, () {
		send_call("ping")
		testing.equal(error_code(), #Some(-32602))
		send_call("initialize")
		testing.equal(error_code(), #None())
		send_call("ping")
		testing.equal(error_code(), #None())
		close()
	})
	()
}

a_request_says_what_it_follows = () {
	http.fixed(mcp.handler(library), () {
		listed = (meta : Json) { status_and_code(sent("tools/list", json.object(("_meta", meta)), headers_of("tools/list"))) }
		testing.equal(listed(metadata(json.object())), (200, 0))
		testing.equal(listed(json.object()), (400, -32602))
		testing.equal(listed(json.object(("io.modelcontextprotocol/protocolVersion", "2026-07-28"))), (400, -32602))
		later = json.object(
			("io.modelcontextprotocol/protocolVersion", "2099-01-01"),
			("io.modelcontextprotocol/clientCapabilities", json.object()),
		)
		testing.equal(
			status_and_code(sent(
				"tools/list",
				json.object(("_meta", later)),
				arrays.of(("Content-Type", "application/json"), ("MCP-Protocol-Version", "2099-01-01")),
			)),
			(400, -32022),
		)
		unknown = json.object(("_meta", metadata(json.object())))
		testing.equal(status_and_code(sent("tools/shake", unknown, headers_of("tools/shake"))), (404, -32601))
		testing.equal(status_and_code(sent("ping", unknown, headers_of("ping"))), (404, -32601))
		status_of = (body : String) { posted(body, headers_of("x")).0 }
		testing.equal(status_of("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}"), 202)
		testing.equal(status_of("[]"), 400)
		testing.equal(status_of("[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]"), 400)
		testing.equal(status_of("{"), 400)
		testing.equal(http.get(address).status, 405)
	})
}

headers_repeat_the_request = () {
	http.fixed(mcp.handler(library), () {
		params = json.object(("_meta", metadata(json.object())), name = "say", arguments = json.object(value = "hi"))
		tried = (..headers : (String, String)) {
			status_and_code(sent("tools/call", params, arrays.append(arrays.of(("Content-Type", "application/json")), arrays.of(..headers))))
		}
		version = ("MCP-Protocol-Version", "2026-07-28")
		method = ("mcp-method", "tools/call")
		testing.equal(tried(version, method, ("Mcp-Name", "say")), (200, 0))
		testing.equal(tried(version, method, ("Mcp-Name", " =?base64?c2F5?= ")), (200, 0))
		testing.equal(tried(method, ("Mcp-Name", "say")), (400, -32020))
		testing.equal(tried(("MCP-Protocol-Version", "2025-11-25"), method, ("Mcp-Name", "say")), (400, -32020))
		testing.equal(tried(version, ("Mcp-Name", "say")), (400, -32020))
		testing.equal(tried(version, ("Mcp-Method", "Tools/Call"), ("Mcp-Name", "say")), (400, -32020))
		testing.equal(tried(version, method), (400, -32020))
		testing.equal(tried(version, method, ("Mcp-Name", "find_book")), (400, -32020))
		testing.equal(tried(version, method, ("Mcp-Name", "=?base64?c2F!?=")), (400, -32020))
	})
}

a_header_can_repeat_an_argument = () {
	header = [A](codec : schemas.#Schema[A], name : String) { schemas.keyword(codec, "x-mcp-header", name) }
	place = @schemas.of((zone = schemas.optional(schemas.int |> header("Zone"))))
	run = rpc.query(
		"run",
		@schemas.of((region = schemas.string |> header("Region"), dry = schemas.optional(schemas.bool |> header("Dry")), place = place)),
		schemas.string,
	)
	handler = mcp.handler(mcp.server("test", "1", arrays.of(rpc.handle(run, (input) { input.region }))))
	seen = queues.unbounded[Array[Option[String]]]()
	watched = (request : http.#Request) {
		seen.offer(arrays.map(arrays.of("Mcp-Param-Region", "Mcp-Param-Dry", "Mcp-Param-Zone"), (name) { http.header(request, name) }))
		handler(request)
	}
	http.fixed(watched, () {
		connection = client.connect(address, "test", "1.0.0")
		called = (region : String, dry : Option[Bool], zone : Option[Int]) { rpc.call(run, (region = region, dry = dry, place = (zone = zone))) <- (client.remote(connection)) }
		testing.equal(called("us-west1", #Some(#True()), #Some(42)), "us-west1")
		testing.equal(called(" é", #None(), #None()), " é")
		testing.equal(seen.take(), #Some(arrays.of(#Some("us-west1"), #Some("true"), #Some("42"))))
		testing.equal(seen.take(), #Some(arrays.of(#Some("=?base64?IMOp?="), #None(), #None())))
		params = json.object(
			("_meta", metadata(json.object())),
			name      = "run",
			arguments = json.object(region = "a", place = json.object(zone = 42)),
		)
		tried = (..headers : (String, String)) {
			status_and_code(sent("tools/call", params, headers_of("tools/call", ("Mcp-Name", "run"), ..headers)))
		}
		testing.equal(tried(("Mcp-Param-Region", "a"), ("Mcp-Param-Zone", "42.0")), (200, 0))
		testing.equal(tried(("Mcp-Param-Region", "a")), (400, -32020))
		testing.equal(tried(("Mcp-Param-Region", "b"), ("Mcp-Param-Zone", "42")), (400, -32020))
		testing.equal(tried(("Mcp-Param-Region", "a"), ("Mcp-Param-Zone", "42"), ("Mcp-Param-Dry", "true")), (400, -32020))
		// A client that knows an older schema looks at the present one, and calls again.
		older = client.#Tool(..tool_of(connection, "run"), input = json.object(type = "object"))
		arguments = json.object(region = "a", place = json.object())
		testing.equal(client.call(connection, older, arguments).contents, arrays.of(mcp.#Text(text = "a")))
		gone = client.#Tool(..older, name = "gone")
		testing.raises(() { client.call(connection, gone) })
		|> (rpc.#Unexpected(status, ..)) { testing.equal(status, 404) }
		 & (other) { testing.fail("Expected '#Unexpected', but got " <> show(other) <> ".") }
	})
}

a_page_of_another_site_is_refused = () {
	http.fixed(mcp.handler(library, origins = arrays.of("https://app.example.com")), () {
		params = json.object(("_meta", metadata(json.object())))
		from = (origin : String) { sent("tools/list", params, headers_of("tools/list", ("Origin", origin))).0 }
		testing.equal(
			arrays.map(arrays.of("http://localhost:3000", "http://127.0.0.1", "http://[::1]:1", "https://app.example.com"), from),
			arrays.of(200, 200, 200, 200),
		)
		testing.equal(
			arrays.map(arrays.of("http://evil.example.com", "http://localhost.evil.com", "null", "https://app.example.com:1"), from),
			arrays.of(403, 403, 403, 403),
		)
	})
}

what_a_handler_prints_is_no_message = () {
	loud = rpc.handle(greet, (word) <- (console : #Console) {
		console.write(word)
		word
	})
	lines = queues.unbounded[String]()
	errors = queues.unbounded[String]()
	(asked, _) = (peers.call(1, "tools/call", #Some(json.object(
		("_meta", metadata(json.object())),
		name      = "greet",
		arguments = json.object(value = "hi"),
	))), ())
	input = queues.unbounded[String]()
	input.offer(json.stringify(asked))
	input.close()
	mcp.stdio(mcp.server("test", "1", arrays.of(loud))) <- (#Console(write = lines.offer, write_error = errors.offer, read_line = input.take, read_all = () { "" }))
	lines.close()
	errors.close()
	testing.equal(arrays.length(queues.drain(lines)), 1)
	testing.equal(queues.drain(errors), arrays.of("hi"))
}

a_description_that_cannot_be_right_stops_the_program = () {
	misplaced = mcp.server("test", "1", handlers, arrays.of(mcp.resource("books://{other}", find_book)))
	message = "the names in 'books://{other}' have to be the members of the input of 'find_book'."
	testing.equal(testing.panics(() { mcp.handler(misplaced) }), "mcp.handler: " <> message)
	(near, _, _) = peers.pair()
	testing.equal(testing.panics(() { mcp.serve(misplaced, near) }), "mcp.serve: " <> message)
	testing.equal(testing.panics(() { mcp.stdio(misplaced) }), "mcp.stdio: " <> message)
	testing.equal(
		testing.panics(() { mcp.form("age", "How old?", schemas.int) }),
		"mcp.form: the form 'age' has to be a record.",
	)
	testing.equal(
		testing.panics(() { mcp.ask(name_form) <- (mcp.no_client) }),
		"mcp.no_client: nobody can be asked. See 'mcp.can_ask'.",
	)
	wrong_answers = mcp.#Client(
		capabilities = maps.empty(),
		answers      = (questions) { arrays.map(questions, (_) { json.object() }) },
		report       = (_) { () },
	)
	testing.equal(
		testing.panics(() { mcp.ask(color_form) <- (wrong_answers) }),
		"mcp.ask: 'color' has an answer that it does not accept.",
	)
	testing.equal(
		testing.panics(() { mcp.ask_all(arrays.of(color_form)) <- (wrong_answers) }),
		"mcp.ask_all: 'color' has an answer that it does not accept.",
	)
	shelf = rpc.query("shelf", one_book, mcp.content)
	linking = rpc.handle(shelf, (_) {
		mcp.#Link(uri = "books://1", name = "Emma", description = #None(), media_type = #None())
	})
	linked = mcp.server("test", "1", arrays.of(linking), arrays.of(mcp.resource("shelves://{id}", shelf)))
	testing.equal(
		testing.panics(() {
			over_http(linked, (connection) { client.read(connection, "shelves://1") })
		}),
		"mcp.resource: the content of a resource cannot be a link.",
	)
}

// ---- Another server ----

// answering answers each request on a channel with the result that 'answer' makes of its method and parameters, until
// the other side closes the channel.
answering = (channel : peers.#Channel, answer : (String, Json) -> Json) -> () {
	channel.receive()
	|> (#Some(line)) {
		arrays.at(peers.read(json.parse(line)), 0)
		|> (peers.#Call(id = #Some(id), method = method, params = params)) {
			channel.send(json.stringify(peers.result(id, answer(method, options.default_value(params, json.object())))))
		}
		 & (_) { () }
		answering(channel, answer)
	}
	 & (#None()) { () }
}

// against runs 'body' with a connection over a channel to a server of other software, which 'answer' stands for.
against = [A, M](answer : (String, Json) -> Json, body : (client.#Connection) <- (..M) -> A) -> A {
	(near, far, close) = peers.pair()
	(_, result) = tasks.both(
		() { answering(far, answer) },
		() { ensure(() { client.over(near, "test", "1.0.0", body) }, close) },
	)
	result
}

a_list_of_several_pages_is_read_to_its_end = () {
	page = (_ : String, params : Json) -> Json {
		json.get(params, "cursor")
		|> (#None()) { json.object(("nextCursor", "2"), tools = arrays.of(json.object(name = "one"))) }
		 & (#Some(cursor)) { json.object(tools = arrays.of(json.object(name = "after " <> schemas.to_text(cursor)))) }
	}
	names = against(page, (connection) { arrays.map(client.tools(connection), (tool) { tool.name }) })
	testing.equal(names, arrays.of("one", "after 2"))
}

an_answer_that_is_not_json_is_a_failure = () {
	counted = (_ : String, _ : Json) -> Json { json.object(content = arrays.of(json.object(type = "text", text = "many"))) }
	raised = against(counted, (connection) {
		testing.raises(() { rpc.call(count_books, ()) <- (client.remote(connection)) })
	})
	raised
	|> (rpc.#Unexpected(status, message)) { testing.equal((status, message), (200, "The answer is not JSON: 'many'.")) }
	 & (other) { testing.fail("Expected '#Unexpected', but got " <> show(other) <> ".") }
}
