// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The messages of JSON-RPC 2.0, and what exchanges them, without a meaning for any method. 'json_rpc' gives procedures to
// them, and 'mcp' the methods of the Model Context Protocol. Other protocols are made of the same messages, such as that
// of language servers.

(
	std/api,
	std/arrays,
	(Bytes) = std/bytes,
	(#Console) = std/console,
	(bound, if) = std/core,
	std/encoding,
	(catch, raise) = std/failures,
	(#Http, #Request, #Response, #Socket) = std/http,
	(#Null, Json) = std/json,
	(#Map) = std/maps,
	(#None, #Some, Option) = std/options,
	(#Queue) = std/queues,
	(#Error, #Ok) = std/results,
	(#Failed, #Unexpected, #Unreachable, RpcError) = std/rpc,
	data = std/schema,
	(ensure) = std/scopes,
	std/states,
	std/tasks,
)

(
	#Call(..),
	#Answer(..),
	#Wrong(..),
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
	#Channel(..),
	over,
	lines,
	pair,
	#Dialect(..),
	#Caller(..),
	converse,
	posted,
	streamed,
	post,
)

// ---- Messages ----

// A call of a method. One without an 'id' is a notification, which nobody answers. The parameters are an object or an
// array.
#Call = (id = Option[Json], method = String, params = Option[Json])

// The answer to the call with this 'id'.
#Answer = (id = Json, message = Json)

// What is neither, with its 'id' if that can be read.
#Wrong = (id = Json)

// The messages of a text that holds JSON. An array of them is a batch.
read = (value : Json) -> Array[#Call | #Answer | #Wrong] {
	value
	|> (items : Array[Json]) { @if(arrays.is_empty(items), arrays.of(#Wrong(id = #Null())), arrays.map(items, read_message)) }
	 & (one) { arrays.of(read_message(one)) }
}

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

is_batch = (value : Json) -> Bool {
	value |> (items : Array[Json]) { arrays.length(items) > 0 } & (_) { #False() }
}

// The answers as one message: an array if the calls were a batch, and nothing if nobody waits for an answer.
together = (answers : Array[Json], batch : Bool) -> Option[Json] {
	arrays.is_empty(answers) |> (#True()) { #None() } & (#False()) { #Some(@if(batch, answers, arrays.at(answers, 0))) }
}

call = (id : Json, method : String, params : Option[Json]) -> Json {
	params
	|> (#Some(given)) { json.object(("jsonrpc", "2.0"), ("id", id), ("method", method), ("params", given)) }
	 & (#None()) { json.object(("jsonrpc", "2.0"), ("id", id), ("method", method)) }
}

notification = (method : String, params : Json) -> Json {
	json.object(("jsonrpc", "2.0"), ("method", method), ("params", params))
}

result = (id : Json, value : Json) -> Json { json.object(("jsonrpc", "2.0"), ("id", id), ("result", value)) }

error = (id : Json, code : Int, message : String, detail : Option[Json] = #None()) -> Json {
	json.object(("jsonrpc", "2.0"), ("id", id), ("error", error_object(code, message, detail)))
}

error_object = (code : Int, message : String, detail : Option[Json] = #None()) -> Json {
	detail
	|> (#Some(value)) { json.object(("code", code), ("message", message), ("data", value)) }
	 & (#None()) { json.object(("code", code), ("message", message)) }
}

wrong = (id : Json) -> Json { error(id, -32600, "Invalid Request") }

// The answer to a text that is not JSON.
unreadable = error(#Null(), -32700, "Parse error")

// ---- Errors ----

issue_schema = @data.of(data.#Issue(path = data.string, message = data.string))

issues_schema = @data.of((issues = data.array(issue_schema)))

// What is wrong with an input, as the data of an error.
issues_data = (issues : Array[data.#Issue]) -> Json { data.encode(issues_schema, (issues = issues)) }

// The error for an input that a schema does not accept.
invalid = (issues : Array[data.#Issue]) -> Json { error_object(-32602, "Invalid params", #Some(issues_data(issues))) }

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
	 & (#Some(-32601)) { #Unexpected(status = 404, message = text) }
	 & (#Some(-32603)) { #Unexpected(status = 500, message = text) }
	 & (#Some(-32600)) { #Unexpected(status = 400, message = text) }
	 & (#Some(-32700)) { #Unexpected(status = 400, message = text) }
	 & (#Some(code : Int)) { #Failed(error = detail, status = code, message = text) }
	 & (_) { #Unexpected(status = 500, message = text) }
}

// ---- Channels ----

// What carries messages in both directions, each of which is a text without a line break. 'receive' waits for the next
// one, and is '#None' when the other side has closed the channel. What is sent after that is lost. Several tasks can call
// 'send' at the same time.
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

// The two ends of a channel in this program, such as for a test, and what closes them.
pair = () -> (#Channel, #Channel, () -> ()) {
	there = queues.unbounded[Option[String]]()
	back = queues.unbounded[Option[String]]()
	end = (incoming : #Queue[Option[String]], outgoing : #Queue[Option[String]]) -> #Channel {
		#Channel(
			receive = () -> Option[String] { options.bind(incoming.take(), (text : Option[String]) -> Option[String] { text }) },
			send    = (text : String) { outgoing.offer(#Some(text)) },
		)
	}
	(end(back, there), end(there, back), () {
		there.offer(#None())
		back.offer(#None())
	})
}

// What a protocol says about calls, because JSON-RPC does not.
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

// What calls the methods of the other side. 'request' passes the notifications that belong to the call to its last
// argument, and returns the answer, or '#None' if the channel was closed before it came. The parameters can have the id
// of the call. If the task is cancelled, or the last argument raises a failure, the other side hears that the call is.
#Caller = (request = (String, (Int) -> Option[Json], (#Call) -> ()) -> Option[Json])

// Exchanges messages over a channel. 'answer' answers a call, and can send notifications before it returns. At most
// 'concurrency' calls run at the same time; while there are as many, no message is read.
//
// 'body' receives what calls the other side, a function that reads messages until the channel is closed, and one that
// then waits until every call has been answered. What still runs when 'body' returns is cancelled.
converse = [A, N, M](
	dialect     : #Dialect,
	answer      : (#Call, (String, Json) -> ()) <- (..N) -> Option[Json],
	channel     : #Channel,
	concurrency : Int,
	body        : (#Caller, () -> (), () -> ()) <- (..M) -> A,
) -> A {
	send = (message : Json) { channel.send(json.stringify(message)) }
	asking(dialect, send, (caller : #Caller, settle : (Json, #Call | #Answer) -> (), lose : () -> ()) -> A {
		answering(dialect, answer, concurrency, send, settle, (accept : (Json) -> (), finish : () -> ()) -> A {
			read_all = () -> () {
				channel.receive()
				|> (#None()) { lose() }
				 & (#Some(text)) {
					catch(() { json.parse(text) }) |> (#Ok(value)) { accept(value) } & (#Error(_)) { send(unreadable) }
					read_all()
				 }
			}
			body(caller, read_all, finish)
		})
	})
}

// What a channel knows of its own calls: the next id, and where the messages for each go. Nothing arrives once 'closed'.
Asking = (next = Int, waiting = #Map[Int, #Queue[#Call | #Answer]], closed = Bool)

// Runs 'body' with what calls the other side, a function that gives the call with an id a message, and one for when no
// more messages arrive.
asking = [A, N](
	dialect : #Dialect,
	send    : (Json) -> (),
	body    : (#Caller, (Json, #Call | #Answer) -> (), () -> ()) <- (..N) -> A,
) -> A {
	start : Asking = (next = 1, waiting = maps.empty(), closed = #False())
	states.cell(start, (state : () -> Asking, _ : (Asking) -> (), change : ((Asking) -> Asking) -> Asking) -> A {
		request = (method : String, params : (Int) -> Option[Json], take : (#Call) -> ()) -> Option[Json] {
			arrived = queues.unbounded[#Call | #Answer]()
			after = change((now : Asking) -> Asking {
				(next = now.next + 1, waiting = maps.insert(now.waiting, now.next, arrived), closed = now.closed)
			})
			id = after.next - 1
			@if(after.closed, arrived.close(), send(call(id, method, params(id))))
			states.cell(#False(), (ended : () -> Bool, end : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) -> Option[Json] {
				follow = () -> Option[Json] {
					arrived.take()
					|> (#Some(note : #Call)) {
						take(note)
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
					_ = change((now : Asking) -> Asking {
						(next = now.next, waiting = maps.remove(now.waiting, id), closed = now.closed)
					})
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
			after = change((now : Asking) -> Asking { (next = now.next, waiting = now.waiting, closed = #True()) })
			arrays.each(maps.values(after.waiting), (arrived : #Queue[#Call | #Answer]) { arrived.close() })
		}
		body(#Caller(request = request), settle, lose)
	})
}

// What a channel knows of the calls that it answers: how to cancel those that run, by their ids, how many have not been
// answered yet, not counting those that last, and whether the other side has closed the channel.
Answering = (running = #Map[Json, () -> ()], left = Int, closed = Bool)

// Runs 'body' with a function that takes whatever arrives, and one that waits until every call has been answered.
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
		// Starts what a call asks for. The result waits for the answer.
		run = (call : #Call, lasts : Bool) -> () -> Option[Json] {
			@if(lasts, (), places.offer(()))
			task = tasks.start(() { work(call) })
			note(call.id, (running : #Map[Json, () -> ()], id : Json) { maps.insert(running, id, task.cancel) })
			() -> Option[Json] {
				ended = task.await()
				@if(lasts, (), {
					_ = places.take()
					()
				})
				note(call.id, (running : #Map[Json, () -> ()], id : Json) { maps.remove(running, id) })
				@if(options.is_none(call.id), #None(), ended |> (#Ok(answer)) { answer } & (_) { #None() })
			}
		}
		begin = (message : #Call | #Wrong) -> () -> Option[Json] {
			now = (answer : Json) -> () -> Option[Json] { () -> Option[Json] { #Some(answer) } }
			message
			|> (#Wrong(id)) { now(wrong(id)) }
			 & (call : #Call) {
				running = state().running
				lasts = dialect.lasts(call)
				own = options.default_value(call.id, #Null())
				@if(
					options.is_some(call.id) && maps.contains_key(running, own),
					// Its answer would be taken for that of the other call.
					now(wrong(#Null())),
					@if(
						lasts && maps.size(running) >= concurrency,
						now(error(own, 503, "Too many calls run at the same time.")),
						run(call, lasts),
					),
				)
			 }
		}
		// What is left when the notifications and the answers for calls that run have reached them.
		asked_for = (message : #Call | #Answer | #Wrong) -> Option[#Call | #Wrong] {
			message
			|> (found : #Answer) {
				settle(found.id, found)
				#None()
			}
			 & (found : #Wrong) { #Some(found) }
			 & (found : #Call) {
				dialect.belongs(found)
				|> (#Some(id)) {
					settle(id, found)
					#None()
				}
				 & (#None()) {
					@if(found.method == dialect.cancel, {
						options.bind(found.params, (params : Json) { json.get(params, dialect.cancelled) })
						|> options.bind((id : Json) { maps.get(state().running, id) })
						|> (#Some(cancel)) {
							// It returns when the call has cleaned up, which others do not wait for.
							_ = tasks.start(cancel)
							#None()
						}
						 & (#None()) { #None() }
					}, #Some(found))
				 }
			 }
		}
		accept = (value : Json) {
			asked = arrays.choose(read(value), asked_for)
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

// ---- HTTP ----

// The JSON of a request that posts messages. For every other request, it raises the response.
posted = (request : #Request) -> Json {
	@if(
		request.method == "POST",
		(),
		raise(http.with_header(http.text("Method Not Allowed", status = 405), "Allow", "POST")),
	)
	@if(
		http.media_type(request) == "application/json",
		(),
		raise(http.text("The body has to be of the type application/json.", status = 415)),
	)
	catch(() { json.parse(http.body_text(request)) })
	|> (#Ok(value)) { value }
	 & (#Error(_)) { raise(http.json_response(unreadable, status = 400)) }
}

// A response that is a stream of server-sent events, each with a message: the notifications that 'answer' sends, and then
// what it returns.
streamed = [N](answer : ((String, Json) -> ()) <- (..N) -> Option[Json]) -> #Response {
	http.events((send : (String | http.#Event) -> ()) {
		answer((method : String, params : Json) { send(json.stringify(notification(method, params))) })
		|> (#Some(last)) { send(json.stringify(last)) }
		 & (#None()) { () }
	})
}

// Posts a call, passes the notifications that come before its answer to 'take', and returns the answer.
post = (
	url     : String,
	message : Json,
	take    : (#Call) -> (),
	headers : Array[(String, String)] = arrays.of(),
) <- (network : #Http, _ : #Fail[#Unexpected | #Unreachable]) -> Json {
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
	api.reached(() { network.receive(request, (response : #Response) -> Json { answer_of(response, take) }) })
}

answer_of = (response : #Response, take : (#Call) -> ()) -> Json {
	unknown = (text : String) { raise(#Unexpected(status = response.status, message = text)) }
	message = (text : String) -> #Call | #Answer {
		catch(() { json.parse(text) })
		|> (#Ok(found)) {
			read_message(found) |> (known : #Call | #Answer) { known } & (_ : #Wrong) { unknown(text) }
		}
		 & (#Error(_)) { unknown(text) }
	}
	http.media_type(response) == "text/event-stream"
	|> (#True()) {
		states.cell(#None(), (last : () -> Option[Json], write : (Option[Json]) -> (), _ : ((Option[Json]) -> Option[Json]) -> Option[Json]) {
			http.each_event(response, (event : http.#Event) {
				message(event.data) |> (note : #Call) { take(note) } & (#Answer(message, ..)) { write(#Some(message)) }
			})
			last()
			|> (#Some(answer)) { answer }
			 & (#None()) { raise(#Unreachable(message = "The connection was lost before the answer came.")) }
		})
	}
	 & (#False()) {
		text = http.body_text(response)
		message(text) |> (#Answer(message, ..)) { message } & (_ : #Call) { unknown(text) }
	 }
}
