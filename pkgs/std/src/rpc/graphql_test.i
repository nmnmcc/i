// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	std/concurrency/queues,
	std/concurrency/states,
	std/concurrency/tasks,
	(bound, if, not, show) = std/core,
	(Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	std/rpc,
	std/rpc/graphql,
	std/rpc/graphql/documents,
	std/rpc/protocols,
	std/system/time,
	std/testing,
)

(
	http_carries_every_call,
	a_websocket_carries_every_call,
	graphql_carries_who_calls,
	values_are_read_as_they_are_written,
	what_is_no_document_says_where,
	the_types_follow_from_the_schemas,
	a_client_can_read_the_types,
	a_type_needs_a_name_of_its_own,
	a_request_gets_what_it_asks_for,
	what_does_not_fit_is_refused,
	an_error_leaves_the_rest,
	a_link_is_asked_once_for_each_place,
	changes_happen_in_their_order,
	a_document_has_a_size,
	a_response_has_a_status,
	a_refused_method_says_which_are_allowed,
	a_subscription_is_a_stream_of_events,
	a_socket_follows_its_protocol,
	a_socket_carries_several_requests,
	an_id_belongs_to_the_last_request,
	messages_of_a_cancelled_request_do_not_follow,
	a_client_can_ask_others,
	an_answer_can_be_none,
)

address = "http://library/graphql"

http_carries_every_call = () {
	protocols.verify((handlers, body) {
		http.fixed(graphql.handler(handlers), () { body(graphql.client(address)) })
	})
}

