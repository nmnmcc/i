// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The messages of JSON-RPC 2.0, and what exchanges them, without a meaning for any method. 'json_rpc' gives procedures
// to them, and 'mcp' the methods of the Model Context Protocol. Other protocols are made of the same messages, such as
// that of language servers.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/queues,
	(ensure) = std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(bound, if) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	(Json) = std/data/json,
	std/data/schemas,
	(catch, raise) = std/failures,
	(#Http, #Request, #Response) = std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	std/rpc,
	std/rpc/api,
	(#Console) = std/system/console,
)

(
	#Call(..),
	#Answer(..),
	#Wrong(..),
	#Channel(..),
	#Dialect(..),
	#Peer(..),
	read,
	is_batch,
	together,
	call,
	notification,
	result,
	error,
	error_object,
	unreadable,
	issues_data,
	invalid,
	refusal,
	over,
	lines,
	pair,
	converse,
	posted,
	streamed,
	post,
)

// ---- Messages ----

// A #Call is a call of a method. One without an 'id' is a notification, which nobody answers. The parameters are an
// object or an array.
#Call = (id = Option[Json], method = String, params = Option[Json])

// An #Answer is the answer to the call with this 'id'.
#Answer = (id = Json, message = Json)

// A #Wrong is what is neither, with its 'id' if that can be read.
#Wrong = (id = Json)

// read returns the messages of a text that holds JSON. An array of them is a batch.
read : (Json) -> Array[#Call | #Answer | #Wrong] =
	  (value : Array[Json]) {
		@if(arrays.is_empty(value), arrays.of(#Wrong(id = json.#Null())), arrays.map(value, read_message))
	  }
	& (value) { arrays.of(read_message(value)) }

read_message = (value : Json) -> #Call | #Answer | #Wrong {
	id = json.get(value, "id")
	is_valid_id = id |> (#None()) { #True() } & (#Some(_ : String | Int | Float | json.#Null)) { #True() } & (_) { #False() }
	params = json.get(value, "params")
	is_structured = params |> (#None()) { #True() } & (#Some(_ : Array[Json] | #Map[String, Json])) { #True() } & (_) { #False() }
	answer_id = id |> (#Some(given : String | Int | Float)) -> Json { given } & (_) -> Json { json.#Null() }
	answers = options.is_some(json.get(value, "result")) || options.is_some(json.get(value, "error"))
	@if(
		json.get(value, "jsonrpc") == #Some("2.0") && is_valid_id,
		json.get(value, "method")
		|> (#Some(method : String)) { @if(is_structured, #Call(id = id, method = method, params = params), #Wrong(id = answer_id)) }
		 & (_) { @if(answers && options.is_some(id), #Answer(id = answer_id, message = value), #Wrong(id = answer_id)) },
		#Wrong(id = answer_id),
	)
}

// is_batch reports whether a text holds several messages at once.
is_batch : (Json) -> Bool = (value : Array[Json]) { arrays.length(value) > 0 } & (_value) { #False() }

// together returns the answers as one message: an array if the calls were a batch, and nothing if nobody waits for an
// answer.
together = (answers : Array[Json], batched : Bool) -> Option[Json] {
	@if(arrays.is_empty(answers), #None(), #Some(@if(batched, answers, arrays.at(answers, 0))))
}

// call returns the message that calls a method.
call = (id : Json, method : String, params : Option[Json]) -> Json {
	params
	|> (#Some(value)) { json.object(jsonrpc = "2.0", id = id, method = method, params = value) }
	 & (#None()) { json.object(jsonrpc = "2.0", id = id, method = method) }
}

// notification returns the message of a notification.
notification = (method : String, params : Json) -> Json {
	json.object(jsonrpc = "2.0", method = method, params = params)
}

// result returns the answer that the call with the id has the result 'value'.
result = (id : Json, value : Json) -> Json { json.object(jsonrpc = "2.0", id = id, result = value) }

// error returns the answer that the call with the id has failed, with the code and the message of the protocol, and
// 'detail' as its data.
error = (id : Json, code : Int, message : String, detail : Option[Json] = #None()) -> Json {
	json.object(jsonrpc = "2.0", id = id, error = error_object(code, message, detail))
}

// error_object returns the member 'error' of such an answer.
error_object = (code : Int, message : String, detail : Option[Json] = #None()) -> Json {
	detail
	|> (#Some(value)) { json.object(code = code, message = message, data = value) }
	 & (#None()) { json.object(code = code, message = message) }
}

invalid_request = (id : Json) -> Json { error(id, code = -32600, message = "Invalid Request") }

// unreadable is the answer to a text that is not JSON.
unreadable = error(json.#Null(), code = -32700, message = "Parse error")

// ---- Errors ----

issues_schema = @schemas.of[(issues = Array[schemas.#Issue])]()

// issues_data returns what is wrong with an input, as the data of an error.
issues_data = (issues : Array[schemas.#Issue]) -> Json { schemas.encode(issues_schema, (issues = issues)) }

// invalid returns the member 'error' of the answer to an input that a schema does not accept.
invalid = (issues : Array[schemas.#Issue]) -> Json {
	error_object(code = -32602, message = "Invalid params", detail = #Some(issues_data(issues)))
}

// refusal returns the error of a message as that of a call. The codes of the protocol have a status with the same
// meaning.
refusal = (error : Json) -> rpc.#Failed | rpc.RpcError {
	message = json.get(error, "message") |> (#Some(text : String)) { text } & (_) { json.stringify(error) }
	detail = json.get(error, "data") |> options.default_value(json.#Null())
	json.get(error, "code")
	|> (#Some(-32602)) {
		schemas.validate(issues_schema, detail)
		|> (#Ok(data)) { schemas.#Invalid(issues = data.issues) }
		 & (#Error(_)) { schemas.#Invalid(issues = arrays.of(schemas.#Issue(path = "$", message = message))) }
	}
	 & (#Some(-32601)) { rpc.#Unexpected(status = 404, message = message) }
	 & (#Some(-32603)) { rpc.#Unexpected(status = 500, message = message) }
	 & (#Some(-32600)) { rpc.#Unexpected(status = 400, message = message) }
	 & (#Some(-32700)) { rpc.#Unexpected(status = 400, message = message) }
	 & (#Some(code : Int)) { rpc.#Failed(error = detail, status = code, message = message) }
	 & (_) { rpc.#Unexpected(status = 500, message = message) }
}

// ---- Channels ----

// A #Channel is what carries messages in both directions, each of which is a text without a line break. 'receive' waits
// for the next one, and is '#None' when the other side has closed the channel. What is sent after that is lost. Several
// tasks can call 'send' at the same time.
#Channel = (receive = () -> Option[String], send = (String) -> ())

// over returns a WebSocket as a channel.
over = (socket : http.#Socket) -> #Channel {
	#Channel(
		receive = () -> Option[String] {
			socket.receive()
			|> options.map((text : String) -> String { text } & (data : Bytes) -> String { encoding.from_utf8_lossy(data) })
		},
		send = (text : String) { socket.send(text) },
	)
}

// lines returns standard input and output as a channel, with a line for each message.
lines = () <- (console : #Console) -> #Channel {
	#Channel(receive = console.read_line, send = (text : String) { console.write(text <> "\n") })
}

// pair returns the two ends of a channel in this program, such as for a test, and what closes them.
pair = () -> (#Channel, #Channel, () -> ()) {
	there = queues.unbounded[Option[String]]()
	back = queues.unbounded[Option[String]]()
	end = (incoming : queues.#Queue[Option[String]], outgoing : queues.#Queue[Option[String]]) -> #Channel {
		#Channel(
			receive = () -> Option[String] { options.flat_map(incoming.take(), (text : Option[String]) -> Option[String] { text }) },
			send    = (text : String) { outgoing.offer(#Some(text)) },
		)
	}
	(end(back, there), end(there, back), () {
		there.offer(#None())
		back.offer(#None())
	})
}

// A #Dialect is what a protocol says about calls, because JSON-RPC does not.
//
// - The notification 'cancel' says that nobody wants the answer to a call any more. Its parameters have the id of the
//   call as the member 'cancelled'.
// - A notification can belong to a call that waits for its answer. 'belongs' reads the id of that call.
// - A call can be one that 'lasts', such as a subscription. It does not keep others waiting.
#Dialect = (
	cancel    = String,
	cancelled = String,
	belongs   = (#Call) -> Option[Json],
	lasts     = (#Call) -> Bool,
)

// A #Peer calls the methods of the other side.
#Peer = (
	// request passes the notifications that belong to the call to its last argument, and returns the answer, or '#None'
	// if the channel was closed before it came. The parameters can have the id of the call. If the task is cancelled,
	// or the last argument raises a failure, the other side hears that the call is.
	request = (String, (Int) -> Option[Json], (#Call) -> ()) -> Option[Json],
)

// converse exchanges messages over a channel. 'answer' answers a call, and can send notifications before it returns. At
// most 'concurrency' calls run at the same time, each in a task of its own; while there are as many, no message is
// read.
//
// 'body' receives what calls the other side, a function that reads messages until the channel is closed, and one that
// then waits until every call has been answered. What still runs when 'body' returns is cancelled.
converse = [A, N, M](
	dialect     : #Dialect,
	answer      : (#Call, (String, Json) -> ()) <- (..N) -> Option[Json],
	channel     : #Channel,
	concurrency : Int,
	body        : (#Peer, () -> (), () -> ()) <- (..M) -> A,
) -> A {
	send = (message : Json) { channel.send(json.stringify(message)) }
	asking(dialect, send, (peer : #Peer, settle : (Json, #Call | #Answer) -> (), lose : () -> ()) -> A {
		answering(dialect, answer, concurrency, send, settle, (accept : (Json) -> (), finish : () -> ()) -> A {
			read_all = () -> () {
				channel.receive()
				|> (#None()) { lose() }
				 & (#Some(text)) {
					catch(() { json.parse(text) })
					|> (#Ok(value)) { accept(value) }
					 & (#Error(json.#InvalidJson(..))) { send(unreadable) }
					read_all()
				 }
			}
			body(peer, read_all, finish)
		})
	})
}

// Asking is what a channel knows of its own calls: the next id, and where the messages for each go. Nothing arrives
// once 'closed'.
Asking = (next = Int, waiting = #Map[Int, queues.#Queue[#Call | #Answer]], closed = Bool)

// asking runs 'body' with what calls the other side, a function that gives the call with an id a message, and one for
// when no more messages arrive.
asking = [A, N](
	dialect : #Dialect,
	send    : (Json) -> (),
	body    : (#Peer, (Json, #Call | #Answer) -> (), () -> ()) <- (..N) -> A,
) -> A {
	start : Asking = (next = 1, waiting = maps.empty(), closed = #False())
	states.cell(start, (state : () -> Asking, _ : (Asking) -> (), change : ((Asking) -> Asking) -> Asking) -> A {
		request = (method : String, params : (Int) -> Option[Json], action : (#Call) -> ()) -> Option[Json] {
			arrived = queues.unbounded[#Call | #Answer]()
			after = change((now : Asking) -> Asking {
				(..now, next = now.next + 1, waiting = maps.insert(now.waiting, now.next, arrived))
			})
			id = after.next - 1
			@if(after.closed, arrived.close(), send(call(id, method, params(id))))
			states.cell(#False(), (ended : () -> Bool, end : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) -> Option[Json] {
				follow = () -> Option[Json] {
					arrived.take()
					|> (#Some(note : #Call)) {
						action(note)
						follow()
					}
					 & (#Some(#Answer(message, ..))) {
						end(#True())
						#Some(message)
					 }
					 & (#None()) {
						end(#True())
						#None()
					 }
				}
				ensure(follow, () {
					_ = change((now : Asking) -> Asking { (..now, waiting = maps.remove(now.waiting, id)) })
					@if(ended(), (), send(notification(dialect.cancel, json.object((dialect.cancelled, id)))))
				})
			})
		}
		settle = (id : Json, message : #Call | #Answer) {
			id
			|> (number : Int) {
				maps.get(state().waiting, number) |> (#Some(arrived)) { arrived.offer(message) } & (#None()) { () }
			}
			 & (_) { () }
		}
		lose = () {
			after = change((now : Asking) -> Asking { (..now, closed = #True()) })
			arrays.each(maps.values(after.waiting), (arrived : queues.#Queue[#Call | #Answer]) { arrived.close() })
		}
		body(#Peer(request = request), settle, lose)
	})
}

// Answering is what a channel knows of the calls that it answers: how to cancel those that run, by their ids, how many
// have not been answered yet, not counting those that last, and whether the other side has closed the channel.
Answering = (running = #Map[Json, () -> ()], left = Int, closed = Bool)

// answering runs 'body' with a function that takes whatever arrives, and one that waits until every call has been
// answered.
answering = [A, N, M](
	dialect     : #Dialect,
	answer      : (#Call, (String, Json) -> ()) <- (..N) -> Option[Json],
	concurrency : Int,
	send        : (Json) -> (),
	settle      : (Json, #Call | #Answer) -> (),
	body        : ((Json) -> (), () -> ()) <- (..M) -> A,
) -> A {
	start : Answering = (running = maps.empty(), left = 0, closed = #False())
	// A call takes one of these places while it runs.
	places = queues.bounded[()](concurrency)
	quiet = queues.unbounded[()]()
	work = bound((call : #Call) -> Option[Json] {
		answer(call, (method : String, params : Json) { send(notification(method, params)) })
	})
	run_body = bound(((accept : (Json) -> (), finish : () -> ())) -> A { body(accept, finish) })
	states.cell(start, (state : () -> Answering, _ : (Answering) -> (), change : ((Answering) -> Answering) -> Answering) -> A {
		update_running = (id : Option[Json], alter : (#Map[Json, () -> ()], Json) -> #Map[Json, () -> ()]) {
			id
			|> (#None()) { () }
			 & (#Some(key)) {
				_ = change((now : Answering) -> Answering { (..now, running = alter(now.running, key)) })
				()
			 }
		}
		count = (by : Int, closed : Bool = #False()) -> Answering {
			change((now : Answering) -> Answering { (..now, left = now.left + by, closed = now.closed || closed) })
		}
		// Starts what a call asks for. The result waits for the answer.
		run = (call : #Call, lasts : Bool) -> () -> Option[Json] {
			@if(lasts, (), places.offer(()))
			task = tasks.start(() { work(call) })
			update_running(call.id, (running : #Map[Json, () -> ()], id : Json) { maps.insert(running, id, task.cancel) })
			() -> Option[Json] {
				ended = task.await()
				@if(lasts, (), {
					_ = places.take()
					()
				})
				update_running(call.id, maps.remove)
				@if(options.is_none(call.id), #None(), ended |> (#Ok(answer)) { answer } & (_) { #None() })
			}
		}
		begin = (message : #Call | #Wrong) -> () -> Option[Json] {
			ready = (answer : Json) -> () -> Option[Json] { () -> Option[Json] { #Some(answer) } }
			message
			|> (#Wrong(id)) { ready(invalid_request(id)) }
			 & (call : #Call) {
				running = state().running
				lasts = dialect.lasts(call)
				id = options.default_value(call.id, json.#Null())
				@if(
					options.is_some(call.id) && maps.contains_key(running, id),
					// Its answer would be taken for that of the other call.
					ready(invalid_request(json.#Null())),
					@if(
						lasts && maps.size(running) >= concurrency,
						ready(error(id, code = 503, message = "Too many calls run at the same time.")),
						run(call, lasts),
					),
				)
			 }
		}
		// What is left when the notifications and the answers for calls that run have reached them.
		remaining = (message : #Call | #Answer | #Wrong) -> Option[#Call | #Wrong] {
			message
			|> (answered : #Answer) {
				settle(answered.id, answered)
				#None()
			}
			 & (unknown : #Wrong) { #Some(unknown) }
			 & (call : #Call) {
				dialect.belongs(call)
				|> (#Some(id)) {
					settle(id, call)
					#None()
				}
				 & (#None()) {
					@if(call.method == dialect.cancel, {
						options.flat_map(call.params, (params : Json) { json.get(params, dialect.cancelled) })
						|> options.flat_map((id : Json) { maps.get(state().running, id) })
						|> (#Some(cancel)) {
							// It returns when the call has cleaned up, which others do not wait for.
							_ = tasks.start(cancel)
							#None()
						}
						 & (#None()) { #None() }
					}, #Some(call))
				 }
			 }
		}
		accept = (value : Json) {
			asked = arrays.choose(read(value), remaining)
			lasting = arrays.exists(asked, (_ : #Wrong) -> Bool { #False() } & (call : #Call) -> Bool { dialect.lasts(call) })
			@if(arrays.is_empty(asked), (), {
				_ = count(@if(lasting, 0, 1))
				begun = queues.unbounded[() -> Option[Json]]()
				_ = tasks.start(() {
					answers = queues.unbounded[Json]()
					queues.each(begun, (finish : () -> Option[Json]) {
						finish() |> (#Some(answer)) { answers.offer(answer) } & (#None()) { () }
					})
					answers.close()
					together(queues.drain(answers), batched = is_batch(value))
					|> (#Some(message)) { send(message) }
					 & (#None()) { () }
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
		scopes.run(() { run_body((bound(accept), finish)) })
	})
}

// ---- HTTP ----

// posted returns the JSON of a request that posts messages. For every other request, it raises the response.
posted = (request : #Request) -> Json {
	@if(
		request.method == "POST",
		(),
		raise(http.with_header(http.text("Method Not Allowed", status = 405), "Allow", "POST")),
	)
	@if(
		http.media_type(request) == #Some("application/json"),
		(),
		raise(http.text("The body has to be of the type application/json.", status = 415)),
	)
	catch(() { json.parse(http.body_text(request)) })
	|> (#Ok(value)) { value }
	 & (#Error(json.#InvalidJson(..))) { raise(http.json(unreadable, status = 400)) }
}

// streamed returns a response that is a stream of server-sent events, each with a message: the notifications that
// 'answer' sends, and then what it returns.
streamed = [N](answer : ((String, Json) -> ()) <- (..N) -> Option[Json]) -> #Response {
	http.events((send : (String | http.#Event) -> ()) {
		answer((method : String, params : Json) { send(json.stringify(notification(method, params))) })
		|> (#Some(last)) { send(json.stringify(last)) }
		 & (#None()) { () }
	})
}

// post posts a call, passes the notifications that come before its answer to 'action', and returns the answer.
post = (
	url     : String,
	message : Json,
	action  : (#Call) -> (),
	headers : Array[(String, String)] = arrays.of(),
) <- (client : #Http, _ : #Fail[rpc.#Unexpected | rpc.#Unreachable]) -> Json {
	request = http.request(
		"POST",
		url,
		body = json.stringify(message),
		headers = arrays.append(
			arrays.of(
				("Content-Type", "application/json; charset=utf-8"),
				("Accept", "application/json, text/event-stream"),
			),
			headers,
		),
	)
	api.reached(() { client.receive(request, (response : #Response) -> Json { answer_of(response, action) }) })
}

answer_of = (response : #Response, action : (#Call) -> ()) -> Json {
	unknown = (text : String) { raise(rpc.#Unexpected(status = response.status, message = text)) }
	message_of = (text : String) -> #Call | #Answer {
		catch(() { json.parse(text) })
		|> (#Ok(value)) {
			read_message(value) |> (message : #Call | #Answer) { message } & (_ : #Wrong) { unknown(text) }
		}
		 & (#Error(json.#InvalidJson(..))) { unknown(text) }
	}
	@if(http.media_type(response) == #Some("text/event-stream"), {
		states.cell(#None(), (last : () -> Option[Json], write : (Option[Json]) -> (), _ : ((Option[Json]) -> Option[Json]) -> Option[Json]) {
			http.each_event(response, (event : http.#Event) {
				message_of(event.data) |> (note : #Call) { action(note) } & (#Answer(message, ..)) { write(#Some(message)) }
			})
			last()
			|> options.default_with(() { raise(rpc.#Unreachable(message = "The connection was lost before the answer came.")) })
		})
	}, {
		text = http.body_text(response)
		message_of(text) |> (#Answer(message, ..)) { message } & (_ : #Call) { unknown(text) }
	})
}
