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
	std/api,
	std/arrays,
	(Bytes) = std/bytes,
	(#Console) = std/console,
	(bound, if, not, show) = std/core,
	std/encoding,
	(catch, raise) = std/failures,
	(#Http, #Request, #Response, #Socket) = std/http,
	(#Null, Json) = std/json,
	(#Map) = std/maps,
	(#None, #Some, Option) = std/options,
	(#Queue) = std/queues,
	(#Error, #Ok) = std/results,
	(#About, #Failed, #Handler, #Remote, RpcError) = std/rpc,
	data = std/schema,
	(ensure) = std/scopes,
	std/states,
	std/strings,
	std/tasks,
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

// ---- Messages ----

// A call of a method. One without an 'id' is a notification, which nobody answers.
#Call = (id = Option[Json], method = String, params = Option[Json])

// The answer to the call with this 'id'.
#Answer = (id = Json, message = Json)

// What is neither.
#Wrong = (id = Json)

read_message = (value : Json) -> #Call | #Answer | #Wrong {
	id = json.get(value, "id")
	known = id |> (#None()) { #True() } & (#Some(_ : String | Int | Float | #Null)) { #True() } & (_) { #False() }
	params = json.get(value, "params")
	structured = params |> (#None()) { #True() } & (#Some(_ : Array[Json] | #Map[String, Json])) { #True() } & (_) { #False() }
	own = id |> (#Some(found : String | Int | Float)) -> Json { found } & (_) -> Json { #Null() }
	answers = options.is_some(json.get(value, "result")) || options.is_some(json.get(value, "error"))
	@if(
		json.get(value, "jsonrpc") == #Some("2.0") && known,
		json.get(value, "method")
		|> (#Some(method : String)) { @if(structured, #Call(id = id, method = method, params = params), #Wrong(id = own)) }
		 & (_) { @if(answers && options.is_some(id), #Answer(id = own, message = value), #Wrong(id = own)) },
		#Wrong(id = own),
	)
}

// The messages of a text that holds JSON. An array of them is a batch.
messages_of = (value : Json) -> Array[#Call | #Answer | #Wrong] {
	value
	|> (items : Array[Json]) { @if(arrays.is_empty(items), arrays.of(#Wrong(id = #Null())), arrays.map(items, read_message)) }
	 & (one) { arrays.of(read_message(one)) }
}

is_batch = (value : Json) -> Bool { value |> (items : Array[Json]) { not(arrays.is_empty(items)) } & (_) { #False() } }

call_message = (id : Int, about : #About, input : Json) -> Json {
	base = maps.of_array(arrays.of(("jsonrpc", "2.0"), ("id", id), ("method", about.name)))
	parameters_of(about.input, input) |> (#Some(params)) { maps.insert(base, "params", params) } & (#None()) { base }
}

notification = (method : String, params : Json) -> Json { json.object(("jsonrpc", "2.0"), ("method", method), ("params", params)) }

result_message = (id : Json, result : Json) -> Json { json.object(("jsonrpc", "2.0"), ("id", id), ("result", result)) }

error_message = (id : Json, code : Int, message : String, detail : Option[Json] = #None()) -> Json {
	error = maps.of_array(arrays.of[(String, Json)](("code", code), ("message", message)))
	written = detail |> (#Some(value)) { maps.insert(error, "data", value) } & (#None()) { error }
	json.object(("jsonrpc", "2.0"), ("id", id), ("error", written))
}

wrong_message = (id : Json) -> Json { error_message(id, -32600, "Invalid Request") }

unreadable = error_message(#Null(), -32700, "Parse error")

// ---- Parameters ----

// The parameters that hold an input. They are always an object or an array, so any other value is the only element of
// one.
parameters_of = (shape : data.Shape, input : Json) -> Option[Json] {
	data.plain(shape)
	|> (data.#Object(members)) { @if(arrays.is_empty(members), #None(), #Some(input)) }
	 & (_ : data.#Dictionary | data.#Sequence | data.#Tuple) { #Some(input) }
	 & (_) { #Some(arrays.of(input)) }
}

input_of = (shape : data.Shape, params : Option[Json]) -> Json {
	data.plain(shape)
	|> (data.#Object(members)) {
		params
		|> (#None()) { json.object() }
		 & (#Some(items : Array[Json])) {
			@if(
				arrays.length(items) > arrays.length(members),
				raise(data.#Invalid(issues = arrays.of(data.#Issue(path = "$", message = "Expected at most " <> show(arrays.length(members)) <> " parameters.")))),
				maps.of_array(arrays.zip(arrays.map(members, (member : (String, data.Shape)) -> String { member.0 }), items)),
			)
		 }
		 & (#Some(named)) { named }
	}
	 & (_ : data.#Dictionary | data.#Sequence | data.#Tuple) { options.default_value(params, #Null()) }
	 & (_) {
		params
		|> (#None()) { #Null() }
		 & (#Some(items : Array[Json])) { arrays.length(items) == 1 |> (#True()) { arrays.at(items, 0) } & (#False()) { items } }
		 & (#Some(named)) { named }
	 }
}

is_nothing = (shape : data.Shape) -> Bool { data.members(shape) == #Some(arrays.of()) }

issue_schema = @data.of(data.#Issue(path = data.string, message = data.string))

issues_schema = @data.of((issues = data.array(issue_schema)))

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

is_subscription = [N](known : #Map[String, #Handler[(..N)]], message : #Call | #Wrong) -> Bool {
	message
	|> (#Call(method, ..)) {
		maps.get(known, method) |> (#Some(handler)) { handler.about.kind == "subscription" } & (#None()) { #False() }
	}
	 & (_ : #Wrong) { #False() }
}

// Does what a message asks for, and passes each item of a subscription to 'notify' as a message. The result is the
// answer, which a notification does not get. One that asks for a subscription asks for nothing.
answer_to = [N](known : #Map[String, #Handler[(..N)]], message : #Call | #Wrong, notify : (Json) -> ()) -> Option[Json] {
	message
	|> (#Wrong(id)) { #Some(wrong_message(id)) }
	 & (#Call(id, method, params)) {
		own = options.default_value(id, #Null())
		reply = (message : Json) -> Option[Json] { @if(options.is_some(id), #Some(message), #None()) }
		maps.get(known, method)
		|> (#None()) { reply(error_message(own, -32601, "Method not found")) }
		 & (#Some(handler)) {
			about = handler.about
			streams = about.kind == "subscription"
			@if(streams && options.is_none(id), #None(), {
				catch(() { handler.accept(input_of(about.input, params)) })
				|> (#Error(data.#Invalid(issues))) {
					reply(error_message(own, -32602, "Invalid params", #Some(data.encode(issues_schema, (issues = issues)))))
				}
				 & (#Ok(work)) {
					states.cell(#Null(), (read : () -> Json, write : (Json) -> (), _ : ((Json) -> Json) -> Json) -> Option[Json] {
						take = (item : Json) {
							@if(streams, notify(notification("rpc.item", json.object(("id", own), ("item", item)))), write(item))
						}
						catch(() { work(take) })
						|> (#Ok(_)) { reply(result_message(own, @if(is_nothing(about.output), #Null(), read()))) }
						 & (#Error(#Failed(error, status, message))) { reply(error_message(own, status, message, #Some(error))) }
					})
				 }
			})
		 }
	 }
}

// The answers as one message: an array if the calls were one, and nothing if nobody waits for an answer.
together = (answers : Array[Json], batch : Bool) -> Option[Json] {
	arrays.is_empty(answers) |> (#True()) { #None() } & (#False()) { #Some(@if(batch, answers, arrays.at(answers, 0))) }
}

// ---- HTTP ----

// The handler of HTTP that answers these procedures. Each request is a call or a batch, whose calls run at the same
// time, at most 'concurrency' of them. The response is JSON, or, if there is a subscription among the calls, a stream of
// server-sent events, each of which holds a message.
handler = [N](handlers : Array[#Handler[(..N)]], concurrency : Int = 16) -> http.Handler[(..N)] {
	known = named(handlers)
	(request : #Request) -> #Response {
		answer = (value : Json) -> #Response {
			asked = arrays.choose(messages_of(value), (message : #Call | #Answer | #Wrong) -> Option[#Call | #Wrong] {
				message |> (#Answer(id, ..)) { #Some(#Wrong(id = id)) } & (other : #Call | #Wrong) { #Some(other) }
			})
			all = (notify : (Json) -> ()) -> Option[Json] {
				tasks.map(asked, (message : #Call | #Wrong) -> Option[Json] { answer_to(known, message, notify) }, concurrency)
				|> arrays.choose((answer : Option[Json]) -> Option[Json] { answer })
				|> together(is_batch(value))
			}
			@if(
				arrays.exists(asked, (message : #Call | #Wrong) -> Bool { is_subscription(known, message) }),
				http.events((send : (String | http.#Event) -> ()) {
					all((item : Json) { send(json.stringify(item)) })
					|> (#Some(last)) { send(json.stringify(last)) }
					 & (#None()) { () }
				}),
				all((_ : Json) { () }) |> (#Some(message)) { http.json_response(message) } & (#None()) { http.empty() },
			)
		}
		@if(
			request.method != "POST",
			http.with_header(http.text("Method Not Allowed", status = 405), "Allow", "POST"),
			@if(
				http.media_type(request) != "application/json",
				http.text("The body has to be of the type application/json.", status = 415),
				catch(() { json.parse(http.body_text(request)) })
				|> (#Ok(value)) { answer(value) }
				 & (#Error(_)) { http.json_response(unreadable, status = 400) },
			),
		)
	}
}

// What calls the procedures of the server at an address over HTTP.
client = (url : String) <- (network : #Http) -> #Remote {
	#Remote(ask = (about : #About, input : Json, take : (Json) -> ()) {
		message = http.request(
			"POST",
			url,
			body = json.stringify(call_message(1, about, input)),
			headers = arrays.of(
				("Content-Type", "application/json; charset=utf-8"),
				("Accept", "application/json, text/event-stream"),
			),
		)
		api.reached(() { network.receive(message, (response : #Response) { take_response(about, response, take) }) })
	})
}

take_response = (about : #About, response : #Response, take : (Json) -> ()) -> () {
	unknown = (text : String) { raise(rpc.#Unexpected(status = response.status, message = text)) }
	message = (text : String) -> Json { catch(() { json.parse(text) }) |> (#Ok(found)) { found } & (#Error(_)) { unknown(text) } }
	http.media_type(response) == "text/event-stream"
	|> (#True()) {
		states.cell(#False(), (ended : () -> Bool, write : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) {
			http.each_event(response, (event : http.#Event) { @if(take_message(about, message(event.data), take), write(#True()), ()) })
			@if(ended(), (), raise(rpc.#Unreachable(message = "The connection was lost before the end of '" <> about.name <> "'.")))
		})
	}
	 & (#False()) {
		text = http.body_text(response)
		read_message(message(text))
		|> (#Answer(message, ..)) {
			_ = take_message(about, message, take)
			()
		}
		 & (_) { unknown(text) }
	 }
}

// Takes what the one that answers has sent, and raises an error. The result is whether it was the last message.
take_message = (about : #About, message : Json, take : (Json) -> ()) -> Bool {
	json.get(message, "method")
	|> (#Some(method)) {
		(method, json.get(message, "params"))
		|> (("rpc.item", #Some(params))) { json.get(params, "item") |> (#Some(item)) { take(item) } & (#None()) { () } }
		 & (_) { () }
		#False()
	}
	 & (#None()) {
		json.get(message, "error") |> (#Some(error)) { raise(refusal(error)) } & (#None()) { () }
		result = json.get(message, "result") |> options.default_value(#Null())
		@if(about.kind == "subscription", (), take(@if(is_nothing(about.output), json.object(), result)))
		#True()
	 }
}

// The error of a message as that of a call. The codes of the protocol have a status with the same meaning.
refusal = (error : Json) -> #Failed | RpcError {
	text = json.get(error, "message") |> (#Some(text : String)) { text } & (_) { json.stringify(error) }
	detail = json.get(error, "data") |> options.default_value(#Null())
	json.get(error, "code")
	|> (#Some(-32602)) {
		data.validate(issues_schema, detail)
		|> (#Ok(found)) { data.#Invalid(issues = found.issues) }
		 & (#Error(_)) { data.#Invalid(issues = arrays.of(data.#Issue(path = "$", message = text))) }
	}
	 & (#Some(-32601)) { rpc.#Unexpected(status = 404, message = text) }
	 & (#Some(-32603)) { rpc.#Unexpected(status = 500, message = text) }
	 & (#Some(-32600)) { rpc.#Unexpected(status = 400, message = text) }
	 & (#Some(-32700)) { rpc.#Unexpected(status = 400, message = text) }
	 & (#Some(code : Int)) { #Failed(error = detail, status = code, message = text) }
	 & (_) { rpc.#Unexpected(status = 500, message = text) }
}

// ---- Channels ----

// What carries messages in both directions, each of which is a text without a line break. 'receive' waits for the next
// one, and is '#None' when the other side has closed the channel. Several tasks can call 'send' at the same time.
#Channel = (receive = () -> Option[String], send = (String) -> ())

// A WebSocket as a channel.
over = (socket : #Socket) -> #Channel {
	#Channel(
		receive = () -> Option[String] {
			socket.receive()
			|> options.map((text : String) -> String { text } & (bytes : Bytes) -> String { encoding.from_utf8_lossy(bytes) })
		},
		send = (text : String) { socket.send(text) },
	)
}

// Standard input and output as a channel, with a line for each message.
lines = () <- (console : #Console) -> #Channel {
	#Channel(receive = console.read_line, send = (text : String) { console.write(text <> "\n") })
}

// What a channel knows of the calls that it answers: how to cancel those that run, by their ids, how many have not been
// answered yet, not counting subscriptions, and whether the other side has closed the channel.
Answering = (running = #Map[Json, () -> ()], left = Int, closed = Bool)

// What it knows of its own calls: the next id, and where the messages for each go. Nothing arrives once 'closed'.
Asking = (next = Int, waiting = #Map[Int, #Queue[Json]], closed = Bool)

// Answers the calls that arrive on a channel until the other side closes it, at most 'concurrency' at the same time. The
// calls that have arrived by then are still answered; subscriptions end, because nobody could end them any more.
serve = [N](handlers : Array[#Handler[(..N)]], channel : #Channel, concurrency : Int = 1024) -> () {
	peer(handlers, channel, concurrency, (_ : #Remote, read : () -> (), finish : () -> ()) {
		read()
		finish()
	})
}

// Answers the calls on standard input, each on a line of its own, with lines on standard output, until the input ends.
// What a handler prints would be taken for a message, so its console writes to standard error.
stdio = [N](handlers : Array[#Handler[(..N, #Console)]], concurrency : Int = 1024) <- (console : #Console) -> () {
	channel = lines()
	serve(handlers, channel, concurrency) <- (#Console(..console, write = console.write_error))
}

// Answers a request for a WebSocket with one on which the other side can call these procedures. What still runs when
// the connection closes is cancelled.
websocket = [N](handlers : Array[#Handler[(..N)]], concurrency : Int = 1024) -> #Response {
	http.websocket((socket : #Socket) {
		peer(handlers, over(socket), concurrency, (_ : #Remote, read : () -> (), _ : () -> ()) { read() })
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
	talk = bound((remote : #Remote) -> A { body() <- (remote) })
	peer(handlers, channel, concurrency, (remote : #Remote, read : () -> (), _ : () -> ()) -> A {
		scopes.run(() {
			_ = tasks.start(read)
			talk(remote)
		})
	})
}

// Runs 'body' with what calls the other side, a function that reads messages until the channel is closed, and one that
// then waits until every call has been answered. What still runs when 'body' returns is cancelled.
peer = [A, N, M](
	handlers    : Array[#Handler[(..N)]],
	channel     : #Channel,
	concurrency : Int,
	body        : (#Remote, () -> (), () -> ()) <- (..M) -> A,
) -> A {
	send = (message : Json) { channel.send(json.stringify(message)) }
	asking(send, (remote : #Remote, settle : (Json, Json) -> (), lose : () -> ()) -> A {
		answering(named(handlers), concurrency, send, settle, (accept : (Json) -> (), finish : () -> ()) -> A {
			read = () -> () {
				channel.receive()
				|> (#None()) { lose() }
				 & (#Some(text)) {
					catch(() { json.parse(text) }) |> (#Ok(value)) { accept(value) } & (#Error(_)) { send(unreadable) }
					read()
				 }
			}
			body(remote, read, finish)
		})
	})
}

// Runs 'body' with what calls the other side, a function that gives the call with an id a message, and one for when no
// more messages arrive.
asking = [A, N](
	send : (Json) -> (),
	body : (#Remote, (Json, Json) -> (), () -> ()) <- (..N) -> A,
) -> A {
	start : Asking = (next = 1, waiting = maps.empty(), closed = #False())
	states.cell(start, (state : () -> Asking, _ : (Asking) -> (), change : ((Asking) -> Asking) -> Asking) -> A {
		ask = (about : #About, input : Json, take : (Json) -> ()) {
			arrived = queues.unbounded[Json]()
			after = change((now : Asking) -> Asking {
				(next = now.next + 1, waiting = maps.insert(now.waiting, now.next, arrived), closed = now.closed)
			})
			id = after.next - 1
			@if(after.closed, arrived.close(), ())
			states.cell(#False(), (ended : () -> Bool, end : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) {
				follow = () -> () {
					arrived.take()
					|> (#None()) {
						end(#True())
						raise(rpc.#Unreachable(message = "The connection was closed before the end of '" <> about.name <> "'."))
					}
					 & (#Some(message)) {
						// An answer can be an error, which is raised.
						end(options.is_none(json.get(message, "method")))
						@if(take_message(about, message, take), (), follow())
					 }
				}
				ensure(() {
					@if(after.closed, (), send(call_message(id, about, input)))
					follow()
				}, () {
					_ = change((now : Asking) -> Asking {
						(next = now.next, waiting = maps.remove(now.waiting, id), closed = now.closed)
					})
					@if(ended(), (), send(notification("rpc.cancel", json.object(("id", id)))))
				})
			})
		}
		settle = (id : Json, message : Json) {
			id
			|> (number : Int) {
				maps.get(state().waiting, number) |> (#Some(arrived)) { arrived.offer(message) } & (#None()) { () }
			}
			 & (_) { () }
		}
		lose = () {
			after = change((now : Asking) -> Asking { (next = now.next, waiting = now.waiting, closed = #True()) })
			arrays.each(maps.values(after.waiting), (arrived : #Queue[Json]) { arrived.close() })
		}
		body(#Remote(ask = ask), settle, lose)
	})
}

// Runs 'body' with a function that takes whatever arrives, and one that waits until every call has been answered.
answering = [A, N, M](
	known       : #Map[String, #Handler[(..N)]],
	concurrency : Int,
	send        : (Json) -> (),
	settle      : (Json, Json) -> (),
	body        : ((Json) -> (), () -> ()) <- (..M) -> A,
) -> A {
	start : Answering = (running = maps.empty(), left = 0, closed = #False())
	// A call takes one of these places while it runs.
	places = queues.bounded[()](concurrency)
	quiet = queues.unbounded[()]()
	work = bound((message : #Call | #Wrong) -> Option[Json] { answer_to(known, message, send) })
	talk = bound((given : ((Json) -> (), () -> ())) -> A { body(given.0, given.1) })
	states.cell(start, (state : () -> Answering, _ : (Answering) -> (), change : ((Answering) -> Answering) -> Answering) -> A {
		note = (id : Option[Json], alter : (#Map[Json, () -> ()], Json) -> #Map[Json, () -> ()]) {
			id
			|> (#None()) { () }
			 & (#Some(own)) {
				_ = change((now : Answering) -> Answering { (running = alter(now.running, own), left = now.left, closed = now.closed) })
				()
			 }
		}
		count = (by : Int, closed : Bool = #False()) -> Answering {
			change((now : Answering) -> Answering { (running = now.running, left = now.left + by, closed = now.closed || closed) })
		}
		// Starts what a message asks for. The result waits for the answer.
		begin = (message : #Call | #Wrong) {
			streams = is_subscription(known, message)
			running = state().running
			(id, taken) = message
				|> (#Wrong(id)) { (#Some(id), #False()) }
				 & (#Call(id, ..)) { (id, id |> (#Some(own)) { maps.contains_key(running, own) } & (#None()) { #False() }) }
			own = options.default_value(id, #Null())
			@if(
				taken,
				// The answer would be taken for that of the other call.
				() -> Option[Json] { #Some(wrong_message(#Null())) },
				@if(
					streams && maps.size(running) >= concurrency,
					() -> Option[Json] { #Some(error_message(own, 503, "Too many calls run at the same time.")) },
					{
						// A subscription can last, and does not keep others waiting.
						@if(streams, (), places.offer(()))
						task = tasks.start(() { work(message) })
						note(id, (running : #Map[Json, () -> ()], id : Json) { maps.insert(running, id, task.cancel) })
						() -> Option[Json] {
							ended = task.await()
							@if(streams, (), {
								_ = places.take()
								()
							})
							note(id, (running : #Map[Json, () -> ()], id : Json) { maps.remove(running, id) })
							ended |> (#Ok(answer)) { answer } & (_) { #None() }
						}
					},
				),
			)
		}
		// Notifications of the protocol itself are for calls that run.
		is_for_us = (message : #Call | #Answer | #Wrong) -> Option[#Call | #Wrong] {
			message
			|> (#Answer(id, message)) {
				settle(id, message)
				#None()
			}
			 & (#Call(method = "rpc.item", params, ..)) {
				id = options.bind(params, (found : Json) { json.get(found, "id") }) |> options.default_value(#Null())
				settle(id, notification("rpc.item", options.default_value(params, #Null())))
				#None()
			 }
			 & (#Call(method = "rpc.cancel", params, ..)) {
				id = options.bind(params, (found : Json) { json.get(found, "id") }) |> options.default_value(#Null())
				maps.get(state().running, id)
				|> (#Some(cancel)) {
					// It returns when the call has cleaned up, which others do not wait for.
					_ = tasks.start(cancel)
					()
				}
				 & (#None()) { () }
				#None()
			 }
			 & (other : #Call | #Wrong) { #Some(other) }
		}
		accept = (value : Json) {
			asked = arrays.choose(messages_of(value), is_for_us)
			lasting = arrays.exists(asked, (message : #Call | #Wrong) -> Bool { is_subscription(known, message) })
			@if(arrays.is_empty(asked), (), {
				_ = count(@if(lasting, 0, 1))
				begun = queues.unbounded[() -> Option[Json]]()
				_ = tasks.start(() {
					answers = queues.unbounded[Json]()
					queues.each(begun, (finish : () -> Option[Json]) {
						finish() |> (#Some(answer)) { answers.offer(answer) } & (#None()) { () }
					})
					answers.close()
					together(queues.drain(answers), is_batch(value)) |> (#Some(message)) { send(message) } & (#None()) { () }
					after = count(@if(lasting, 0, -1))
					@if(after.closed, quiet.offer(()), ())
				})
				arrays.each(asked, (message : #Call | #Wrong) { begun.offer(begin(message)) })
				begun.close()
			})
		}
		finish = () {
			wait = (now : Answering) -> () {
				@if(now.left == 0, (), {
					_ = quiet.take()
					wait(state())
				})
			}
			wait(count(0, closed = #True()))
		}
		scopes.run(() { talk((bound(accept), finish)) })
	})
}

// ---- Documentation ----

// The handlers with one more, which answers 'rpc.discover' with the document, as OpenRPC says.
described = [N](title : String, version : String, handlers : Array[#Handler[(..N)]]) -> Array[#Handler[(..N)]] {
	document = openrpc(title, version, handlers)
	arrays.append(handlers, arrays.of(
		rpc.handle(rpc.query("rpc.discover", data.nothing, data.anything), (_ : ()) -> Json { document }),
	))
}

// The OpenRPC document of these procedures. The schemas of named data are under 'components'. For what OpenRPC cannot
// say, a method has members of its own: 'x-item' is the schema of an item of a subscription, and 'x-params' that of all
// the parameters, if they are an array of any length or an object with any names.
openrpc = [N](title : String, version : String, handlers : Array[#Handler[(..N)]]) -> Json {
	listed = arrays.map(handlers, (handler : #Handler[(..N)]) -> #About { handler.about })
	(schemas, definitions) = data.json_schemas(arrays.flat_map(listed, shapes_of), "#/components/schemas/")
	(methods, _) = arrays.fold(
		listed,
		(arrays.of(), 0),
		(state : (Array[Json], Int), about : #About) -> (Array[Json], Int) {
			used = arrays.slice(schemas, state.1, arrays.length(shapes_of(about)))
			(arrays.append(state.0, arrays.of(method_of(about, used))), state.1 + arrays.length(used))
		},
	)
	json.object(
		("openrpc", "1.3.2"),
		("info", json.object(("title", title), ("version", version))),
		("methods", methods),
		("components", json.object(("schemas", definitions))),
	)
}

// The parameters of a method: whether they are given by name or by position, those that a document can list, and the shape
// of all of them if it cannot.
Listing = (structure = String, listed = Array[(String, data.Shape)], whole = Array[data.Shape])

listing = (about : #About) -> Listing {
	data.plain(about.input)
	|> (data.#Object(members)) {
		optional = (member : (String, data.Shape)) -> Bool { data.omissible(member.1) }
		names = (listed : Array[(String, data.Shape)]) -> Array[String] {
			arrays.map(listed, (member : (String, data.Shape)) -> String { member.0 })
		}
		// Those that are required come first in a document, so the positions are those of the list only if they do here.
		(last, first) = arrays.partition(members, optional)
		listed = arrays.append(first, last)
		(structure = @if(names(listed) == names(members), "either", "by-name"), listed = listed, whole = arrays.of())
	}
	 & (data.#Tuple(items)) {
		numbers = arrays.map(arrays.range(0, arrays.length(items)), (index : Int) -> String { show(index) })
		(structure = "by-position", listed = arrays.zip(numbers, items), whole = arrays.of())
	 }
	 & (_ : data.#Sequence) { (structure = "by-position", listed = arrays.of(), whole = arrays.of(about.input)) }
	 & (_ : data.#Dictionary) { (structure = "by-name", listed = arrays.of(), whole = arrays.of(about.input)) }
	 & (_) { (structure = "by-position", listed = arrays.of(("input", about.input)), whole = arrays.of()) }
}

// The shapes that the document of a procedure needs, in the order in which 'method_of' takes their schemas.
shapes_of = (about : #About) -> Array[data.Shape] {
	parameters = listing(about)
	arrays.concat(arrays.of(
		arrays.of(about.output),
		arrays.map(parameters.listed, (parameter : (String, data.Shape)) -> data.Shape { parameter.1 }),
		parameters.whole,
		arrays.map(about.errors, (entry : (Int, data.Shape)) -> data.Shape { entry.1 }),
	))
}

method_of = (about : #About, schemas : Array[Json]) -> Json {
	streams = about.kind == "subscription"
	parameters = listing(about)
	output = arrays.at(schemas, 0)
	count = 1 + arrays.length(parameters.listed)
	whole = arrays.slice(schemas, count, arrays.length(parameters.whole))
	of_errors = arrays.skip(schemas, count + arrays.length(parameters.whole))
	listed = arrays.map(arrays.zip(parameters.listed, arrays.skip(schemas, 1)), (entry : ((String, data.Shape), Json)) -> Json {
		json.object(("name", entry.0.0), ("required", not(data.omissible(entry.0.1))), ("schema", entry.1))
	})
	errors = arrays.map(arrays.zip(about.errors, of_errors), (entry : ((Int, data.Shape), Json)) -> Json {
		json.object(("code", entry.0.0), ("message", "An error of '" <> about.name <> "'."), ("data", entry.1))
	})
	nothing = json.object(("type", "null"))
	maps.of_array(arrays.concat(arrays.of(
		arrays.of[(String, Json)](
			("name", about.name),
			("paramStructure", parameters.structure),
			("params", listed),
			("result", json.object(("name", "result"), ("schema", @if(streams || is_nothing(about.output), nothing, output)))),
		),
		@if(about.summary == "", arrays.of(), arrays.of(("summary", about.summary))),
		@if(arrays.is_empty(errors), arrays.of(), arrays.of(("errors", errors))),
		@if(streams, arrays.of(("x-item", output)), arrays.of()),
		arrays.map(whole, (schema : Json) -> (String, Json) { ("x-params", schema) }),
	)))
}
