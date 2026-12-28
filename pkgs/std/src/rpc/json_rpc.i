// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The procedures of 'std/rpc' as JSON-RPC 2.0, over HTTP, a WebSocket, standard input and output, or whatever else
// carries texts in both directions.
//
//     server.listen(json_rpc.handler(handlers), 8080)                 // HTTP
//     json_rpc.stdio(handlers)                                        // a line of standard input for each message
//
//     rpc.call(find_book, (id = 7)) <- (json_rpc.client("http://localhost:8080"))
//     http.connect(url, (socket) {
//         json_rpc.connect(json_rpc.over(socket), () { rpc.call(find_book, (id = 7)) })
//     })
//
// The name of the procedure is the method. An input with members is the parameters by name, which another program can
// also give by position; an array or a tuple is the parameters by position, and any other input is the only parameter.
// An error has the status of the procedure as its code, and the error itself as its data. An input that does not fit
// has the code -32602, and the issues as its data.
//
// JSON-RPC knows no subscriptions, but keeps the methods that begin with 'rpc.' for extensions. Each item is a
// notification 'rpc.item' with the 'id' of the call and the 'item', and the answer to the call says that it has ended.
// A caller that leaves sends the notification 'rpc.cancel' with the 'id'. The one that answers then cancels its work,
// and does not answer.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(bound, if, not, show) = std/core,
	(Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#Http, #Request, #Response) = std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Remote) = std/rpc,
	(#Channel, over) = std/rpc/json_rpc/peers,
	(#Console) = std/system/console,
)

(
	#Channel(..),
	over,
	serve,
	stdio,
	websocket,
	handler,
	client,
	connect,
	described,
	openrpc,
)

// ---- Parameters ----

// parameters_of returns the parameters that hold an input. They are always an object or an array, so any other value is
// the only element of one.
parameters_of = (shape : schemas.Shape, input : Json) -> Option[Json] {
	schemas.plain(shape)
	|> (schemas.#Object(members)) { @if(arrays.is_empty(members), #None(), #Some(input)) }
	 & (_ : schemas.#Dictionary | schemas.#Sequence | schemas.#Tuple) { #Some(input) }
	 & (_) { #Some(arrays.of(input)) }
}

input_of = (shape : schemas.Shape, params : Option[Json]) -> Json {
	schemas.plain(shape)
	|> (schemas.#Object(members)) {
		params
		|> (#None()) { json.object() }
		 & (#Some(items : Array[Json])) {
			@if(arrays.length(items) > arrays.length(members), {
				message = "Expected at most " <> show(arrays.length(members)) <> " parameters."
				raise(schemas.#Invalid(issues = arrays.of(schemas.#Issue(path = "$", message = message))))
			}, maps.from_array(arrays.zip(arrays.map(members, ((name, _)) { name }), items)))
		 }
		 & (#Some(object)) { object }
	}
	 & (_ : schemas.#Dictionary | schemas.#Sequence | schemas.#Tuple) { options.default_value(params, json.#Null()) }
	 & (_) {
		params
		|> (#None()) { json.#Null() }
		 & (#Some(items : Array[Json])) { @if(arrays.length(items) == 1, arrays.at(items, 0), items) }
		 & (#Some(object)) { object }
	 }
}

// ---- The side that answers ----

// by_method returns the handlers by their methods. It panics for a name that JSON-RPC keeps for itself, one that begins
// with 'rpc.'; 'function' is what serves them, which the message of the panic names.
by_method = [N](handlers : Array[rpc.#Handler[(..N)]], function : String) -> #Map[String, rpc.#Handler[(..N)]] {
	known = rpc.by_name(handlers)
	arrays.each(maps.keys(known), (name) {
		@if(
			strings.starts_with(name, "rpc.") && name != "rpc.discover",
			panic(function <> ": '" <> name <> "' cannot be the name of a procedure, because JSON-RPC keeps the names that begin with 'rpc.'."),
			(),
		)
	})
	known
}

// dialect returns what JSON-RPC does not say about calls, and this module does.
dialect = [N](known : #Map[String, rpc.#Handler[(..N)]]) -> peers.#Dialect {
	peers.#Dialect(
		cancel    = "rpc.cancel",
		cancelled = "id",
		belongs = (note : peers.#Call) -> Option[Json] {
			@if(note.method == "rpc.item", options.flat_map(note.params, (params : Json) { json.get(params, "id") }), #None())
		},
		lasts = (call : peers.#Call) -> Bool {
			maps.get(known, call.method)
			|> (#Some(handler)) { handler.about.kind == "subscription" }
			 & (#None()) { #False() }
		},
	)
}

// answer returns what answers a call. Each item of a subscription is a notification. A notification that asks for a
// subscription asks for nothing.
answer = [N](known : #Map[String, rpc.#Handler[(..N)]]) -> { (peers.#Call, (String, Json) -> ()) <- (..N) -> Option[Json] } {
	(call : peers.#Call, notify : (String, Json) -> ()) {
		id = options.default_value(call.id, json.#Null())
		maps.get(known, call.method)
		|> (#None()) { #Some(peers.error(id, code = -32601, message = "Method not found")) }
		 & (#Some(handler)) {
			about = handler.about
			streams = about.kind == "subscription"
			@if(streams && options.is_none(call.id), #None(), {
				catch(() { handler.accept(input_of(about.input, call.params)) })
				|> (#Error(schemas.#Invalid(issues))) {
					#Some(peers.error(id, code = -32602, message = "Invalid params", detail = #Some(peers.issues_data(issues))))
				}
				 & (#Ok(work)) {
					states.cell(json.#Null(), (read : () -> Json, write : (Json) -> (), _ : ((Json) -> Json) -> Json) -> Option[Json] {
						received = (item : Json) {
							@if(streams, notify("rpc.item", json.object(id = id, item = item)), write(item))
						}
						catch(() { work(received) })
						|> (#Ok(_)) { #Some(peers.result(id, @if(schemas.is_nothing(about.output), json.#Null(), read()))) }
						 & (#Error(rpc.#Failed(error, status, message))) {
							#Some(peers.error(id, code = status, message = message, detail = #Some(error)))
						 }
					})
				 }
			})
		 }
	}
}

// answer_channel answers the calls of the handlers that arrive on a channel until the other side closes it.
answer_channel = [N](known : #Map[String, rpc.#Handler[(..N)]], channel : #Channel, concurrency : Int) -> () {
	peers.converse(dialect(known), answer(known), channel, concurrency, (_ : peers.#Peer, read : () -> (), finish : () -> ()) {
		read()
		finish()
	})
}

// serve answers the calls that arrive on a channel until the other side closes it, at most 'concurrency' at the same
// time. The calls that have arrived by then are still answered; subscriptions end, because nobody could end them any
// more. It panics for a procedure whose name begins with 'rpc.'.
serve = [N](handlers : Array[rpc.#Handler[(..N)]], channel : #Channel, concurrency : Int = 1024) -> () {
	answer_channel(by_method(handlers, "json_rpc.serve"), channel, concurrency)
}

// stdio answers the calls on standard input, each on a line of its own, with lines on standard output, until the input
// ends. What a handler prints would be taken for a message, so its console writes to standard error. It panics for a
// procedure whose name begins with 'rpc.'.
stdio = [N](handlers : Array[rpc.#Handler[(..N, #Console)]], concurrency : Int = 1024) <- (console : #Console) -> () {
	known = by_method(handlers, "json_rpc.stdio")
	channel = peers.lines()
	answer_channel(known, channel, concurrency) <- (#Console(..console, write = console.write_error))
}

// websocket returns the handler of HTTP that answers a request for a WebSocket with one on which the other side can
// call these procedures, as the caller of the request. What still runs when the connection closes is cancelled. It
// panics for a procedure whose name begins with 'rpc.'.
websocket = [N](handlers : Array[rpc.#Handler[(..N, rpc.#Caller)]], concurrency : Int = 1024) -> http.Handler[(..N)] {
	known = by_method(handlers, "json_rpc.websocket")
	reply = answer(known)
	(request : #Request) -> #Response {
		http.websocket((socket : http.#Socket) {
			peers.converse(dialect(known), reply, over(socket), concurrency, (_ : peers.#Peer, read : () -> (), _ : () -> ()) {
				read()
			}) <- (rpc.#Caller(headers = request.headers))
		})
	}
}

// handler returns the handler of HTTP that answers these procedures. Each request is a call or a batch, whose calls run
// at the same time, at most 'concurrency' of them. The response is JSON, or, if there is a subscription among the
// calls, a stream of server-sent events, each of which holds a message. It panics for a procedure whose name begins
// with 'rpc.'.
handler = [N](handlers : Array[rpc.#Handler[(..N, rpc.#Caller)]], concurrency : Int = 16) -> http.Handler[(..N)] {
	known = by_method(handlers, "json_rpc.handler")
	lasts = dialect(known).lasts
	reply = answer(known)
	(request : #Request) -> #Response {
		value = peers.posted(request)
		calls = peers.read(value)
		answer_all = (notify : (String, Json) -> ()) -> Option[Json] {
			answer_one = (message : peers.#Call | peers.#Answer | peers.#Wrong) -> Option[Json] {
				message
				|> (call : peers.#Call) {
					answer = reply(call, notify) <- (rpc.#Caller(headers = request.headers))
					@if(options.is_none(call.id), #None(), answer)
				}
				 & (other : peers.#Answer | peers.#Wrong) {
					#Some(peers.error(other.id, code = -32600, message = "Invalid Request"))
				 }
			}
			tasks.map(calls, answer_one, concurrency)
			|> arrays.choose((answer : Option[Json]) -> Option[Json] { answer })
			|> peers.together(batched = peers.is_batch(value))
		}
		lasting = (message : peers.#Call | peers.#Answer | peers.#Wrong) -> Bool {
			message |> (call : peers.#Call) { options.is_some(call.id) && lasts(call) } & (_) { #False() }
		}
		@if(
			arrays.exists(calls, lasting),
			peers.streamed(answer_all),
			answer_all((_ : String, _ : Json) { () }) |> (#Some(message)) { http.json(message) } & (#None()) { http.empty() },
		)
	}
}

// ---- The side that calls ----

// client returns what calls the procedures of the server at an address over HTTP.
client = (url : String) <- (client : #Http) -> #Remote {
	#Remote(ask = (about : rpc.#About, input : Json, action : (Json) -> ()) {
		message = peers.call(id = 1, about.name, parameters_of(about.input, input))
		answer = peers.post(url, message, item(action)) <- (client)
		finish(about, answer, action)
	})
}

// connect runs 'body' with what calls the procedures of the other side of a channel. This side can have handlers as
// well, which the other side can call meanwhile. It panics for a procedure of this side whose name begins with 'rpc.'.
connect = [A, N, M](
	channel     : #Channel,
	body        : () <- (..M, #Remote) -> A,
	handlers    : Array[rpc.#Handler[(..N)]] = arrays.of(),
	concurrency : Int = 1024,
) -> A {
	known = by_method(handlers, "json_rpc.connect")
	run_body = bound((remote : #Remote) -> A { body() <- (remote) })
	peers.converse(dialect(known), answer(known), channel, concurrency, (peer : peers.#Peer, read : () -> (), _ : () -> ()) -> A {
		scopes.run(() {
			_ = tasks.start(read)
			run_body(#Remote(ask = (about : rpc.#About, input : Json, action : (Json) -> ()) {
				peer.request(about.name, (_ : Int) { parameters_of(about.input, input) }, item(action))
				|> (#Some(message)) { finish(about, message, action) }
				 & (#None()) {
					message = "The connection was closed before the end of '" <> about.name <> "'."
					raise(rpc.#Unreachable(message = message))
				 }
			}))
		})
	})
}

// item returns what passes the item of a notification to 'action'.
item = (action : (Json) -> ()) -> { (peers.#Call) -> () } {
	(note : peers.#Call) {
		@if(note.method == "rpc.item", options.flat_map(note.params, (params : Json) { json.get(params, "item") }), #None())
		|> (#Some(data)) { action(data) }
		 & (#None()) { () }
	}
}

// finish passes the result of an answer to 'action', or raises its error.
finish = (about : rpc.#About, message : Json, action : (Json) -> ()) -> () {
	json.get(message, "error") |> (#Some(error)) { raise(peers.refusal(error)) } & (#None()) { () }
	result = json.get(message, "result") |> options.default_value(json.#Null())
	@if(about.kind == "subscription", (), action(@if(schemas.is_nothing(about.output), json.object(), result)))
}

// ---- Documentation ----

// described returns the handlers with one more, which answers 'rpc.discover' with the document, as OpenRPC says.
described = [N](title : String, version : String, handlers : Array[rpc.#Handler[(..N)]]) -> Array[rpc.#Handler[(..N)]] {
	document = openrpc(title, version, handlers)
	arrays.append(handlers, arrays.of(
		rpc.handle(rpc.query("rpc.discover", schemas.nothing, schemas.anything), (_ : ()) -> Json { document }),
	))
}

// openrpc returns the OpenRPC document of these procedures. The schemas of named data are under 'components'. For what
// OpenRPC cannot say, a method has members of its own: 'x-item' is the schema of an item of a subscription, and
// 'x-params' that of all the parameters, if they are an array of any length or an object with any names.
openrpc = [N](title : String, version : String, handlers : Array[rpc.#Handler[(..N)]]) -> Json {
	abouts = arrays.map(handlers, (handler : rpc.#Handler[(..N)]) -> rpc.#About { handler.about })
	(json_schemas, definitions) = schemas.json_schemas(arrays.flat_map(abouts, shapes_of), "#/components/schemas/")
	(methods, _) = arrays.fold(
		abouts,
		(arrays.of(), 0),
		((methods : Array[Json], start : Int), about : rpc.#About) -> (Array[Json], Int) {
			used = arrays.slice(json_schemas, start, arrays.length(shapes_of(about)))
			(arrays.append(methods, arrays.of(method_of(about, used))), start + arrays.length(used))
		},
	)
	json.object(
		openrpc    = "1.3.2",
		info       = json.object(title = title, version = version),
		methods    = methods,
		components = json.object(schemas = definitions),
	)
}

// Listing is the parameters of a method: whether they are given by name or by position, those that a document can list,
// and the shape of all of them if it cannot.
Listing = (structure = "either" | "by-name" | "by-position", listed = Array[(String, schemas.Shape)], whole = Array[schemas.Shape])

listing = (about : rpc.#About) -> Listing {
	schemas.plain(about.input)
	|> (schemas.#Object(members)) {
		is_omissible = ((_ : String, shape : schemas.Shape)) -> Bool { schemas.is_omissible(shape) }
		names = (listed : Array[(String, schemas.Shape)]) -> Array[String] { arrays.map(listed, ((name, _)) { name }) }
		// Those that are required come first in a document, so the positions are those of the list only if they do
		// here.
		(omissible, required) = arrays.partition(members, is_omissible)
		listed = arrays.append(required, omissible)
		(structure = @if(names(listed) == names(members), "either", "by-name"), listed = listed, whole = arrays.of())
	}
	 & (schemas.#Tuple(items)) {
		numbers = arrays.map(arrays.range(0, arrays.length(items)), (index : Int) -> String { show(index) })
		(structure = "by-position", listed = arrays.zip(numbers, items), whole = arrays.of())
	 }
	 & (_ : schemas.#Sequence) { (structure = "by-position", listed = arrays.of(), whole = arrays.of(about.input)) }
	 & (_ : schemas.#Dictionary) { (structure = "by-name", listed = arrays.of(), whole = arrays.of(about.input)) }
	 & (_) { (structure = "by-position", listed = arrays.of(("input", about.input)), whole = arrays.of()) }
}

// shapes_of returns the shapes that the document of a procedure needs, in the order in which 'method_of' takes their
// schemas.
shapes_of = (about : rpc.#About) -> Array[schemas.Shape] {
	parameters = listing(about)
	arrays.concat(arrays.of(
		arrays.of(about.output),
		arrays.map(parameters.listed, ((_, shape)) { shape }),
		parameters.whole,
		arrays.map(about.errors, ((_, shape)) { shape }),
	))
}

method_of = (about : rpc.#About, json_schemas : Array[Json]) -> Json {
	streams = about.kind == "subscription"
	parameters = listing(about)
	output = arrays.at(json_schemas, 0)
	count = 1 + arrays.length(parameters.listed)
	whole = arrays.slice(json_schemas, count, arrays.length(parameters.whole))
	error_schemas = arrays.skip(json_schemas, count + arrays.length(parameters.whole))
	listed = arrays.map(arrays.zip(parameters.listed, arrays.skip(json_schemas, 1)), (((name, shape), schema)) {
		json.object(name = name, required = not(schemas.is_omissible(shape)), schema = schema)
	})
	errors = arrays.map(arrays.zip(about.errors, error_schemas), (((status, _), schema)) {
		json.object(code = status, message = "An error of '" <> about.name <> "'.", data = schema)
	})
	null_schema = json.object(type = "null")
	maps.from_array(arrays.concat(arrays.of(
		arrays.of[(String, Json)](
			("name", about.name),
			("paramStructure", parameters.structure),
			("params", listed),
			("result", json.object(name = "result", schema = @if(streams || schemas.is_nothing(about.output), null_schema, output))),
		),
		@if(about.summary == "", arrays.of(), arrays.of(("summary", about.summary))),
		@if(arrays.is_empty(errors), arrays.of(), arrays.of(("errors", errors))),
		@if(streams, arrays.of(("x-item", output)), arrays.of()),
		arrays.map(whole, (schema : Json) -> (String, Json) { ("x-params", schema) }),
	)))
}
