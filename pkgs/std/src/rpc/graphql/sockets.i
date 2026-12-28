// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// GraphQL over a WebSocket, as the protocol "graphql-transport-ws" says, which the common clients for browsers speak.
// Many requests can be answered at the same time, each with an id that the client makes.
//
// Not for other packages: import 'std/rpc/graphql'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/queues,
	std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(bound, if, show) = std/core,
	std/data/bytes,
	std/data/encoding,
	(Json) = std/data/json,
	(catch, raise) = std/failures,
	(#Http) = std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Remote) = std/rpc,
	std/rpc/graphql/execution,
	std/rpc/graphql/questions,
	(#Clock) = std/system/clock,
	std/system/time,
)

(
	protocol,
	serve,
	connect,
)

// protocol is the name of the protocol that a WebSocket of GraphQL asks for.
protocol = "graphql-transport-ws"

text_of : (http.Message) -> String = (text : String) { text } & (data : bytes.Bytes) { encoding.from_utf8_lossy(data) }

// read returns the JSON that a message holds, if it holds any.
read = (message : http.Message) -> Option[Json] { results.to_option(catch(() { json.parse(text_of(message)) })) }

member = (message : Option[Json], name : String) -> Option[String] {
	options.flat_map(message, (object) { json.get(object, name) })
	|> options.flat_map((value : Json) -> Option[String] { value |> (text : String) { #Some(text) } & (_) { #None() } })
}

// message_of returns a message of the protocol. Its payload is JSON already.
message_of = (type : String, id : Option[String] = #None(), payload : Option[String] = #None()) -> String {
	id_member = id |> (#Some(text)) { "\"id\":" <> json.stringify(text) <> "," } & (#None()) { "" }
	payload_member = payload |> (#Some(text)) { ",\"payload\":" <> text } & (#None()) { "" }
	"{" <> id_member <> "\"type\":\"" <> type <> "\"" <> payload_member <> "}"
}

// ---- The side that answers ----

// patience is how long a client can take to begin.
patience = time.seconds(10)

// serve answers the requests that arrive until the client leaves, at most 'concurrency' at the same time. What still
// runs then is cancelled. The caller is that of the request with 'headers', and of the payload with which the client
// begins, whose members that are texts come first: a browser cannot set the headers of a WebSocket. 'read_request'
// reads what the payload of a request says.
serve = [N](
	server       : execution.#Server[(..N, rpc.#Caller)],
	socket       : http.#Socket,
	read_request : (Json) -> Option[execution.#Request],
	concurrency  : Int,
	headers      : Array[(String, String)],
) <- (_ : #Clock) -> () {
	tasks.timeout(patience, () { greet(socket) })
	|> (#None()) { socket.close(4408, "Connection initialisation timeout") }
	 & (#Some(#None())) { () }
	 & (#Some(#Some(added))) {
		caller = rpc.#Caller(headers = arrays.concat(arrays.of(added, headers)))
		answer_all(server, socket, read_request, concurrency) <- (caller)
	 }
}

// greet waits for the message with which a client begins, and returns the headers that its payload adds, or '#None' for
// a client that it has turned away.
greet = (socket : http.#Socket) -> Option[Array[(String, String)]] {
	turn_away = (status : Int, reason : String) -> Option[Array[(String, String)]] {
		socket.close(status, reason)
		#None()
	}
	socket.receive()
	|> (#None()) { #None() }
	 & (#Some(message)) {
		data = read(message)
		member(data, "type")
		|> (#Some("connection_init")) {
			socket.send(message_of("connection_ack"))
			#Some(headers_in(options.flat_map(data, (object) { json.get(object, "payload") })))
		}
		 & (#Some("ping")) {
			socket.send(message_of("pong"))
			greet(socket)
		 }
		 & (#Some("pong")) { greet(socket) }
		 & (#Some("subscribe")) { turn_away(4401, "Unauthorized") }
		 & (_) { turn_away(4400, "Invalid message") }
	 }
}

// headers_in returns the members of a payload that are texts, as headers.
headers_in = (payload : Option[Json]) -> Array[(String, String)] {
	payload
	|> (#Some(members : #Map[String, Json])) {
		arrays.choose(maps.to_array(members), ((name : String, value : Json)) -> Option[(String, String)] {
			value |> (text : String) { #Some((name, text)) } & (_) { #None() }
		})
	}
	 & (_) { arrays.of() }
}

// Running is what runs, by its id: how to cancel it, and the number of its request, because a client can use an id
// again.
Running = #Map[String, (number = Int, cancel = () -> ())]

// Said is what a request says, and whether it says nothing after it.
Said = (id = String, number = Int, message = String, last = Bool)

answer_all = [N](
	server       : execution.#Server[(..N)],
	socket       : http.#Socket,
	read_request : (Json) -> Option[execution.#Request],
	concurrency  : Int,
) -> () {
	states.cell(maps.empty(), (running : () -> Running, _ : (Running) -> (), change : ((Running) -> Running) -> Running) {
		// A client that cancels a request can use its id at once, while the request has not noticed yet. One task sends
		// what the requests say, so that nothing of the old one can come after a message of the new one.
		outgoing = queues.bounded[Said](1)
		deliver = (said : Said) {
			is_wanted = (now : Running) -> Bool {
				options.map(maps.get(now, said.id), (one) { one.number }) == #Some(said.number)
			}
			forget = () {
				_ = change((now : Running) -> Running { @if(is_wanted(now), maps.remove(now, said.id), now) })
				()
			}
			@if(is_wanted(running()), {
				// The id is free before the client hears of the end, because it can then use it again.
				@if(said.last, forget(), ())
				socket.send(said.message)
			}, ())
		}
		work = bound(((id : String, number : Int, request : execution.#Request)) {
			// It begins once it is known to run, because one change of the state waits for another.
			_ = change((now : Running) -> Running { now })
			say = (message : String, last : Bool) { outgoing.offer((id = id, number = number, message = message, last = last)) }
			catch(() { execution.prepare(server, request) })
			|> (#Error(refused)) {
				say(message_of("error", id = #Some(id), payload = #Some(json.stringify(refused.errors))), last = #True())
			}
			 & (#Ok(prepared)) {
				prepared.run((answer : execution.#Answer) {
					say(message_of("next", id = #Some(id), payload = #Some(answer.text)), last = #False())
				})
				say(message_of("complete", id = #Some(id)), last = #True())
			 }
		})
		scopes.run(() {
			_ = tasks.start(() { queues.each(outgoing, deliver) })
			begin = bound((job : (String, Int, execution.#Request)) -> () -> () { tasks.start(() { work(job) }).cancel })
			subscribe = (id : String, number : Int, request : execution.#Request) {
				@if(maps.size(running()) >= concurrency, {
					errors = "[{\"message\":\"Too many requests run at the same time.\"}]"
					socket.send(message_of("error", id = #Some(id), payload = #Some(errors)))
				}, {
					_ = change((now : Running) -> Running {
						maps.insert(now, id, (number = number, cancel = begin((id, number, request))))
					})
					()
				})
			}
			next = (number : Int) -> () {
				socket.receive()
				|> (#None()) { () }
				 & (#Some(message)) {
					data = read(message)
					asked = options.flat_map(data, (object) { json.get(object, "payload") }) |> options.flat_map(read_request)
					(member(data, "type"), member(data, "id"), asked)
					|> ((#Some("subscribe"), #Some(id), #Some(request)) ? id != "") {
						@if(
							maps.contains_key(running(), id),
							socket.close(4409, "Subscriber for " <> id <> " already exists"),
							subscribe(id, number, request),
						)
						next(number + 1)
					}
					 & ((#Some("complete"), id, _)) {
						options.flat_map(id, (key) { maps.get(running(), key) |> options.map((one) { (key, one) }) })
						|> (#Some((key, one))) {
							_ = change((now : Running) -> Running { maps.remove(now, key) })
							// It returns when the work has cleaned up, which others do not wait for.
							_ = tasks.start(one.cancel)
							()
						}
						 & (#None()) { () }
						next(number)
					 }
					 & ((#Some("ping"), _, _)) {
						socket.send(message_of("pong"))
						next(number)
					 }
					 & ((#Some("pong"), _, _)) { next(number) }
					 & ((#Some("connection_init"), _, _)) { socket.close(4429, "Too many initialisation requests") }
					 & (_) { socket.close(4400, "Invalid message") }
				 }
			}
			next(1)
		})
	})
}

// ---- The side that asks ----

// Asking is what a connection knows: the next id, and where the messages for each go. Nothing arrives once 'closed'.
Asking = (next = Int, waiting = #Map[String, queues.#Queue[Json]], closed = Bool)

// connect runs 'body' with what calls procedures over a WebSocket, which stays open meanwhile. 'payload' is what the
// server wants to know first, such as who asks, and the other parameters are those of 'graphql.client'.
connect = [A, N](
	url        : String,
	body       : () <- (..N, #Remote) -> A,
	operations : Array[questions.#Operation],
	levels     : Int,
	headers    : Array[(String, String)],
	payload    : Json,
) <- (_ : #Http) -> A {
	run_body = bound((remote : #Remote) -> A { body() <- (remote) })
	http.connect(url, (socket : http.#Socket) -> A {
		lost = () -> rpc.#Unreachable {
			said = socket.closed()
				|> (#Some((status, reason))) { " It said " <> show(status) <> ": " <> reason }
				 & (#None()) { "" }
			rpc.#Unreachable(message = "The server closed the connection." <> said)
		}
		// What arrives, without what only keeps the connection open.
		receive = () -> Option[Json] {
			options.flat_map(socket.receive(), read)
			|> (#Some(message) ? member(#Some(message), "type") == #Some("ping")) {
				socket.send(message_of("pong"))
				receive()
			}
			 & (other) { other }
		}
		socket.send(message_of("connection_init", payload = #Some(json.stringify(payload))))
		@if(member(receive(), "type") == #Some("connection_ack"), (), raise(lost()))
		start : Asking = (next = 1, waiting = maps.empty(), closed = #False())
		states.cell(start, (state : () -> Asking, _ : (Asking) -> (), change : ((Asking) -> Asking) -> Asking) -> A {
			listen = () -> () {
				receive()
				|> (#Some(message)) {
					options.flat_map(member(#Some(message), "id"), (id) { maps.get(state().waiting, id) })
					|> (#Some(arrived)) { arrived.offer(message) }
					 & (#None()) { () }
					listen()
				}
				 & (#None()) {
					after = change((now : Asking) -> Asking { (..now, closed = #True()) })
					arrays.each(maps.values(after.waiting), (arrived : queues.#Queue[Json]) { arrived.close() })
				 }
			}
			ask = (about : rpc.#About, input : Json, action : (Json) -> ()) {
				question = questions.of(about, input, operations, levels)
				arrived = queues.unbounded[Json]()
				after = change((now : Asking) -> Asking {
					(..now, next = now.next + 1, waiting = maps.insert(now.waiting, show(now.next), arrived))
				})
				id = show(after.next - 1)
				@if(after.closed, arrived.close(), {
					socket.send(message_of("subscribe", id = #Some(id), payload = #Some(json.stringify(question.message))))
				})
				states.cell(#False(), (ended : () -> Bool, end : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) {
					follow = () -> () {
						arrived.take()
						|> (#None()) {
							end(#True())
							raise(lost())
						}
						 & (#Some(message)) {
							data = json.get(message, "payload") |> options.default_value(message)
							member(#Some(message), "type")
							|> (#Some("next")) {
								questions.take_answer(question, about, data, status = 200, action = action)
								follow()
							}
							 & (#Some("error")) {
								end(#True())
								questions.take_answer(question, about, json.object(errors = data), status = 422, action = action)
							 }
							 & (_) { end(#True()) }
						 }
					}
					scopes.ensure(follow, () {
						_ = change((now : Asking) -> Asking { (..now, waiting = maps.remove(now.waiting, id)) })
						@if(ended(), (), socket.send(message_of("complete", id = #Some(id))))
					})
				})
			}
			scopes.run(() {
				_ = tasks.start(listen)
				run_body(#Remote(ask = ask))
			})
		})
	}, headers = arrays.append(headers, arrays.of(("Sec-WebSocket-Protocol", protocol))))
}
