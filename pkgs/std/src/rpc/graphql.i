// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The procedures of 'std/rpc' as GraphQL, in which a client says which parts of an answer it needs:
//
//     server.listen(graphql.handler(handlers), 8080)                     // the server
//     rpc.call(find_book, (id = 7)) <- (graphql.client("http://localhost:8080"))
//
// A query is a field of 'Query', and in the same way a mutation and a subscription. The types follow from the schemas, and
// 'document' writes them down for other tools. Names are those of GraphQL: the procedure 'find_book' is 'findBook', and a
// member 'due_at' is 'dueAt'. The members of an input are the arguments of the field, and any other input is its argument
// 'value'. These are the types:
//
// - 'schemas.int' is a 'Long', which has 64 bits, or an 'Int' if its bounds fit the 32 bits that one has.
// - A record is a type, and a tuple is one with the fields '_0', '_1', and so on.
// - One of several cases is a union of types, or, where it is given, an 'input' of which exactly one member is given.
//   Cases without members, and 'schemas.one_of' for words, are an 'enum'.
// - 'schemas.optional' and a 'schemas.default' can be left out. Nothing else can be null, except the field of a procedure
//   that names errors.
// - What has no fields that are known, such as 'schemas.anything' and a 'schemas.dictionary', is a 'JSON'.
//
// The name of a type is that of its nominal type or of 'schemas.named'. Data without a name has that of its place.
//
// A link adds a member to a type, which is loaded when a client asks for it. It is asked once for everything that one
// place of an answer needs, so a hundred books with their authors are two questions to a database and not a hundred and
// one:
//
//     author_of = graphql.link(book, "author", schemas.nothing, author, (books, _) {
//         authors = load(arrays.distinct(arrays.map(books, (book) { book.author_id })))
//         arrays.map(books, (book) { options.or_panic(maps.get(authors, book.author_id)) })
//     })
//
// An error of a procedure is one of 'errors', whose 'extensions' have its name as 'code', its 'status', and the 'error'
// itself. A request that asks for what is not there, or gives what does not fit, is refused before anything is done.
//
// Requests arrive with 'POST', or with 'GET' if they only ask, as "GraphQL over HTTP" says. A subscription is a stream of
// server-sent events, or runs over a WebSocket with the protocol "graphql-transport-ws".

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/states,
	(if) = std/core,
	(#Null, Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#Http, #Response) = std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#About, #Caller, #Handler, #Procedure, #Remote) = std/rpc,
	std/rpc/api,
	(#Answer, #Link, #Refused, #Request, #Server, memory, prepare, refusal_text) = std/rpc/graphql/execution,
	(with_introspection) = std/rpc/graphql/introspection,
	(#Operation) = std/rpc/graphql/questions,
	std/rpc/graphql/sockets,
	(types_of) = std/rpc/graphql/types,
	(#Limits) = std/rpc/graphql/validation,
	(#Clock) = std/system/clock,
)

(
	#Link(..),
	link,
	handler,
	document,
	#Operation(..),
	operation,
	client,
	connect,
)

// ---- Links ----

// A member 'name' of the type that 'parent' describes, which 'load' finds when a client asks for it. 'load' receives all
// values that need it, and what the client gives, and returns the member of each value, in the same order.
link = [P, I, O, N](
	parent  : schemas.#Schema[P],
	name    : String,
	input   : schemas.#Schema[I],
	output  : schemas.#Schema[O],
	load    : (Array[P], I) <- (..N) -> Array[O],
	summary : String = "",
) -> #Link[(..N)] {
	owner = types.type_name(schemas.shape_name(parent.shape))
	@if(owner == "", panic("graphql: the link '" <> name <> "' belongs to data without a name. Give it one with 'schemas.named'."), ())
	#Link(
		owner = owner,
		about = #About(
			name          = name,
			kind          = "query",
			summary       = summary,
			input         = input.shape,
			output        = output.shape,
			errors        = arrays.of(),
			authenticated = #False(),
		),
		accept = (arguments : Json) {
			read = schemas.decode(input, arguments)
			(values : Array[Json]) {
				parents = arrays.map(values, (value : Json) -> P {
					schemas.validate(parent, value)
					|> (#Ok(found)) { found }
					 & (#Error(issues)) { panic("graphql: the link '" <> name <> "' cannot read a '" <> owner <> "': " <> schemas.report(issues)) }
				})
				arrays.map(load(parents, read), (found : O) -> Json { schemas.encode(output, found) })
			}
		},
	)
}

abouts_of = [N](handlers : Array[#Handler[(..N)]]) -> Array[#About] {
	arrays.map(handlers, (handler : #Handler[(..N)]) -> #About { handler.about })
}

types_for = [N, M](handlers : Array[#Handler[(..N)]], links : Array[#Link[(..M)]]) -> types.#Types {
	types_of(abouts_of(handlers), arrays.map(links, (link : #Link[(..M)]) -> (String, #About) { (link.owner, link.about) }))
}

// The types of these procedures and links in the language of GraphQL, for tools that make clients, and for a file that
// shows what a change of the program changes for its clients.
document = [N, M](handlers : Array[#Handler[(..N)]], links : Array[#Link[(..M)]] = arrays.of()) -> String {
	introspection.document(types_for(handlers, links))
}

// ---- The side that answers ----

answer_kind = "application/graphql-response+json"

// The handler of HTTP that answers these procedures. A client decides how much it asks for, so there are limits: a
// document has at most 'levels' of fields within each other and 'fields' of them, where each use of a fragment counts. A
// link loads its member for at most 'batch' values at once, because lists within lists grow with every level. Over a
// WebSocket, at most 'concurrency' requests of a client run at the same time.
handler = [N](
	handlers    : Array[#Handler[(..N, #Caller)]],
	links       : Array[#Link[(..N, #Caller)]] = arrays.of(),
	levels      : Int = 15,
	fields      : Int = 5000,
	batch       : Int = 10000,
	concurrency : Int = 1024,
) <- (clock : #Clock) -> http.Handler[(..N)] {
	server = #Server(
		types      = with_introspection(types_for(handlers, links)),
		procedures = rpc.by_name(handlers),
		links      = links,
		limits     = #Limits(fields = fields, levels = levels),
		batch      = batch,
		known      = memory(1000000),
	)
	(request : http.#Request) -> #Response {
		@if(
			arrays.contains(http.header_values(request, "Sec-WebSocket-Protocol"), sockets.protocol),
			http.websocket((socket : http.#Socket) { sockets.serve(server, socket, read_request, concurrency, request.headers) <- (clock) }, protocol = sockets.protocol),
			answer(server, request) <- (#Caller(headers = request.headers)),
		)
	}
}

refused = (message : String, status : Int) -> #Refused {
	#Refused(status = status, errors = arrays.of(json.object(message = message)))
}

answer = [N](server : #Server[(..N)], request : http.#Request) -> #Response {
	// A client that takes anything is an older one, unless it knows the name of the type.
	knows = arrays.exists(http.header_values(request, "Accept"), (media_type : String) -> Bool { strings.starts_with(media_type, answer_kind) })
	plain = arrays.of("application/json", answer_kind)
	media_type = http.preferred(request, arrays.append(@if(knows, arrays.reverse(plain), plain), arrays.of("text/event-stream")))
	respond = (text : String, status : Int) -> #Response {
		// A client that does not know the type of the answer relies on the status, and sees only a success as an answer.
		is_old = media_type == #Some("application/json") && status < 300
		http.with_header(http.text(text, status = status), "Content-Type", @if(is_old, "application/json", answer_kind) <> "; charset=utf-8")
	}
	streamed = (write : ((#Answer) -> ()) <- (..N) -> ()) -> #Response {
		http.events((send : (String | http.#Event) -> ()) {
			write((answer : #Answer) { send(http.event(answer.text, name = "next")) })
			send(http.event("", name = "complete"))
		})
	}
	wants_events = media_type == #Some("text/event-stream")
	catch(() {
		@if(
			options.is_some(http.header(request, "Upgrade")),
			raise(refused("A WebSocket needs the protocol '" <> sockets.protocol <> "'.", 400)),
			(),
		)
		asked = asked_in(request)
		prepared = prepare(server, asked)
		@if(
			request.method == "GET" && prepared.kind == "mutation",
			raise(refused("A mutation has to arrive with POST.", 405)),
			(),
		)
		prepared
	})
	|> (#Error(refused : #Refused)) {
		text = refusal_text(refused)
		@if(wants_events, streamed((send : (#Answer) -> ()) { send(#Answer(text = text, status = refused.status)) }), {
			response = respond(text, refused.status)
			@if(refused.status == 405, http.with_header(response, "Allow", @if(request.method == "GET", "POST", "GET, POST")), response)
		})
	}
	 & (#Ok(prepared)) {
		(wants_events, prepared.kind, media_type)
		|> ((#True(), _, _)) { streamed(prepared.run) }
		 & ((_, "subscription", _)) {
			respond(refusal_text(refused("A subscription needs the header 'Accept: text/event-stream', or a WebSocket.", 406)), 406)
		 }
		 & ((_, _, #None())) { respond(refusal_text(refused("The answer can be of the type " <> answer_kind <> ".", 406)), 406) }
		 & (_) {
			states.cell(respond("", 200), (read : () -> #Response, write : (#Response) -> (), _ : ((#Response) -> #Response) -> #Response) -> #Response {
				prepared.run((answer : #Answer) { write(respond(answer.text, answer.status)) })
				read()
			})
		 }
	 }
}

// What a request of HTTP asks.
asked_in = (request : http.#Request) -> #Request {
	json_in = (text : String) -> Json {
		catch(() { json.parse(text) }) |> (#Ok(found)) { found } & (#Error(_)) { raise(refused("The request holds no valid JSON.", 400)) }
	}
	found = request.method
		|> ("GET") {
			member = [N](name : String, read : (String) <- (..N) -> Json) -> Array[(String, Json)] {
				http.query(request, name) |> (#Some(text) ? text != "") { arrays.of((name, read(text))) } & (_) { arrays.of() }
			}
			plain = (text : String) -> Json { text }
			#Some(maps.from_array(arrays.concat(arrays.of(member("query", plain), member("operationName", plain), member("variables", json_in)))))
		}
		 & ("POST") {
			@if(
				http.media_type(request) == "application/json",
				#Some(json_in(http.body_text(request))),
				raise(refused("The body has to be of the type application/json.", 415)),
			)
		 }
		 & (_) { raise(refused("A request arrives with GET or POST.", 405)) }
	options.flat_map(found, read_request)
	|> (#Some(asked)) { asked }
	 & (#None()) { raise(refused("A request has a text 'query', and can have a text 'operationName' and an object 'variables'.", 422)) }
}

// What the members of a request say, or '#None' if they are not those of one.
read_request = (found : Json) -> Option[#Request] {
	given = (name : String) -> Json { json.get(found, name) |> options.default_value(#Null()) }
	(given("query"), given("operationName"), given("variables"))
	|> ((query : String, name : String | #Null, variables : #Map[String, Json] | #Null)) {
		#Some(#Request(
			query     = query,
			operation = name |> (text : String ? text != "") { #Some(text) } & (_) { #None() },
			variables = variables |> (#Null()) { maps.empty() } & (members : #Map[String, Json]) { members },
		))
	}
	 & (_) { #None() }
}

// ---- The side that calls ----

// The document that asks a server of others for what a procedure answers with. The input of the procedure is the variables
// of the document, and its answer is all of the data:
//
//     viewer = rpc.query("viewer", schemas.nothing, @schemas.of((viewer = @schemas.of((login = schemas.string)))))
//     github = graphql.client(url, arrays.of(graphql.operation(viewer, "{ viewer { login } }")))
//
// The names in both are those of i. One of several cases is read by its '__typename', which the document has to ask for.
operation = [I, O, E, K](procedure : #Procedure[I, O, E, K], document : String) -> #Operation {
	#Operation(name = procedure.about.name, document = document)
}

// What calls procedures at the address of a server. A procedure without an operation is the field with its name, and all
// that its answer can have is asked for: of data that contains data of the same type, at most 'levels' of them, and
// deeper data is an '#Unexpected' answer.
client = (url : String, operations : Array[#Operation] = arrays.of(), levels : Int = 5) <- (network : #Http) -> #Remote {
	#Remote(ask = (about : #About, input : Json, action : (Json) -> ()) {
		question = questions.question(about, input, operations, levels)
		streams = about.kind == "subscription"
		request = http.request("POST", url, body = json.stringify(question.message), headers = arrays.of(
			("Content-Type", "application/json; charset=utf-8"),
			("Accept", @if(streams, "text/event-stream", answer_kind <> ", application/json;q=0.9")),
		))
		read = (response : #Response, text : String) {
			value = catch(() { json.parse(text) })
				|> (#Ok(found)) { found }
				 & (#Error(_)) { raise(rpc.#Unexpected(status = response.status, message = text)) }
			questions.take_answer(question, about, value, response.status, action)
		}
		api.reached(() {
			network.receive(request, (response : #Response) {
				@if(http.media_type(response) == "text/event-stream", {
					states.cell(#False(), (ended : () -> Bool, end : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) {
						http.each_event(response, (event : http.#Event) {
							event.name |> ("next") { read(response, event.data) } & ("complete") { end(#True()) } & (_) { () }
						})
						@if(ended(), (), raise(rpc.#Unreachable(message = "The connection was lost before the end of '" <> about.name <> "'.")))
					})
				}, read(response, http.body_text(response)))
			})
		})
	})
}

// Runs 'body' with what calls procedures over a WebSocket, which stays open meanwhile. 'payload' is what the server wants
// to know first, such as who asks.
connect = [A, N](
	url        : String,
	body       : () <- (..N, #Remote) -> A,
	operations : Array[#Operation] = arrays.of(),
	levels     : Int = 5,
	headers    : Array[(String, String)] = arrays.of(),
	payload    : Json = json.object(),
) <- (_ : #Http) -> A {
	sockets.connect(url, body, operations, levels, headers, payload)
}
