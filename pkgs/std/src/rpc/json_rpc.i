// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The procedures of 'std/rpc' as JSON-RPC 2.0, over HTTP, a WebSocket, standard input and output, or whatever else
// carries texts in both directions.
//
//     server.listen(json_rpc.handler(handlers), 8080)                          // HTTP
//     json_rpc.stdio(handlers)                                                 // a line of standard input for each message
//
//     rpc.call(find_book, (id = 7)) <- (json_rpc.client("http://localhost:8080"))
//     http.connect(url, (socket) {
//         json_rpc.connect(json_rpc.over(socket), () { rpc.call(find_book, (id = 7)) })
//     })
//
// The name of the procedure is the method. An input with members is the parameters by name, which another program can
// also give by position; an array or a tuple is the parameters by position, and any other input is the only parameter.
// An error has the status of the procedure as its code, and the error itself as its data. An input that does not fit has
// the code -32602, and the issues as its data.
//
// JSON-RPC knows no subscriptions, but keeps the methods that begin with 'rpc.' for extensions. Each item is a
// notification 'rpc.item' with the 'id' of the call and the 'item', and the answer to the call says that it has ended.
// A caller that leaves sends the notification 'rpc.cancel' with the 'id'. The one that answers then cancels its work, and
// does not answer.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(bound, if, not, show) = std/core,
	(#Null, Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#Http, #Request, #Response, #Socket) = std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#About, #Caller, #Failed, #Handler, #Remote) = std/rpc,
	(#Call, #Channel, #Peer, over) = std/rpc/json_rpc/peers,
	(#Console) = std/system/console,
)

(
	#Channel(..),
	over,
	serve,
	stdio,
	websocket,
	handler,
	connect,
	client,
	described,
	openrpc,
)

// ---- Parameters ----

// The parameters that hold an input. They are always an object or an array, so any other value is the only element of
// one.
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
			@if(
				arrays.length(items) > arrays.length(members),
				raise(schemas.#Invalid(issues = arrays.of(schemas.#Issue(path = "$", message = "Expected at most " <> show(arrays.length(members)) <> " parameters.")))),
				maps.from_array(arrays.zip(arrays.map(members, (member : (String, schemas.Shape)) -> String { member.0 }), items)),
			)
		 }
		 & (#Some(named)) { named }
	}
	 & (_ : schemas.#Dictionary | schemas.#Sequence | schemas.#Tuple) { options.default_value(params, #Null()) }
	 & (_) {
		params
		|> (#None()) { #Null() }
		 & (#Some(items : Array[Json])) { arrays.length(items) == 1 |> (#True()) { arrays.at(items, 0) } & (#False()) { items } }
		 & (#Some(named)) { named }
	 }
}

// ---- The side that answers ----

// The handlers by their names. JSON-RPC keeps those that begin with 'rpc.' for itself.
named = [N](handlers : Array[#Handler[(..N)]]) -> #Map[String, #Handler[(..N)]] {
	known = rpc.by_name(handlers)
	arrays.each(maps.keys(known), (name : String) {
		@if(
			strings.starts_with(name, "rpc.") && name != "rpc.discover",
			panic("json_rpc: '" <> name <> "' cannot be the name of a procedure, because JSON-RPC keeps the names that begin with 'rpc.'."),
			(),
		)
	})
	known
}

// What JSON-RPC does not say about calls, and this module does.
dialect = [N](known : #Map[String, #Handler[(..N)]]) -> peers.#Dialect {
	peers.#Dialect(
		cancel    = "rpc.cancel",
		cancelled = "id",
		belongs = (note : #Call) -> Option[Json] {
			@if(note.method == "rpc.item", options.flat_map(note.params, (params : Json) { json.get(params, "id") }), #None())
		},
		lasts = (call : #Call) -> Bool {
			maps.get(known, call.method)
			|> (#Some(handler)) { handler.about.kind == "subscription" }
			 & (#None()) { #False() }
		},
	)
}

// The answer to a call. Each item of a subscription is a notification. A notification that asks for a subscription asks
// for nothing.
answer = [N](known : #Map[String, #Handler[(..N)]]) -> { (#Call, (String, Json) -> ()) <- (..N) -> Option[Json] } {
	(call : #Call, notify : (String, Json) -> ()) {
		id = options.default_value(call.id, #Null())
		maps.get(known, call.method)
		|> (#None()) { #Some(peers.error(id, -32601, "Method not found")) }
		 & (#Some(handler)) {
			about = handler.about
			streams = about.kind == "subscription"
			@if(streams && options.is_none(call.id), #None(), {
				catch(() { handler.accept(input_of(about.input, call.params)) })
				|> (#Error(schemas.#Invalid(issues))) {
					#Some(peers.error(id, -32602, "Invalid params", #Some(peers.issues_data(issues))))
				}
				 & (#Ok(work)) {
					states.cell(#Null(), (read : () -> Json, write : (Json) -> (), _ : ((Json) -> Json) -> Json) -> Option[Json] {
						received = (item : Json) {
							@if(streams, notify("rpc.item", json.object(id = id, item = item)), write(item))
						}
						catch(() { work(received) })
						|> (#Ok(_)) { #Some(peers.result(id, @if(schemas.is_nothing(about.output), #Null(), read()))) }
						 & (#Error(#Failed(error, status, message))) { #Some(peers.error(id, status, message, #Some(error))) }
					})
				 }
			})
		 }
	}
}

// Answers the calls that arrive on a channel until the other side closes it, at most 'concurrency' at the same time. The
// calls that have arrived by then are still answered; subscriptions end, because nobody could end them any more.
serve = [N](handlers : Array[#Handler[(..N)]], channel : #Channel, concurrency : Int = 1024) -> () {
	known = named(handlers)
	peers.converse(dialect(known), answer(known), channel, concurrency, (_ : #Peer, read : () -> (), finish : () -> ()) {
		read()
		finish()
	})
}

// Answers the calls on standard input, each on a line of its own, with lines on standard output, until the input ends.
// What a handler prints would be taken for a message, so its console writes to standard error.
stdio = [N](handlers : Array[#Handler[(..N, #Console)]], concurrency : Int = 1024) <- (console : #Console) -> () {
	channel = peers.lines()
	serve(handlers, channel, concurrency) <- (#Console(..console, write = console.write_error))
}

// The handler of HTTP that answers a request for a WebSocket with one on which the other side can call these
// procedures, as the caller of the request. What still runs when the connection closes is cancelled.
websocket = [N](handlers : Array[#Handler[(..N, #Caller)]], concurrency : Int = 1024) -> http.Handler[(..N)] {
	known = named(handlers)
	reply = answer(known)
	(request : #Request) -> #Response {
		http.websocket((socket : #Socket) {
			peers.converse(dialect(known), reply, over(socket), concurrency, (_ : #Peer, read : () -> (), _ : () -> ()) {
				read()
			}) <- (#Caller(headers = request.headers))
		})
	}
}

// The handler of HTTP that answers these procedures. Each request is a call or a batch, whose calls run at the same
// time, at most 'concurrency' of them. The response is JSON, or, if there is a subscription among the calls, a stream of
// server-sent events, each of which holds a message.
handler = [N](handlers : Array[#Handler[(..N, #Caller)]], concurrency : Int = 16) -> http.Handler[(..N)] {
	known = named(handlers)
	lasts = dialect(known).lasts
	reply = answer(known)
	(request : #Request) -> #Response {
		value = peers.posted(request)
		calls = peers.read(value)
		all = (notify : (String, Json) -> ()) -> Option[Json] {
			one = (message : #Call | peers.#Answer | peers.#Wrong) -> Option[Json] {
				message
				|> (call : #Call) {
					found = reply(call, notify) <- (#Caller(headers = request.headers))
					@if(options.is_none(call.id), #None(), found)
				}
				 & (other : peers.#Answer | peers.#Wrong) { #Some(peers.error(other.id, -32600, "Invalid Request")) }
			}
			tasks.map(calls, one, concurrency)
			|> arrays.choose((answer : Option[Json]) -> Option[Json] { answer })
			|> peers.together(peers.is_batch(value))
		}
		lasting = (message : #Call | peers.#Answer | peers.#Wrong) -> Bool {
			message |> (call : #Call) { options.is_some(call.id) && lasts(call) } & (_) { #False() }
		}
		@if(
			arrays.exists(calls, lasting),
			peers.streamed(all),
			all((_ : String, _ : Json) { () }) |> (#Some(message)) { http.json(message) } & (#None()) { http.empty() },
		)
	}
}

// ---- The side that calls ----

// What calls the procedures of the server at an address over HTTP.
client = (url : String) <- (network : #Http) -> #Remote {
	#Remote(ask = (about : #About, input : Json, action : (Json) -> ()) {
		message = peers.call(1, about.name, parameters_of(about.input, input))
		found = peers.post(url, message, item(action)) <- (network)
		finish(about, found, action)
	})
}

// Runs 'body' with what calls the procedures of the other side of a channel. This side can have handlers as well, which
// the other side can call meanwhile.
connect = [A, N, M](
	channel     : #Channel,
	body        : () <- (..M, #Remote) -> A,
	handlers    : Array[#Handler[(..N)]] = arrays.of(),
	concurrency : Int = 1024,
) -> A {
	known = named(handlers)
	talk = bound((remote : #Remote) -> A { body() <- (remote) })
	peers.converse(dialect(known), answer(known), channel, concurrency, (peer : #Peer, read : () -> (), _ : () -> ()) -> A {
		scopes.run(() {
			_ = tasks.start(read)
			talk(#Remote(ask = (about : #About, input : Json, action : (Json) -> ()) {
				peer.request(about.name, (_ : Int) { parameters_of(about.input, input) }, item(action))
				|> (#Some(message)) { finish(about, message, action) }
				 & (#None()) { raise(rpc.#Unreachable(message = "The connection was closed before the end of '" <> about.name <> "'.")) }
			}))
		})
	})
}

// Takes the item of a notification.
item = (action : (Json) -> ()) -> { (#Call) -> () } {
	(note : #Call) {
		@if(note.method == "rpc.item", options.flat_map(note.params, (params : Json) { json.get(params, "item") }), #None())
		|> (#Some(found)) { action(found) }
		 & (#None()) { () }
	}
}

// Takes the answer of a call, and raises an error.
finish = (about : #About, message : Json, action : (Json) -> ()) -> () {
	json.get(message, "error") |> (#Some(error)) { raise(peers.refusal(error)) } & (#None()) { () }
	result = json.get(message, "result") |> options.default_value(#Null())
	@if(about.kind == "subscription", (), action(@if(schemas.is_nothing(about.output), json.object(), result)))
}

// ---- Documentation ----

// The handlers with one more, which answers 'rpc.discover' with the document, as OpenRPC says.
described = [N](title : String, version : String, handlers : Array[#Handler[(..N)]]) -> Array[#Handler[(..N)]] {
	document = openrpc(title, version, handlers)
	arrays.append(handlers, arrays.of(
		rpc.handle(rpc.query("rpc.discover", schemas.nothing, schemas.anything), (_ : ()) -> Json { document }),
	))
}

// The OpenRPC document of these procedures. The schemas of named data are under 'components'. For what OpenRPC cannot
// say, a method has members of its own: 'x-item' is the schema of an item of a subscription, and 'x-params' that of all
// the parameters, if they are an array of any length or an object with any names.
openrpc = [N](title : String, version : String, handlers : Array[#Handler[(..N)]]) -> Json {
	listed = arrays.map(handlers, (handler : #Handler[(..N)]) -> #About { handler.about })
	(written, definitions) = schemas.json_schemas(arrays.flat_map(listed, shapes_of), "#/components/schemas/")
	(methods, _) = arrays.fold(
		listed,
		(arrays.of(), 0),
		(state : (Array[Json], Int), about : #About) -> (Array[Json], Int) {
			used = arrays.slice(written, state.1, arrays.length(shapes_of(about)))
			(arrays.append(state.0, arrays.of(method_of(about, used))), state.1 + arrays.length(used))
		},
	)
	json.object(
		openrpc    = "1.3.2",
		info       = json.object(title = title, version = version),
		methods    = methods,
		components = json.object(schemas = definitions),
	)
}

// The parameters of a method: whether they are given by name or by position, those that a document can list, and the shape
// of all of them if it cannot.
Listing = (structure = String, listed = Array[(String, schemas.Shape)], whole = Array[schemas.Shape])

listing = (about : #About) -> Listing {
	schemas.plain(about.input)
	|> (schemas.#Object(members)) {
		optional = (member : (String, schemas.Shape)) -> Bool { schemas.omissible(member.1) }
		names = (listed : Array[(String, schemas.Shape)]) -> Array[String] {
			arrays.map(listed, (member : (String, schemas.Shape)) -> String { member.0 })
		}
		// Those that are required come first in a document, so the positions are those of the list only if they do here.
		(last, first) = arrays.partition(members, optional)
		listed = arrays.append(first, last)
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

// The shapes that the document of a procedure needs, in the order in which 'method_of' takes their schemas.
shapes_of = (about : #About) -> Array[schemas.Shape] {
	parameters = listing(about)
	arrays.concat(arrays.of(
		arrays.of(about.output),
		arrays.map(parameters.listed, (parameter : (String, schemas.Shape)) -> schemas.Shape { parameter.1 }),
		parameters.whole,
		arrays.map(about.errors, (entry : (Int, schemas.Shape)) -> schemas.Shape { entry.1 }),
	))
}

method_of = (about : #About, written : Array[Json]) -> Json {
	streams = about.kind == "subscription"
	parameters = listing(about)
	output = arrays.at(written, 0)
	count = 1 + arrays.length(parameters.listed)
	whole = arrays.slice(written, count, arrays.length(parameters.whole))
	of_errors = arrays.skip(written, count + arrays.length(parameters.whole))
	listed = arrays.map(arrays.zip(parameters.listed, arrays.skip(written, 1)), (entry : ((String, schemas.Shape), Json)) -> Json {
		json.object(name = entry.0.0, required = not(schemas.omissible(entry.0.1)), schema = entry.1)
	})
	errors = arrays.map(arrays.zip(about.errors, of_errors), (entry : ((Int, schemas.Shape), Json)) -> Json {
		json.object(code = entry.0.0, message = "An error of '" <> about.name <> "'.", data = entry.1)
	})
	nothing = json.object(type = "null")
	maps.from_array(arrays.concat(arrays.of(
		arrays.of[(String, Json)](
			("name", about.name),
			("paramStructure", parameters.structure),
			("params", listed),
			("result", json.object(name = "result", schema = @if(streams || schemas.is_nothing(about.output), nothing, output))),
		),
		@if(about.summary == "", arrays.of(), arrays.of(("summary", about.summary))),
		@if(arrays.is_empty(errors), arrays.of(), arrays.of(("errors", errors))),
		@if(streams, arrays.of(("x-item", output)), arrays.of()),
		arrays.map(whole, (schema : Json) -> (String, Json) { ("x-params", schema) }),
	)))
}