a_websocket_carries_every_call = () {
	protocols.verify((handlers, body) {
		http.fixed(graphql.handler(handlers), () { graphql.connect(address, () <- (remote : rpc.#Remote) { body(remote) }) })
	})
}

graphql_carries_who_calls = () {
	// A browser cannot set the headers of a WebSocket, so it sends the token in the message with which it begins.
	protocols.verify_callers((handlers, token, body) {
		http.fixed(graphql.handler(handlers), () <- (client : http.#Http) { body(graphql.client(address)) <- (http.authorized(client, token)) })
	})
	protocols.verify_callers((handlers, token, body) {
		http.fixed(graphql.handler(handlers), () {
			graphql.connect(address, () <- (remote : rpc.#Remote) { body(remote) }, payload = json.object(("Authorization", "Bearer " <> token)))
		})
	})
}

// ---- Documents ----

values_are_read_as_they_are_written = () {
	rows : Array[(String, String)] = arrays.of(
		("1", "1"),
		("-7", "-7"),
		("1.50", "1.5"),
		("-2E3", "-2000.0"),
		("true", "true"),
		("null", "null"),
		("RED", "RED"),
		("$id", "$id"),
		("[1, [2] ,,, 3]", "[1, [2], 3]"),
		("{b: 1 a: {}}", "{b: 1, a: {}}"),
		("\"\"", "\"\""),
		("\"a\\n\\\"b\\\" \\u00e9 \\u{1F600} \\/\"", "\"a\\n\\\"b\\\" é 😀 /\""),
		("\"\"\"one line\"\"\"", "\"one line\""),
		("\"\"\"\n\t\tfirst\n\n\t\t\tsecond \\\"\"\"\n\t\"\"\"", "\"first\\n\\n\\tsecond \\\"\\\"\\\"\""),
	)
	testing.each(rows, ((written, meant)) {
		document = documents.parse("{ field(value: " <> written <> ") }")
		arrays.at(arrays.at(document.operations, 0).selections, 0)
		|> (documents.#Field(arguments, ..)) { testing.equal(documents.value_text(arrays.at(arguments, 0).value), meant) }
		 & (other) { testing.fail("Expected a field, but got " <> show(other) <> ".") }
	})
}

what_is_no_document_says_where = () {
	rows : Array[(String, String, Int, Int)] = arrays.of(
		("", "The document ends too early.", 1, 1),
		("{ a", "The document ends too early.", 1, 4),
		("{\n\ta(b: )\n}", "')' is not expected here.", 2, 7),
		("{ a } what", "'what' is not expected here.", 1, 7),
		("query ($a: Int = $b) { a }", "'$' is not expected here.", 1, 18),
		("fragment on on A { a }", "'on' is not expected here.", 1, 10),
		("{ a(b: 01) }", "'0' is not expected here.", 1, 8),
		("{ a(b: \"text) }", "This text does not end.", 1, 8),
		("{ a(b: \"\"\"text) }", "This text does not end.", 1, 8),
		("{ a(b: \"\\x\") }", "This text has an escape sequence that is not one.", 1, 8),
		("{ a(b: \"\\u{110000}\") }", "This text has an escape sequence that is not one.", 1, 8),
		("{ a % }", "'%' is not expected here.", 1, 5),
		(strings.repeat("{ a ", 200), "The document has too many levels.", 1, 405),
		(strings.repeat("a ", 20000), "The document has too many parts.", 1, 30001),
	)
	testing.each(rows, ((source, message, line, column)) {
		found = testing.raises(() { documents.parse(source) })
		testing.equal((found.message, documents.place_in(source, found.at)), (message, (line = line, column = column)))
	})
}

// ---- A library ----

#Author = (id = Int, name = String)
#Book = (id = Int, title = String, author_id = Int, published_at = Option[Int], size = "small" | "large")
#Circle = (radius = Float)
#Square = (side = Float)
#Nothing = ()
#Red = ()
#Green = ()
#NoSuchBook = (id = Int)
#Lent = (to_whom = String)
#Shelf = (name = String, shelves = Array[#Shelf])

author = @schemas.of(#Author(id = schemas.int |> schemas.minimum(1) |> schemas.maximum(1000), name = schemas.string))
	|> schemas.describe("Someone who has written a \"book\"")

book = @schemas.of(#Book(
	id           = schemas.int,
	title        = schemas.string |> schemas.describe("As on the cover."),
	author_id    = schemas.int,
	published_at = schemas.optional(schemas.int),
	size         = schemas.one_of("small", "large"),
))

figure = @schemas.of(#Circle(radius = schemas.float), #Square(side = schemas.float), #Nothing()) |> schemas.named("Figure")
color = @schemas.of(#Red(), #Green()) |> schemas.named("Color")
shelf = () -> schemas.#Schema[#Shelf] { @schemas.of(#Shelf(name = schemas.string, shelves = schemas.array(schemas.lazy(shelf)))) }

trouble = rpc.errors(
	@schemas.of(#NoSuchBook(id = schemas.int), #Lent(to_whom = schemas.string)),
	arrays.of(("NoSuchBook", 404), ("Lent", 409)),
)

find_book = rpc.query("find_book", @schemas.of((id = schemas.int)), book, trouble, "Finds a book by its number.")

list_books = rpc.query(
	"list_books",
	@schemas.of((first = schemas.default(schemas.int |> schemas.minimum(1), 10), size = schemas.optional(schemas.one_of("small", "large")))),
	schemas.array(book),
)

figures = rpc.query("figures", schemas.nothing, schemas.array(figure))
area = rpc.query("area", figure, schemas.float)

paint = rpc.query(
	"paint",
	@schemas.of((color = color, at = @schemas.of((schemas.int, schemas.string)), notes = schemas.dictionary(schemas.int), any = schemas.anything)),
	@schemas.of((color = color, at = @schemas.of((schemas.int, schemas.string)), notes = schemas.dictionary(schemas.int), any = schemas.anything)),
)

find_shelf = rpc.query("find_shelf", schemas.int, shelf())
add_book = rpc.mutation("add_book", @schemas.of((title = schemas.string |> schemas.min_length(1))), book)
burn_book = rpc.mutation("burn_book", schemas.int, schemas.nothing)
new_books = rpc.subscription("new_books", @schemas.of((count = schemas.int)), book, trouble)

authors = arrays.of(#Author(id = 1, name = "Jane"), #Author(id = 2, name = "Emily"))

books = arrays.of(
	#Book(id = 1, title = "Emma", author_id = 1, published_at = #Some(1815), size = "small"),
	#Book(id = 2, title = "Poems", author_id = 2, published_at = #None(), size = "large"),
	#Book(id = 3, title = "Persuasion", author_id = 1, published_at = #Some(1817), size = "large"),
)

find = (id : Int) {
	@if(id == 9, raise(#Lent(to_whom = "Harriet")), ())
	arrays.find(books, (book) { book.id == id }) |> (#Some(found)) { found } & (#None()) { raise(#NoSuchBook(id = id)) }
}

nested = (levels : Int) -> #Shelf { #Shelf(name = show(levels), shelves = @if(levels == 1, arrays.of(), arrays.of(nested(levels - 1)))) }

// handlers_with returns the handlers of the library. 'note' hears what is done.
handlers_with = (note : (String) -> ()) {
	arrays.of(
		rpc.handle(find_book, (input) { find(input.id) }),
		rpc.handle(list_books, (input) {
			arrays.take(arrays.filter(books, (book) { input.size |> (#Some(size)) { book.size == size } & (#None()) { #True() } }), input.first)
		}),
		rpc.handle(figures, (_) { arrays.of(#Circle(radius = 1.5), #Nothing(), #Square(side = 2.0)) }),
		rpc.handle(area, (#Circle(radius)) { 3.0 * radius * radius } & (#Square(side)) { side * side } & (#Nothing()) { 0.0 }),
		rpc.handle(paint, (input) { input }),
		rpc.handle(find_shelf, nested),
		rpc.handle(add_book, (input) {
			note("added " <> input.title)
			#Book(id = 7, title = input.title, author_id = 2, published_at = #None(), size = "small")
		}),
		rpc.handle(burn_book, (id) { note("burned " <> show(id)) }),
		rpc.publish(new_books, (input, send) {
			arrays.each(arrays.range(1, input.count + 1), (id) { send(find(id)) })
		}),
	)
}

links_with = (note : (String) -> ()) {
	arrays.of(
		graphql.link(book, "author", schemas.nothing, author, (books, _) {
			note("authors of " <> show(arrays.length(books)))
			arrays.map(books, (book) { options.or_panic(arrays.find(authors, (author) { author.id == book.author_id })) })
		}, summary = "Who has written it."),
		graphql.link(author, "books", @schemas.of((first = schemas.default(schemas.int |> schemas.maximum(100), 10))), schemas.array(book), (authors, input) {
			note("books of " <> show(arrays.length(authors)))
			arrays.map(authors, (author) { arrays.take(arrays.filter(books, (book) { book.author_id == author.id }), input.first) })
		}),
	)
}

quiet = (_ : String) -> () { () }

library = () { graphql.handler(handlers_with(quiet), links_with(quiet)) }

asked = (query : String, variables : Json = json.object(), headers : Array[(String, String)] = arrays.of(("Accept", "application/graphql-response+json"))) {
	http.request(
		"POST",
		address,
		body    = json.stringify(json.object(query = query, variables = variables)),
		headers = arrays.append(headers, arrays.of(("Content-Type", "application/json"))),
	)
}

// answer_of returns the status and the body with which a handler answers.
answer_of = [N](handler : http.Handler[(..N)], query : String, variables : Json = json.object()) {
	response = catch(() { handler(asked(query, variables)) }) |> (#Ok(sent)) { sent } & (#Error(raised)) { raised }
	(response.status, http.body_text(response))
}

// ---- Types ----

the_types_follow_from_the_schemas = () {
	testing.snapshot(graphql.document(handlers_with(quiet), links_with(quiet)), "graphql.graphql")
}

a_client_can_read_the_types = () {
	rows : Array[(String, String)] = arrays.of(
		(
			"{ __type(name: \"Figure\") { __typename kind name possibleTypes { name } fields { name } } }",
			"{\"__type\":{\"__typename\":\"__Type\",\"kind\":\"UNION\",\"name\":\"Figure\",\"possibleTypes\":[{\"name\":\"Circle\"},{\"name\":\"Square\"},{\"name\":\"Nothing\"}],\"fields\":null}}",
		),
		(
			"{ __type(name: \"FigureInput\") { isOneOf inputFields { name type { kind name } defaultValue } } }",
			"{\"__type\":{\"isOneOf\":true,\"inputFields\":[{\"name\":\"circle\",\"type\":{\"kind\":\"INPUT_OBJECT\",\"name\":\"CircleInput\"},\"defaultValue\":null},{\"name\":\"square\",\"type\":{\"kind\":\"INPUT_OBJECT\",\"name\":\"SquareInput\"},\"defaultValue\":null},{\"name\":\"nothing\",\"type\":{\"kind\":\"SCALAR\",\"name\":\"Boolean\"},\"defaultValue\":null}]}}",
		),
		(
			"{ __type(name: \"Query\") { fields { name args { name defaultValue type { name kind ofType { name } } } } } }",
			"{\"__type\":{\"fields\":[{\"name\":\"findBook\",\"args\":[{\"name\":\"id\",\"defaultValue\":null,\"type\":{\"name\":null,\"kind\":\"NON_NULL\",\"ofType\":{\"name\":\"Long\"}}}]},{\"name\":\"listBooks\",\"args\":[{\"name\":\"first\",\"defaultValue\":\"10\",\"type\":{\"name\":\"Long\",\"kind\":\"SCALAR\",\"ofType\":null}},{\"name\":\"size\",\"defaultValue\":null,\"type\":{\"name\":\"ListBooksSize\",\"kind\":\"ENUM\",\"ofType\":null}}]},{\"name\":\"figures\",\"args\":[]},{\"name\":\"area\",\"args\":[{\"name\":\"value\",\"defaultValue\":null,\"type\":{\"name\":null,\"kind\":\"NON_NULL\",\"ofType\":{\"name\":\"FigureInput\"}}}]},{\"name\":\"paint\",\"args\":[{\"name\":\"color\",\"defaultValue\":null,\"type\":{\"name\":null,\"kind\":\"NON_NULL\",\"ofType\":{\"name\":\"Color\"}}},{\"name\":\"at\",\"defaultValue\":null,\"type\":{\"name\":null,\"kind\":\"NON_NULL\",\"ofType\":{\"name\":\"PaintAtInput\"}}},{\"name\":\"notes\",\"defaultValue\":null,\"type\":{\"name\":null,\"kind\":\"NON_NULL\",\"ofType\":{\"name\":\"JSON\"}}},{\"name\":\"any\",\"defaultValue\":null,\"type\":{\"name\":\"JSON\",\"kind\":\"SCALAR\",\"ofType\":null}}]},{\"name\":\"findShelf\",\"args\":[{\"name\":\"value\",\"defaultValue\":null,\"type\":{\"name\":null,\"kind\":\"NON_NULL\",\"ofType\":{\"name\":\"Long\"}}}]}]}}",
		),
		("{ __type(name: \"What\") { name } }", "{\"__type\":null}"),
		("{ __schema { queryType { name } subscriptionType { name } } }", "{\"__schema\":{\"queryType\":{\"name\":\"Query\"},\"subscriptionType\":{\"name\":\"Subscription\"}}}"),
	)
	testing.each(rows, ((query, data)) { testing.equal(answer_of(library(), query), (200, "{\"data\":" <> data <> "}")) })
}

a_type_needs_a_name_of_its_own = () {
	testing.step("two types with one name", () {
		other = @schemas.of((pages = schemas.int)) |> schemas.named("Book")
		procedures = arrays.of(
			rpc.handle(find_book, (input) { find(input.id) }),
			rpc.handle(rpc.query("other", schemas.nothing, other), (_) { (pages = 1) }),
		)
		twice = "two types have the name 'Book'. Give one of them another name with 'schemas.named'."
		testing.equal(testing.panics(() { graphql.document(procedures) }), "graphql.document: " <> twice)
		testing.equal(testing.panics(() { graphql.handler(procedures) }), "graphql.handler: " <> twice)
		both = @schemas.of((first = book, second = other))
		pair = rpc.query("pair", schemas.nothing, both)
		http.fixed((_) { http.text("") }, () {
			testing.equal(testing.panics(() { rpc.call(pair, ()) <- (graphql.client(address)) }), "graphql.client: " <> twice)
		})
	})
	testing.step("a link to data without a name", () {
		testing.equal(
			testing.panics(() { graphql.link(@schemas.of((id = schemas.int)), "author", schemas.nothing, author, (_, _) { arrays.of() }) }),
			"graphql.link: the link 'author' belongs to data without a name. Give it one with 'schemas.named'.",
		)
	})
	testing.step("a name that GraphQL cannot write", () {
		euro = schemas.renamed(@schemas.of((unique = schemas.int)), (_) { "€" })
		procedures = arrays.of(rpc.handle(rpc.query("say", schemas.nothing, euro), (_) { (unique = 1) }))
		testing.contains(testing.panics(() { graphql.document(procedures) }), "GraphQL cannot write")
	})
}

// ---- Answers ----

a_request_gets_what_it_asks_for = () {
	rows : Array[(String, Json, String)] = arrays.of(
		("{ findBook(id: 1) { title id } }", json.object(), "{\"findBook\":{\"title\":\"Emma\",\"id\":1}}"),
		("{ a: findBook(id: 1) { t: title } b: findBook(id: 2) { publishedAt } }", json.object(), "{\"a\":{\"t\":\"Emma\"},\"b\":{\"publishedAt\":null}}"),
		("{ findBook(id: 1) { ...A ...A id ... on Book { title } } } fragment A on Book { id __typename }", json.object(), "{\"findBook\":{\"id\":1,\"__typename\":\"Book\",\"title\":\"Emma\"}}"),
		("query ($id: Long!) { findBook(id: $id) { id } }", json.object(id = 3), "{\"findBook\":{\"id\":3}}"),
		("query ($no: Boolean!) { findBook(id: 1) { id @skip(if: $no) title @include(if: $no) } }", json.object(no = #False()), "{\"findBook\":{\"id\":1}}"),
		("{ listBooks(size: large, first: 1) { id } }", json.object(), "{\"listBooks\":[{\"id\":2}]}"),
		("query ($first: Long) { listBooks(first: $first) { id } }", json.object(), "{\"listBooks\":[{\"id\":1},{\"id\":2},{\"id\":3}]}"),
		("{ figures { __typename ... on Circle { radius } ... on Square { side } ... on Nothing { _ } } }", json.object(), "{\"figures\":[{\"__typename\":\"Circle\",\"radius\":1.5},{\"__typename\":\"Nothing\",\"_\":null},{\"__typename\":\"Square\",\"side\":2.0}]}"),
		("query ($side: Float!) { area(value: {square: {side: $side}}) a: area(value: {nothing: true}) }", json.object(side = 3), "{\"area\":9.0,\"a\":0.0}"),
		("{ paint(color: Green, at: {_0: 1, _1: \"x\"}, notes: {a_b: 1}, any: [1, {a: RED}]) { color at { _1 _0 } notes any } }", json.object(), "{\"paint\":{\"color\":\"Green\",\"at\":{\"_1\":\"x\",\"_0\":1},\"notes\":{\"a_b\":1},\"any\":[1,{\"a\":\"RED\"}]}}"),
		("mutation { burnBook(value: 1) }", json.object(), "{\"burnBook\":{}}"),
		("{ findBook(id: 1) { } }", json.object(), "{\"findBook\":{}}"),
		("{ listBooks { author { name books(first: 1) { title } } } }", json.object(), "{\"listBooks\":[{\"author\":{\"name\":\"Jane\",\"books\":[{\"title\":\"Emma\"}]}},{\"author\":{\"name\":\"Emily\",\"books\":[{\"title\":\"Poems\"}]}},{\"author\":{\"name\":\"Jane\",\"books\":[{\"title\":\"Emma\"}]}}]}"),
	)
	testing.each(rows, ((query, variables, data)) {
		testing.equal(answer_of(library(), query, variables), (200, "{\"data\":" <> data <> "}"))
	})
}

what_does_not_fit_is_refused = () {
	rows : Array[(String, Json, String)] = arrays.of(
		("{ findBook(id: 1) { pages } }", json.object(), "'Book' has no field 'pages'."),
		("{ findBook(id: 1) }", json.object(), "'findBook' is a 'Book', of which a document has to select fields."),
		("{ findBook(id: 1) { id { a } } }", json.object(), "'id' is a 'Long!', which has no fields."),
		("{ findBook { id } }", json.object(), "id: This is required, and of the type Long!."),
		("{ findBook(id: 1, id: 2) { id } }", json.object(), "id: This is given twice."),
		("{ findBook(id: \"1\") { id } }", json.object(), "id: Expected Long, but found \"1\"."),
		("{ findBook(id: 1) { id: title id } }", json.object(), "There are several fields with the name 'id', which have different meanings. Give one of them another name."),
		("{ findBook(id: 1) { id } findBook(id: 2) { id } }", json.object(), "There are several fields with the name 'findBook', which have different arguments. Give one of them another name."),
		("{ findBook(id: 1) { ... on Author { id } } }", json.object(), "A 'Book' is never a 'Author'."),
		("{ findBook(id: 1) { ...A } }", json.object(), "There is no fragment 'A'."),
		("{ findBook(id: 1) { ...A } } fragment A on Book { ...A }", json.object(), "The fragment 'A' contains itself."),
		("{ findBook(id: $id) { id } }", json.object(), "There is no variable '$id'."),
		("query ($id: Long) { findBook(id: $id) { id } }", json.object(), "'$id' is of the type 'Long', but 'Long!' is expected."),
		("query ($id: Long!) { findBook(id: $id) { id } }", json.object(), "$id: This variable is required."),
		("query ($id: Long!) { findBook(id: $id) { id } }", json.object(id = "x"), "$id: Expected Long, but found \"x\"."),
		("{ findBook(id: 1) @what { id } }", json.object(), "There is no directive '@what'."),
		("{ area(value: {circle: {radius: 1}, square: {side: 1}}) }", json.object(), "value: FigureInput needs exactly one member."),
		("subscription { a: newBooks(count: 1) { id } b: newBooks(count: 1) { id } }", json.object(), "A subscription has exactly one field."),
		("{ a: listBooks(first: 0) { id } }", json.object(), "$.first: Expected at least 1."),
		("mutation { burnBook(value: 1) addBook(title: \"\") { id } }", json.object(), "$.title: Expected at least 1 character."),
	)
	testing.each(rows, ((query, variables, message)) {
		(status, body) = answer_of(library(), query, variables)
		messages = json.get(json.parse(body), "errors")
			|> (#Some(errors : Array[Json])) { arrays.map(errors, (error) { json.get(error, "message") }) }
			 & (_) { arrays.of() }
		testing.equal((status, messages), (422, arrays.of(#Some[Json](message))))
	})
}

an_error_leaves_the_rest = () {
	testing.equal(
		answer_of(library(), "{ a: findBook(id: 4) { id } b: findBook(id: 1) { id } c: findBook(id: 9) { id } }"),
		(294, "{\"errors\":[{\"extensions\":{\"code\":\"NoSuchBook\",\"error\":{\"$type\":\"NoSuchBook\",\"id\":4},\"status\":404},\"locations\":[{\"column\":3,\"line\":1}],\"message\":\"#NoSuchBook(id = 4)\",\"path\":[\"a\"]},{\"extensions\":{\"code\":\"Lent\",\"error\":{\"$type\":\"Lent\",\"to_whom\":\"Harriet\"},\"status\":409},\"locations\":[{\"column\":55,\"line\":1}],\"message\":\"#Lent(to_whom = \\\"Harriet\\\")\",\"path\":[\"c\"]}],\"data\":{\"a\":null,\"b\":{\"id\":1},\"c\":null}}"),
	)
}

// heard runs 'body' with a handler, and returns what the library was heard to do meanwhile.
heard = [N](body : (http.Handler[()]) <- (..N) -> ()) -> Array[String] {
	notes = queues.unbounded[String]()
	body(bound(graphql.handler(handlers_with(notes.offer), links_with(notes.offer))))
	notes.close()
	queues.drain(notes)
}

a_link_is_asked_once_for_each_place = () {
	rows : Array[(String, Array[String])] = arrays.of(
		("{ listBooks { id } }", arrays.of()),
		("{ listBooks { author { name } } }", arrays.of("authors of 3")),
		("{ listBooks { author { name } a: author { id } } }", arrays.of("authors of 3", "authors of 3")),
		("{ listBooks { author { books { author { name } } } } }", arrays.of("authors of 3", "books of 3", "authors of 5")),
		("{ listBooks(size: small) { author { ...A ...A } } } fragment A on Author { books { id } }", arrays.of("authors of 1", "books of 1")),
	)
	testing.each(rows, ((query, notes)) { testing.equal(heard((handler) { testing.equal(answer_of(handler, query).0, 200) }), notes) })
	testing.step("its answers are as many", () {
		short = graphql.link(book, "author", schemas.nothing, author, (_, _) { arrays.take(authors, 1) })
		handler = graphql.handler(handlers_with(quiet), arrays.of(short))
		testing.equal(
			testing.panics(() { answer_of(handler, "{ listBooks { author { id } } }") }),
			"graphql.link: the link 'author' of 'Book' has 1 answers for 3 values.",
		)
	})
	testing.step("it reads the data that it belongs to", () {
		other = @schemas.of((pages = schemas.int)) |> schemas.named("Book")
		misread = graphql.link(other, "author", schemas.nothing, author, (_, _) { arrays.of() })
		handler = graphql.handler(handlers_with(quiet), arrays.of(misread))
		testing.equal(
			testing.panics(() { answer_of(handler, "{ listBooks { author { id } } }") }),
			"graphql.link: the link 'author' cannot read a 'Book': $.pages: This member is required.",
		)
	})
}

changes_happen_in_their_order = () {
	query = "mutation { " <> strings.join(arrays.map(arrays.range(0, 20), (id) { "a" <> show(id) <> ": burnBook(value: " <> show(id) <> ")" }), " ") <> " }"
	testing.equal(
		heard((handler) { testing.equal(answer_of(handler, query).0, 200) }),
		arrays.map(arrays.range(0, 20), (id) { "burned " <> show(id) }),
	)
}

a_document_has_a_size = () {
	small = graphql.handler(handlers_with(quiet), links_with(quiet), levels = 4, fields = 10, batch = 2)
	rows : Array[(String, String)] = arrays.of(
		("{ listBooks { author { books { author { id } } } } }", "The document asks for more than 4 levels of fields."),
		("{ a: listBooks { ...A } b: listBooks { ...A } } fragment A on Book { id title size authorId }", "The document asks for more than 10 fields."),
		("{ listBooks { author { id } } }", "'author' is asked for more than 2 times. Ask for shorter lists."),
		("{ __schema { types { fields { type { fields { type { fields { name } } } } } } } }", "'__schema' cannot ask for lists of types within each other this often."),
	)
	testing.each(rows, ((query, message)) {
		(status, body) = answer_of(small, query)
		testing.equal(status, 422)
		testing.contains(body, "\"message\":\"" <> message <> "\"")
	})
	testing.step("a ring of many fragments is read quickly", () {
		ring = strings.join(arrays.map(arrays.range(0, 1500), (n) { "fragment F" <> show(n) <> " on Query { ...F" <> show({ n + 1 } % 1500) <> " }" }), " ")
		status = tasks.timeout(time.seconds(20), () { answer_of(library(), "{ ...F0 } " <> ring).0 })
		testing.equal(status, #Some(422))
	})
}

// ---- HTTP ----

json_type = ("Content-Type", "application/json")
new_client = ("Accept", "application/graphql-response+json")
old_client = ("Accept", "application/json")
figures_query = "{\"query\":\"{ figures { __typename } }\"}"

post = (body : String, headers : Array[(String, String)]) { http.request("POST", address, body = body, headers = headers) }

get = (query : String, headers : Array[(String, String)] = arrays.of()) { http.request("GET", address <> query, headers = headers) }

a_response_has_a_status = () {
	rows : Array[(String, http.#Request, Int, String)] = arrays.of(
		("whole", post(figures_query, arrays.of(json_type, new_client)), 200, "application/graphql-response+json"),
		("whole, for an older client", post(figures_query, arrays.of(json_type, old_client)), 200, "application/json"),
		("whole, for one that says nothing", post(figures_query, arrays.of(json_type)), 200, "application/json"),
		("whole, for one that knows both", post(figures_query, arrays.of(json_type, ("Accept", "application/json;q=0.9, application/graphql-response+json"))), 200, "application/graphql-response+json"),
		("in part", post("{\"query\":\"{ findBook(id: 9) { id } }\"}", arrays.of(json_type, old_client)), 294, "application/json"),
		("no JSON", post("{", arrays.of(json_type, new_client)), 400, "application/graphql-response+json"),
		("no document", post("{\"query\":\"{\"}", arrays.of(json_type, old_client)), 400, "application/graphql-response+json"),
		("no query", post("{}", arrays.of(json_type, new_client)), 422, "application/graphql-response+json"),
		("variables that are none", post("{\"query\":\"{ a }\",\"variables\":[]}", arrays.of(json_type, new_client)), 422, "application/graphql-response+json"),
		("two operations", post("{\"query\":\"query A { figures { __typename } } query B { figures { __typename } }\"}", arrays.of(json_type, new_client)), 422, "application/graphql-response+json"),
		("one of two operations", post("{\"query\":\"query A { figures { __typename } } query B { figures { __typename } }\",\"operationName\":\"B\"}", arrays.of(json_type, new_client)), 200, "application/graphql-response+json"),
		("another type", post(figures_query, arrays.of(("Content-Type", "text/plain"), new_client)), 415, "application/graphql-response+json"),
		("nothing that it takes", post(figures_query, arrays.of(json_type, ("Accept", "text/html"))), 406, "application/graphql-response+json"),
		("a subscription at once", post("{\"query\":\"subscription { newBooks(count: 1) { id } }\"}", arrays.of(json_type, new_client)), 406, "application/graphql-response+json"),
		("with GET", get("?query=%7B%20figures%20%7B%20__typename%20%7D%20%7D", arrays.of(new_client)), 200, "application/graphql-response+json"),
		("with GET and variables", get("?query=query%20(%24id%3A%20Long!)%20%7B%20findBook(id%3A%20%24id)%20%7B%20id%20%7D%20%7D&variables=%7B%22id%22%3A1%7D"), 200, "application/json"),
		("with GET and nothing", get(""), 422, "application/graphql-response+json"),
		("another protocol over a WebSocket", get("", arrays.of(("Upgrade", "websocket"), ("Sec-WebSocket-Protocol", "graphql-ws"))), 400, "application/graphql-response+json"),
	)
	handler = library()
	testing.each(rows, ((_, request, status, media_type)) {
		response = handler(request)
		testing.equal((response.status, http.media_type(response)), (status, #Some(media_type)))
	})
}

a_refused_method_says_which_are_allowed = () {
	handler = library()
	answers = (request : http.#Request) {
		response = handler(request)
		(response.status, http.media_type(response), http.header(response, "Allow"))
	}
	mutation = get("?query=mutation%20%7B%20burnBook(value%3A%201)%20%7D", arrays.of(new_client))
	refused = #Some("application/graphql-response+json")
	testing.equal(answers(mutation), (405, refused, #Some("POST")))
	put = http.request("PUT", address, body = figures_query, headers = arrays.of(json_type))
	testing.equal(answers(put), (405, refused, #Some("GET, POST")))
}

a_subscription_is_a_stream_of_events = () {
	events = arrays.of(("Accept", "text/event-stream"))
	rows : Array[(String, Array[String])] = arrays.of(
		("subscription { newBooks(count: 2) { title author { name } } }", arrays.of(
			"next {\"data\":{\"newBooks\":{\"title\":\"Emma\",\"author\":{\"name\":\"Jane\"}}}}",
			"next {\"data\":{\"newBooks\":{\"title\":\"Poems\",\"author\":{\"name\":\"Emily\"}}}}",
			"complete ",
		)),
		("{ findBook(id: 1) { id } }", arrays.of("next {\"data\":{\"findBook\":{\"id\":1}}}", "complete ")),
		("{ what }", arrays.of(
			"next {\"errors\":[{\"extensions\":{\"status\":404},\"locations\":[{\"column\":3,\"line\":1}],\"message\":\"'Query' has no field 'what'.\"}]}",
			"complete ",
		)),
	)
	testing.each(rows, ((query, expected)) {
		response = library()(asked(query, headers = events))
		found = coroutines.collect((yield : (String) -> ()) {
			http.each_event(response, (event) { yield(event.name <> " " <> event.data) })
		})
		testing.equal((http.media_type(response), found), (#Some("text/event-stream"), expected))
	})
}

// ---- WebSockets ----

// said returns what a server sends to a client that sends these messages, and why it closes the connection.
said = (messages : Array[String]) {
	http.fixed(library(), () {
		http.connect(address, (socket) {
			arrays.each(messages, socket.send)
			received = coroutines.collect((yield : (String) -> ()) {
				rest = () -> () {
					socket.receive()
					|> (#Some(text : String)) {
						yield(text)
						rest()
					}
					 & (_) { () }
				}
				rest()
			})
			(received, socket.closed())
		}, headers = arrays.of(("Sec-WebSocket-Protocol", "graphql-transport-ws")))
	})
}

begin = "{\"type\":\"connection_init\"}"
begun = "{\"type\":\"connection_ack\"}"

a_socket_follows_its_protocol = () {
	subscribe = "{\"id\":\"1\",\"type\":\"subscribe\",\"payload\":{\"query\":\"subscription { newBooks(count: 1) { id } }\"}}"
	rows : Array[(String, Array[String], Array[String], (Int, String))] = arrays.of(
		("a request before the beginning", arrays.of(subscribe), arrays.of(), (4401, "Unauthorized")),
		("something else first", arrays.of("hello"), arrays.of(), (4400, "Invalid message")),
		("two beginnings", arrays.of(begin, begin), arrays.of(begun), (4429, "Too many initialisation requests")),
		("a message of no type", arrays.of(begin, "{\"type\":\"what\"}"), arrays.of(begun), (4400, "Invalid message")),
		("a request without a query", arrays.of(begin, "{\"id\":\"1\",\"type\":\"subscribe\",\"payload\":{}}"), arrays.of(begun), (4400, "Invalid message")),
		("a request without an id", arrays.of(begin, strings.replace(subscribe, "\"id\":\"1\",", "")), arrays.of(begun), (4400, "Invalid message")),
		("signs of life", arrays.of("{\"type\":\"ping\"}", begin, "{\"type\":\"pong\"}", "{\"type\":\"ping\"}", "end"), arrays.of("{\"type\":\"pong\"}", begun, "{\"type\":\"pong\"}"), (4400, "Invalid message")),
		("the end of nothing", arrays.of(begin, "{\"id\":\"1\",\"type\":\"complete\"}", "end"), arrays.of(begun), (4400, "Invalid message")),
	)
	testing.each(rows, ((_, messages, answers, reason)) { testing.equal(said(messages), (answers, #Some(reason))) })
}

a_socket_carries_several_requests = () {
	// The requests end before the connection does, because the last one waits for the others.
	hold = queues.unbounded[()]()
	// What is cancelled waits here, because it could otherwise take what the other waits for before it notices.
	never = queues.unbounded[()]()
	wait = rpc.query("wait", schemas.int, schemas.int)
	handlers = arrays.of(rpc.handle(wait, (id) {
		id
		|> (1) {
			_ = hold.take()
			()
		}
		 & (3) { hold.offer(()) }
		 & (4) {
			_ = never.take()
			()
		 }
		 & (_) { () }
		id
	}))
	ask = (id : String, value : Int) { "{\"id\":\"" <> id <> "\",\"type\":\"subscribe\",\"payload\":{\"query\":\"{ wait(value: " <> show(value) <> ") }\"}}" }
	http.fixed(graphql.handler(handlers, concurrency = 2), () {
		http.connect(address, (socket) {
			next = () { socket.receive() |> (#Some(text : String)) { text } & (_) { "nothing" } }
			done = (id : String, value : Int) {
				testing.equal(next(), "{\"id\":\"" <> id <> "\",\"type\":\"next\",\"payload\":{\"data\":{\"wait\":" <> show(value) <> "}}}")
				testing.equal(next(), "{\"id\":\"" <> id <> "\",\"type\":\"complete\"}")
			}
			socket.send(begin)
			testing.equal(next(), begun)
			testing.step("a quick request does not wait for a slow one", () {
				socket.send(ask("a", 1))
				socket.send(ask("b", 2))
				done("b", 2)
			})
			testing.step("a request that fails has an error", () {
				socket.send(strings.replace(ask("b", 2), "wait", "what"))
				error = "{\"id\":\"b\",\"type\":\"error\",\"payload\":[{"
				testing.equal(strings.take(next(), strings.length(error)), error)
			})
			testing.step("too many requests at the same time", () {
				socket.send(ask("b", 4))
				socket.send(ask("c", 2))
				testing.equal(next(), "{\"id\":\"c\",\"type\":\"error\",\"payload\":[{\"message\":\"Too many requests run at the same time.\"}]}")
			})
			testing.step("a request can be cancelled, and its id used again", () {
				socket.send("{\"id\":\"b\",\"type\":\"complete\"}")
				socket.send(ask("b", 3))
				_ = arrays.of(next(), next(), next(), next())
				socket.send(ask("a", 2))
				done("a", 2)
			})
			testing.step("an id is that of one request", () {
				socket.send(ask("a", 1))
				socket.send(ask("a", 1))
				testing.equal(socket.receive(), #None())
				testing.equal(socket.closed(), #Some((4409, "Subscriber for a already exists")))
			})
		}, headers = arrays.of(("Sec-WebSocket-Protocol", "graphql-transport-ws")))
	})
}

an_id_belongs_to_the_last_request = () {
	// A handler that computes notices only at its end that nobody wants the answer. By then the id can be that of
	// another.
	compute = rpc.subscription("compute", schemas.nothing, schemas.int)
	follow = rpc.subscription("follow", schemas.nothing, schemas.int)
	begun_ones = queues.unbounded[String]()
	never = queues.unbounded[()]()
	states.cell(#True(), (goes_on : () -> Bool, change : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) {
		count = (number : Int) -> Int { @if(goes_on(), count(number + 1), number) }
		handlers = arrays.of(
			rpc.publish(compute, (_, _) {
				begun_ones.offer("compute")
				_ = count(0)
				()
			}),
			rpc.publish(follow, (_, _) {
				begun_ones.offer("follow")
				_ = never.take()
				()
			}),
		)
		ask = (id : String, query : String) { "{\"id\":\"" <> id <> "\",\"type\":\"subscribe\",\"payload\":{\"query\":\"" <> query <> "\"}}" }
		http.fixed(graphql.handler(handlers), () {
			http.connect(address, (socket) {
				socket.send(begin)
				testing.equal(socket.receive(), #Some(begun))
				socket.send(ask("a", "subscription { compute }"))
				testing.equal(begun_ones.take(), #Some("compute"))
				socket.send("{\"id\":\"a\",\"type\":\"complete\"}")
				socket.send(ask("a", "subscription { follow }"))
				testing.equal(begun_ones.take(), #Some("follow"))
				change(#False())
				// The answers to these say that some time has passed.
				answers = arrays.map(arrays.range(0, 100), (_) {
					socket.send(ask("b", "{ __typename }"))
					(socket.receive(), socket.receive())
				})
				answered = (
					#Some("{\"id\":\"b\",\"type\":\"next\",\"payload\":{\"data\":{\"__typename\":\"Query\"}}}"),
					#Some("{\"id\":\"b\",\"type\":\"complete\"}"),
				)
				testing.equal(answers, arrays.init(100, (_) { answered }))
				socket.send(ask("a", "{ __typename }"))
				testing.equal(socket.receive(), #None())
				testing.equal(socket.closed(), #Some((4409, "Subscriber for a already exists")))
			}, headers = arrays.of(("Sec-WebSocket-Protocol", "graphql-transport-ws")))
		})
	})
}

messages_of_a_cancelled_request_do_not_follow = () {
	// A client can use the id of a request at once that it has cancelled. What it receives of the old one comes before
	// anything of the new one.
	numbers = rpc.subscription("numbers", schemas.int, schemas.int)
	handler = rpc.publish(numbers, (sign, publish) {
		go_on = (number : Int) -> () {
			publish(sign * number)
			go_on(number + 1)
		}
		go_on(1)
	})
	ask = (sign : Int) {
		"{\"id\":\"a\",\"type\":\"subscribe\",\"payload\":{\"query\":\"subscription { numbers(value: " <> show(sign) <> ") }\"}}"
	}
	http.fixed(graphql.handler(arrays.of(handler)), () {
		http.connect(address, (socket) {
			is_of = (sign : Int) -> Bool {
				text = socket.receive() |> (#Some(text : String)) { text } & (_) { panic("graphql_test.is_of: the connection has ended.") }
				strings.contains(text, "\"numbers\":-") == { sign < 0 }
			}
			// Reads until the first message of a request.
			reach = (sign : Int) -> () { @if(is_of(sign), (), reach(sign)) }
			socket.send(begin)
			testing.equal(socket.receive(), #Some(begun))
			socket.send(ask(1))
			// How many messages of each request before came after the first message of the next one.
			late = arrays.map(arrays.range(0, 300), (round) {
				sign = @if(round % 2 == 0, -1, 1)
				reach(-sign)
				socket.send("{\"id\":\"a\",\"type\":\"complete\"}")
				socket.send(ask(sign))
				reach(sign)
				arrays.count(arrays.range(0, 20), (_) { not(is_of(sign)) })
			})
			testing.equal(arrays.sum(late), 0)
		}, headers = arrays.of(("Sec-WebSocket-Protocol", "graphql-transport-ws")))
	})
}

// ---- Clients ----

a_client_can_ask_others = () {
	ask = [A, N](body : () <- (..N, rpc.#Remote) -> A, operations : Array[graphql.#Operation] = arrays.of(), levels : Int = 5) -> A {
		work = bound((remote : rpc.#Remote) -> A { body() <- (remote) })
		http.fixed(library(), () { work(graphql.client(address, operations, levels)) })
	}
	testing.step("with a document", () {
		titles = rpc.query("titles", @schemas.of((first = schemas.int)), @schemas.of((list_books = schemas.array(@schemas.of((title = schemas.string, author = @schemas.of((name = schemas.string))))))))
		operation = graphql.operation(titles, "query ($first: Long) { listBooks(first: $first) { title author { name } } }")
		testing.equal(
			ask(() { rpc.call(titles, (first = 1)) }, arrays.of(operation)),
			(list_books = arrays.of((title = "Emma", author = (name = "Jane")))),
		)
	})
	testing.step("as far as it goes", () {
		testing.equal(ask(() { rpc.call(find_shelf, 3) }), nested(3))
		testing.equal(
			testing.raises(() { ask(() { rpc.call(find_shelf, 3) }, levels = 2) }),
			rpc.#Unexpected(status = 200, message = "The answer to 'find_shelf' has a 'Shelf' of which the client asks for nothing. Give it more 'levels'."),
		)
	})
	testing.step("for what the names are here", () {
		testing.equal(
			testing.raises(() { ask(() { rpc.call(add_book, (title = "")) }) }),
			schemas.#Invalid(issues = arrays.of(schemas.#Issue(path = "$.title", message = "Expected at least 1 character."))),
		)
	})
}

an_answer_can_be_none = () {
	call = (response : http.#Response) { http.fixed((_) { response }, () { rpc.call(figures, ()) <- (graphql.client(address)) }) }
	rows = arrays.of(
		(http.text("busy", status = 503), rpc.#Unexpected(status = 503, message = "busy")),
		(http.text("{}"), rpc.#Unexpected(status = 200, message = "The answer is not one of GraphQL.")),
		(http.text("{\"errors\":[{\"message\":\"No.\"},{\"message\":\"Never.\"}]}", status = 422), rpc.#Unexpected(status = 422, message = "No. Never.")),
	)
	testing.each(rows, ((response, error)) { testing.equal(testing.raises(() { call(response) }), error) })
	testing.step("a stream that ends too early", () {
		stream = (_ : http.#Request) { http.events((send) { send(http.event("{\"data\":{\"newBooks\":{\"id\":1,\"title\":\"A\",\"authorId\":1,\"publishedAt\":null,\"size\":\"small\"}}}", name = "next")) }) }
		raised = testing.raises(() {
			http.fixed(stream, () { rpc.subscribe(new_books, (count = 1), (_) { () }) <- (graphql.client(address)) })
		})
		testing.equal(raised, rpc.#Unreachable(message = "The connection was lost before the end of 'new_books'."))
	})
}
