// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// GraphQL over a WebSocket, as the protocol "graphql-transport-ws" says, which the common clients for browsers speak.
// Many requests can be answered at the same time, each with an id that the client makes.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(#Queue) = std/concurrency/queues,
	std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(bound, if, show) = std/core,
	std/data/bytes,
	std/data/encoding,
	(Json) = std/data/json,
	(catch, raise) = std/failures,
	(#Http, #Socket, Message) = std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#About, #Caller, #Remote, #Unreachable) = std/rpc,
	(#Answer, #Refused, #Request, #Server, prepare) = std/rpc/graphql/execution,
	(#Operation, question, take_answer) = std/rpc/graphql/questions,
	(#Clock) = std/system/clock,
	std/system/time,
)

(
	protocol,
	serve,
	connect,
)

protocol = "graphql-transport-ws"

text_of = (message : Message) -> String {
	message |> (text : String) { text } & (data : bytes.Bytes) { encoding.from_utf8_lossy(data) }
}

// The JSON of a message, or '#None' if it is none.
read = (message : Message) -> Option[Json] {
	catch(() { json.parse(text_of(message)) }) |> (#Ok(found)) { #Some(found) } & (_) { #None() }
}

member = (message : Option[Json], name : String) -> String {
	options.flat_map(message, (found : Json) { json.get(found, name) }) |> (#Some(text : String)) { text } & (_) { "" }
}

// A message, whose 'payload' is JSON already.
written = (type : String, id : String = "", payload : String = "") -> String {
	"{" <> @if(id == "", "", "\"id\":" <> json.stringify(id) <> ",") <> "\"type\":\"" <> type <> "\"" <> @if(payload == "", "", ",\"payload\":" <> payload) <> "}"
}

// ---- The side that answers ----

// How long a client can take to begin.
patience = time.seconds(10)

// Answers the requests that arrive until the client leaves, at most 'concurrency' at the same time. What still runs then
// is cancelled. The caller is that of the request with 'headers', and of the payload with which the client begins,
// whose members that are texts come first: a browser cannot set the headers of a WebSocket.
serve = [N](
	server       : #Server[(..N, #Caller)],
	socket       : #Socket,
	read_request : (Json) -> Option[#Request],
	concurrency  : Int,
	headers      : Array[(String, String)],
) <- (_ : #Clock) -> () {
	ready = tasks.timeout(patience, () { greet(socket) })
	ready
	|> (#None()) { socket.close(4408, "Connection initialisation timeout") }
	 & (#Some(#None())) { () }
	 & (#Some(#Some(said))) {
		answer_all(server, socket, read_request, concurrency) <- (#Caller(headers = arrays.concat(arrays.of(said, headers))))
	 }
}

// Waits for the message with which a client begins, and gives the headers that its payload adds.
greet = (socket : #Socket) -> Option[Array[(String, String)]] {
	refuse = (status : Int, reason : String) -> Option[Array[(String, String)]] {
		socket.close(status, reason)
		#None()
	}
	socket.receive()
	|> (#None()) { #None() }
	 & (#Some(message)) {
		found = read(message)
		member(found, "type")
		|> ("connection_init") {
			socket.send(written("connection_ack"))
			#Some(said_in(options.flat_map(found, (found : Json) { json.get(found, "payload") })))
		}
		 & ("ping") {
			socket.send(written("pong"))
			greet(socket)
		 }
		 & ("pong") { greet(socket) }
		 & ("subscribe") { refuse(4401, "Unauthorized") }
		 & (_) { refuse(4400, "Invalid message") }
	 }
}

// The members of a payload that are texts.
said_in = (payload : Option[Json]) -> Array[(String, String)] {
	payload
	|> (#Some(members : #Map[String, Json])) {
		arrays.choose(maps.to_array(members), (entry : (String, Json)) -> Option[(String, String)] {
			entry.1 |> (value : String) { #Some((entry.0, value)) } & (_) { #None() }
		})
	}
	 & (_) { arrays.of() }
}

// What runs, by its id: how to cancel it, and which request it is, because a client can use an id again.
Running = #Map[String, (request = Int, cancel = () -> ())]

// What a request says, and whether it says nothing after it.
Said = (id = String, request = Int, message = String, last = Bool)

answer_all = [N](server : #Server[(..N)], socket : #Socket, read_request : (Json) -> Option[#Request], concurrency : Int) -> () {
	states.cell(maps.empty(), (running : () -> Running, _ : (Running) -> (), change : ((Running) -> Running) -> Running) {
		// A client that cancels a request can use its id at once, while the request has not noticed yet. One task sends what
		// the requests say, so that nothing of the old one can come after a message of the new one.
		outgoing = queues.bounded[Said](1)
		deliver = (said : Said) {
			is_wanted = (now : Running) -> Bool {
				maps.get(now, said.id) |> (#Some(one)) { one.request == said.request } & (#None()) { #False() }
			}
			@if(is_wanted(running()), {
				// The id is free before the client hears of the end, because it can then use it again.
				@if(said.last, {
					_ = change((now : Running) -> Running { @if(is_wanted(now), maps.remove(now, said.id), now) })
					()
				}, ())
				socket.send(said.message)
			}, ())
		}
		work = bound(((id : String, number : Int, request : #Request)) {
			// It begins once it is known to run, because one change of the state waits for another.
			_ = change((now : Running) -> Running { now })
			say = (message : String, last : Bool) { outgoing.offer((id = id, request = number, message = message, last = last)) }
			catch(() { prepare(server, request) })
			|> (#Error(refused : #Refused)) { say(written("error", id, json.stringify(refused.errors)), #True()) }
			 & (#Ok(prepared)) {
				prepared.run((answer : #Answer) { say(written("next", id, answer.text), #False()) })
				say(written("complete", id), #True())
			 }
		})
		scopes.run(() {
			_ = tasks.start(() { queues.each(outgoing, deliver) })
			begin = bound((operation : (String, Int, #Request)) -> () -> () { tasks.start(() { work(operation) }).cancel })
			next = (number : Int) -> () {
				socket.receive()
				|> (#None()) { () }
				 & (#Some(message)) {
					found = read(message)
					id = member(found, "id")
					asked = options.flat_map(options.flat_map(found, (found : Json) { json.get(found, "payload") }), read_request)
					(member(found, "type"), asked)
					|> (("subscribe", #Some(request)) ? id != "") {
						@if(
							maps.contains_key(running(), id),
							socket.close(4409, "Subscriber for " <> id <> " already exists"),
							@if(
								maps.size(running()) >= concurrency,
								socket.send(written("error", id, "[{\"message\":\"Too many requests run at the same time.\"}]")),
								{
									_ = change((now : Running) -> Running {
										maps.insert(now, id, (request = number, cancel = begin((id, number, request))))
									})
									()
								},
							),
						)
						next(number + 1)
					}
					 & (("complete", _)) {
						maps.get(running(), id)
						|> (#Some(one)) {
							_ = change((now : Running) -> Running { maps.remove(now, id) })
							// It returns when the work has cleaned up, which others do not wait for.
							_ = tasks.start(one.cancel)
							()
						}
						 & (#None()) { () }
						next(number)
					 }
					 & (("ping", _)) {
						socket.send(written("pong"))
						next(number)
					 }
					 & (("pong", _)) { next(number) }
					 & (("connection_init", _)) { socket.close(4429, "Too many initialisation requests") }
					 & (_) { socket.close(4400, "Invalid message") }
				 }
			}
			next(1)
		})
	})
}

// ---- The side that asks ----

// What a connection knows: the next id, and where the messages for each go. Nothing arrives once 'closed'.
Asking = (next = Int, waiting = #Map[String, #Queue[Json]], closed = Bool)

connect = [A, N](
	url        : String,
	body       : () <- (..N, #Remote) -> A,
	operations : Array[#Operation],
	levels     : Int,
	headers    : Array[(String, String)],
	payload    : Json,
) <- (_ : #Http) -> A {
	talk = bound((remote : #Remote) -> A { body() <- (remote) })
	http.connect(url, (socket : #Socket) -> A {
		lost = () -> #Unreachable {
			reason = socket.closed() |> (#Some((status, reason))) { " It said " <> show(status) <> ": " <> reason } & (#None()) { "" }
			#Unreachable(message = "The server closed the connection." <> reason)
		}
		// What arrives, without what only keeps the connection open.
		receive = () -> Option[Json] {
			options.flat_map(socket.receive(), read)
			|> (#Some(message) ? member(#Some(message), "type") == "ping") {
				socket.send(written("pong"))
				receive()
			}
			 & (found) { found }
		}
		socket.send(written("connection_init", payload = json.stringify(payload)))
		@if(member(receive(), "type") == "connection_ack", (), raise(lost()))
		start : Asking = (next = 1, waiting = maps.empty(), closed = #False())
		states.cell(start, (state : () -> Asking, _ : (Asking) -> (), change : ((Asking) -> Asking) -> Asking) -> A {
			listen = () -> () {
				receive()
				|> (#Some(message)) {
					maps.get(state().waiting, member(#Some(message), "id")) |> (#Some(arrived)) { arrived.offer(message) } & (#None()) { () }
					listen()
				}
				 & (#None()) {
					after = change((now : Asking) -> Asking { (next = now.next, waiting = now.waiting, closed = #True()) })
					arrays.each(maps.values(after.waiting), (arrived : #Queue[Json]) { arrived.close() })
				 }
			}
			ask = (about : #About, input : Json, action : (Json) -> ()) {
				asked = question(about, input, operations, levels)
				arrived = queues.unbounded[Json]()
				after = change((now : Asking) -> Asking {
					(next = now.next + 1, waiting = maps.insert(now.waiting, show(now.next), arrived), closed = now.closed)
				})
				id = show(after.next - 1)
				@if(after.closed, arrived.close(), socket.send(written("subscribe", id, json.stringify(asked.message))))
				states.cell(#False(), (ended : () -> Bool, end : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) {
					follow = () -> () {
						arrived.take()
						|> (#None()) {
							end(#True())
							raise(lost())
						}
						 & (#Some(message)) {
							payload = json.get(message, "payload") |> options.default_value(message)
							member(#Some(message), "type")
							|> ("next") {
								take_answer(asked, about, payload, 200, action)
								follow()
							}
							 & ("error") {
								end(#True())
								take_answer(asked, about, json.object(errors = payload), 422, action)
							 }
							 & (_) { end(#True()) }
						 }
					}
					scopes.ensure(follow, () {
						_ = change((now : Asking) -> Asking { (next = now.next, waiting = maps.remove(now.waiting, id), closed = now.closed) })
						@if(ended(), (), socket.send(written("complete", id)))
					})
				})
			}
			scopes.run(() {
				_ = tasks.start(listen)
				talk(#Remote(ask = ask))
			})
		})
	}, headers = arrays.append(headers, arrays.of(("Sec-WebSocket-Protocol", protocol))))
}
