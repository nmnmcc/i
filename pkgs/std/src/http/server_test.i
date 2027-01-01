// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What a client sees is the same in memory, where the clock of the test decides the time, and over the network with
// both versions of HTTP.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	std/concurrency/queues,
	std/concurrency/scopes,
	std/concurrency/tasks,
	(if, not, show) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	std/data/strings,
	(catch, raise) = std/failures,
	(#Network) = std/host,
	(#Http, #Request, #Response) = std/http,
	std/http/server,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	std/rpc/api,
	std/rpc/protocols,
	(#Clock) = std/system/clock,
	std/system/log,
	std/system/time,
	std/testing,
)

(
	a_request_reaches_the_handler,
	a_response_reaches_the_client,
	bytes_are_not_changed,
	a_handler_can_call_deeply,
	requests_are_answered_at_the_same_time,
	a_client_that_gives_up_leaves_the_handler,
	events_arrive_as_they_are_written,
	a_quiet_stream_shows_that_it_is_alive,
	bodies_are_sent_in_parts,
	a_response_can_have_trailers,
	a_request_cannot_have_trailers,
	both_sides_send_at_the_same_time,
	a_client_leaves_a_response_that_does_not_end,
	what_writes_a_body_can_fail,
	messages_go_both_ways,
	a_closed_connection_ends_the_messages,
	a_connection_says_why_it_closes,
	a_connection_has_a_protocol,
	a_side_only_sends,
	a_server_waits_for_messages_and_for_news,
	a_wait_that_is_given_up_loses_no_message,
	a_message_that_is_given_up_leaves_the_connection,
	a_handler_refuses_a_connection,
	an_address_without_a_server_is_unreachable,
	a_whole_body_has_a_limit,
	an_unknown_encoding_gives_bytes,
	a_request_can_have_the_whole_address,
	a_server_listens_until_it_is_cancelled,
	a_server_does_not_wait_for_who_says_nothing,
	a_server_that_stops_answers_what_it_has_received,
	a_server_that_stops_does_not_wait_for_what_never_ends,
	a_server_that_stops_cancels_what_takes_longer_than_its_grace,
	procedures_are_called_over_a_network,
	a_client_keeps_no_cookies,
	a_client_follows_redirects,
	a_client_checks_the_end_of_a_compressed_response,
	an_idle_server_does_not_hold_back_the_clock,
	a_client_whose_authority_holds_no_certificate_is_a_mistake,
	a_client_verifies_the_certificate_of_a_server,
	a_body_that_arrives_is_taken_in_parts_once,
	a_body_is_gone_after_its_request_has_been_answered,
	a_body_is_gone_when_receive_has_returned,
	a_server_with_a_setting_that_cannot_be_is_a_mistake,
	a_server_that_cannot_listen_raises_why,
	writing_after_a_response_has_ended_is_a_mistake,
)

linger : (String, String) <- (#Network) -> Any = @extern("server_test_linger", pure = #True())
exchange : (String, String) <- (#Network) -> String = @extern("server_test_exchange", pure = #True())

make_certificate : (Bool) -> (String, String) = @extern("server_test_certificate")

// both_ways runs 'body' with the address of 'handler', in memory and over the network with HTTP/1.1 and with HTTP/2.
both_ways = [E](
	handler : http.Handler[(#Clock)],
	body    : (String) <- (#Clock, #Http, #Fail[E], testing.#Test) -> (),
) -> () {
	testing.step("in memory", () { http.fixed(handler, () { body("http://server") }) })
	testing.step("over the network", () { served(handler, body) })
	testing.step("over the network with HTTP/2", () { served(handler, (address) { body(with_http_2(address)) }) })
}

// with_http_2 returns the address for a client that knows that the server speaks HTTP/2.
with_http_2 = (address : String) -> String { strings.replace(address, "http://", "h2c://") }

// served runs 'body' with the address of a server of 'handler' on the network.
served = [E](
	handler   : http.Handler[(#Clock)],
	body      : (String) <- (#Clock, #Http, #Network, #Fail[E], testing.#Test) -> (),
	body_size : Int = 30000000,
) -> () {
	testing.real(() {
		server.serve(handler, (address : String) { http.live(() { body(address) }) }, body_size = body_size)
	})
}

// soon returns the next value of the queue, and fails the test if none comes within 30 seconds.
soon = [A](queue : queues.#Queue[A]) -> A {
	tasks.timeout(time.seconds(30), queue.take)
	|> (#Some(#Some(value))) { value }
	 & (_) { testing.fail("Nothing has arrived.") }
}

a_request_reaches_the_handler = () {
	handler = (request : #Request) -> #Response {
		http.text(show((
			request.method,
			http.path(request),
			http.queries(request, "q"),
			http.header(request, "x-name"),
			http.header(request, "Content-Type"),
			http.body_text(request),
			// A body that was taken whole is kept, so it can be taken again.
			bytes.length(http.body_bytes(request)),
		)))
	}
	both_ways(handler, (address) <- (client : #Http) {
		answer_to = (request : #Request) { http.body_text(client.send(request)) }
		plain = http.request("GET", address)
		testing.equal(answer_to(plain), show(("GET", "/", arrays.of(), #None(), #None(), "", 0)))
		headers = arrays.of(("X-Name", "é"), ("Content-Type", "text/x"))
		put = http.request("PUT", address <> "/a%20b?q=a+b%26&q=c", body = "é", headers = headers)
		testing.equal(answer_to(put), show(("PUT", "/a%20b", arrays.of("a b&", "c"), #Some("é"), #Some("text/x"), "é", 2)))
	})
}

a_response_reaches_the_client = () {
	handler = (request : #Request) -> #Response {
		http.path(request)
		|> ("/raised") { raise(http.text("short and stout", status = 418)) }
		 & ("/twice") {
			#Response(status = 200, headers = arrays.of(("X-A", "1"), ("X-A", "é")), body = "")
		 }
		 & (_) { http.text("found") }
	}
	both_ways(handler, (address) <- (client : #Http) {
		raised = http.get(address <> "/raised")
		testing.equal((raised.status, raised.body), (418, "short and stout"))
		testing.equal(http.header(raised, "content-type"), #Some("text/plain; charset=utf-8"))
		testing.equal(http.header_values(http.get(address <> "/twice"), "X-A"), arrays.of("1", "é"))
		head = client.send(http.request("HEAD", address))
		testing.equal((head.status, head.body), (200, ""))
		testing.check(http.is_success(head), "The answer to HEAD is not a success.")
	})
}

// part is 64 KiB, which tests send as a part of a body.
part = bytes.from_array(arrays.init(65536, (n) { n % 251 }))

bytes_are_not_changed = () {
	handler = (request : #Request) -> #Response {
		reversed = bytes.from_array(arrays.reverse(bytes.to_array(http.body_bytes(request))))
		http.bytes(reversed, media_type = options.default_value(http.header(request, "X-Media-Type"), "image/png"))
	}
	both_ways(handler, (address) {
		small = http.post(address, bytes.from_array(arrays.of(0, 1, 255, 128)))
		testing.equal(small.body, bytes.from_array(arrays.of(128, 255, 1, 0)))
		large = bytes.from_array(arrays.init(1000000, (n) { n % 251 }))
		twice = http.post(address, http.body_bytes(http.post(address, large)))
		testing.check(twice.body == large, "The bytes that came back are not those that were sent.")
		// A client gives a text where the content type says so.
		text = http.post(address, "ab", headers = arrays.of(("X-Media-Type", "application/x+json")))
		testing.equal(text.body, "ba")
	})
}

// depth returns 'n' by as many calls, which are not tail calls, so that they use the stack.
depth = (n : Int) -> Int { @if(n == 0, 0, 1 + depth(n - 1)) }

a_handler_can_call_deeply = () {
	handler = (request : #Request) -> #Response {
		http.path(request)
		|> ("/parts") { http.stream((write) { write(show(depth(100000))) }, media_type = "text/plain") }
		 & (_) { http.text(show(depth(100000))) }
	}
	both_ways(handler, (address) {
		testing.equal(http.get(address).body, "100000")
		testing.equal(http.get(address <> "/parts").body, "100000")
	})
}

requests_are_answered_at_the_same_time = () {
	arrived = queues.unbounded[Int]()
	together = queues.unbounded[Int]()
	// Each request waits until all of them have arrived.
	handler = (_ : #Request) -> #Response {
		arrived.offer(1)
		http.text(show(together.take()))
	}
	both_ways(handler, (address) {
		(answers, _) = tasks.both(
			() { tasks.map(arrays.range(0, 100), (_) { http.body_text(http.get(address)) }, concurrency = 100) },
			() {
				arrays.each(arrays.range(0, 100), (_) {
					_ = arrived.take()
					()
				})
				arrays.each(arrays.range(0, 100), together.offer)
			},
		)
		testing.equal(arrays.length(arrays.distinct(answers)), 100)
	})
}

a_client_that_gives_up_leaves_the_handler = () {
	began = queues.unbounded[String]()
	left = queues.unbounded[String]()
	handler = (_ : #Request) <- (clock : #Clock) -> #Response {
		scopes.ensure(
			() {
				began.offer("began")
				clock.sleep(60000)
				http.empty()
			},
			() { left.offer("cleaned up") },
		)
	}
	both_ways(handler, (address) {
		// The task that ends first ends the other one.
		won = tasks.race_first(arrays.of(() { http.get(address).status }, () { strings.length(soon(began)) }))
		testing.equal(won, 5)
		testing.equal(soon(left), "cleaned up")
	})
}

events_arrive_as_they_are_written = () {
	seen = queues.unbounded[String]()
	handler = (_ : #Request) -> #Response {
		http.events((send) {
			send("first")
			// The second event is written when the first has arrived, so nothing is kept back.
			_ = seen.take()
			send(http.event("second\nof two lines", name = "note", id = "2"))
		})
	}
	both_ways(handler, (address) <- (client : #Http) {
		events = client.receive(http.request("GET", address), (response) {
			testing.equal(http.header(response, "Content-Type"), #Some("text/event-stream"))
			coroutines.collect((yield : (http.#Event) -> ()) {
				http.each_event(response, (event) {
					yield(event)
					seen.offer(event.data)
				})
			})
		})
		testing.equal(events, arrays.of(http.event("first"), http.event("second\nof two lines", name = "note", id = "2")))
		testing.equal(soon(seen), "second\nof two lines")
	})
}

a_quiet_stream_shows_that_it_is_alive = () {
	seen = queues.unbounded[()]()
	// The handler waits for the client to see that the stream is alive, so the test does not depend on how fast it
	// runs.
	handler = (_ : #Request) -> #Response {
		http.events((send) {
			send("first")
			_ = seen.take()
			send("second")
		})
	}
	testing.real(() {
		server.serve(handler, (address) {
			http.live(() <- (client : #Http) {
				lines = client.receive(http.request("GET", address), (response) {
					coroutines.collect((yield : (String) -> ()) {
						http.each_line(response, (line) {
							@if(line == ":", seen.offer(()), ())
							yield(line)
						})
					})
				})
				// A comment can also come before the first event.
				testing.equal(
					arrays.filter(lines, (line) { line != "" && line != ":" }),
					arrays.of("data: first", "data: second"),
				)
			})
		}, quiet = time.milliseconds(50))
	})
}

// byte_count returns the number of bytes of a body, which it does not keep.
byte_count = (message : #Request | #Response) -> Int {
	arrays.sum(coroutines.collect((yield : (Int) -> ()) {
		http.each_chunk(message, (chunk) { yield(bytes.length(chunk)) })
	}))
}

bodies_are_sent_in_parts = () {
	handler = (request : #Request) -> #Response {
		http.path(request)
		|> ("/count") { http.text(show(byte_count(request))) }
		 & ("/echo") { http.stream((write) { http.each_chunk(request, write) }, media_type = "text/plain") }
		 & (_) { http.stream((write) { arrays.each(arrays.range(0, 100), (_) { write(part) }) }) }
	}
	both_ways(handler, (address) <- (client : #Http) {
		sent = http.parts((write) { arrays.each(arrays.range(0, 100), (_) { write(part) }) })
		testing.equal(http.post(address <> "/count", sent).body, "6553600")
		testing.equal(client.receive(http.request("GET", address), byte_count), 6553600)
		testing.equal(bytes.length(http.body_bytes(http.get(address))), 6553600)
		lines = http.parts((write) {
			write("one\r\ntw")
			write("o\n\nlas")
			write(encoding.to_utf8("t"))
		})
		echoed = client.receive(http.request("POST", address <> "/echo", body = lines), (response) {
			coroutines.collect((yield : (String) -> ()) { http.each_line(response, yield) })
		})
		testing.equal(echoed, arrays.of("one", "two", "", "last"))
	})
}

// trailers_of returns what a client receives of a response in parts: its body and its trailers, or what goes wrong.
trailers_of = (address : String) <- (client : #Http) {
	catch(() {
		client.receive(http.request("GET", address), (response) {
			response.body
			|> (stream : http.#Stream) {
				heard = queues.unbounded[Bytes]()
				trailers = stream.chunks(heard.offer)
				heard.close()
				(encoding.from_utf8_lossy(bytes.concat(queues.drain(heard))), trailers)
			}
			 & (_) { testing.fail("The body does not arrive in parts.") }
		})
	})
}

a_response_can_have_trailers = () {
	handler = (_ : #Request) -> #Response {
		http.stream((write) {
			write("all")
			write(" of it")
			arrays.of(("x-count", "2"), ("x-word", "naïve"))
		})
	}
	whole = #Ok(("all of it", arrays.of(("x-count", "2"), ("x-word", "naïve"))))
	testing.step("in memory", () { http.fixed(handler, () { testing.equal(trailers_of("http://server"), whole) }) })
	served(handler, (address) {
		testing.step("with HTTP/2", () { testing.equal(trailers_of(with_http_2(address)), whole) })
		testing.step("not with HTTP/1.1", () {
			trailers_of(address)
			|> (#Error(_ : http.#Unreachable)) { () }
			 & (other) { testing.fail("The response is taken for complete: " <> show(other)) }
		})
	})
}

a_request_cannot_have_trailers = () {
	both_ways((request) { http.text(http.body_text(request)) }, (address) {
		sent = http.parts((write) {
			write("all")
			arrays.of(("x-count", "1"))
		})
		testing.equal(testing.panics(() { http.post(address, sent) }), "http.request: a request cannot have trailers.")
	})
}

both_sides_send_at_the_same_time = () {
	handler = (request : #Request) -> #Response {
		http.stream((write) { http.each_line(request, (line) { write(strings.to_upper(line) <> "\n") }) })
	}
	// Each side waits for the other before it sends the next part.
	served(handler, (address) <- (client : #Http) {
		answers = queues.unbounded[String]()
		sent = http.parts((write) {
			write("one\n")
			testing.equal(soon(answers), "ONE")
			write("two\n")
			testing.equal(soon(answers), "TWO")
		})
		client.receive(http.request("POST", with_http_2(address), body = sent), (response) {
			http.each_line(response, answers.offer)
		})
	})
}

// ticking sends the numbers from 'count' on, one every 5 milliseconds, until it is cancelled.
ticking = (send : (String) -> (), count : Int) <- (clock : #Clock) -> () {
	send(show(count))
	clock.sleep(5)
	ticking(send, count + 1)
}

a_client_leaves_a_response_that_does_not_end = () {
	left = queues.unbounded[String]()
	handler = (_ : #Request) -> #Response {
		http.events((send) { scopes.ensure(() { ticking(send, 0) }, () { left.offer("cleaned up") }) })
	}
	// A client that has what it wants leaves, and the server lets go of what it holds.
	both_ways(handler, (address) <- (client : #Http) {
		raised = testing.raises(() {
			client.receive(http.request("GET", address), (response) {
				http.each_event(response, (event) { @if(event.data == "3", raise("enough"), ()) })
			})
		})
		testing.equal(raised, "enough")
		testing.equal(soon(left), "cleaned up")
	})
}

what_writes_a_body_can_fail = () {
	// The failure of the function that writes a body is the failure of the request.
	both_ways((request) { http.text(show(byte_count(request))) }, (address) {
		raised = testing.raises(() {
			http.post(address, http.parts((write) {
				write(part)
				raise("the source failed")
			}))
		})
		testing.equal(raised, "the source failed")
	})
}

// echo answers with a WebSocket that sends back what it receives.
echo = (_ : #Request) -> #Response { http.websocket((socket) { http.each_message(socket, socket.send) }) }

messages_go_both_ways = () {
	both_ways(echo, (address) {
		http.connect(address, (socket) {
			socket.send("héllo")
			testing.equal(socket.receive(), #Some("héllo"))
			socket.send(encoding.to_utf8("bytes"))
			testing.equal(socket.receive(), #Some(encoding.to_utf8("bytes")))
			socket.send("")
			testing.equal(socket.receive(), #Some(""))
			large = bytes.from_array(arrays.init(1000000, (n) { n % 251 }))
			socket.send(large)
			testing.check(socket.receive() == #Some(large), "The large message did not come back as it was sent.")
			(_, received) = tasks.both(
				() { arrays.each(arrays.range(0, 100), (n) { socket.send(show(n)) }) },
				() { arrays.init(100, (_) -> Option[http.Message] { socket.receive() }) },
			)
			testing.equal(received, arrays.init(100, (n) -> Option[http.Message] { #Some(show(n)) }))
		})
	})
}

a_closed_connection_ends_the_messages = () {
	left = queues.unbounded[String]()
	handler = (request : #Request) <- (clock : #Clock) -> #Response {
		http.path(request)
		|> ("/three") {
			http.websocket((socket) { arrays.each(arrays.range(0, 3), (n) { socket.send(show(n)) }) })
		}
		 & (_) {
			http.websocket((socket) {
				http.each_message(socket, socket.send)
				// A client that has gone does not cancel what is left to do.
				clock.sleep(20)
				left.offer("done")
			})
		 }
	}
	both_ways(handler, (address) {
		// The client closes.
		http.connect(address, (socket) {
			socket.close()
			socket.send("too late")
			testing.equal((socket.receive(), socket.receive()), (#None(), #None()))
		})
		testing.equal(soon(left), "done")
		// The client fails.
		raised = testing.raises(() { http.connect(address, (_) { raise("gave up") }) })
		testing.equal(raised, "gave up")
		testing.equal(soon(left), "done")
		// The server closes, and what it has sent still arrives.
		messages = http.connect(address <> "/three", (socket) {
			coroutines.collect((yield : (http.Message) -> ()) { http.each_message(socket, yield) })
		})
		testing.equal(messages, arrays.of("0", "1", "2"))
	})
}

a_connection_says_why_it_closes = () {
	heard = queues.unbounded[Option[(Int, String)]]()
	handler = (_ : #Request) -> #Response {
		http.websocket((socket) {
			socket.receive()
			|> (#Some("close")) { socket.close(status = 4001, reason = strings.repeat("é", 100)) }
			 & (#Some(_)) { () }
			 & (#None()) { heard.offer(socket.closed()) }
		})
	}
	both_ways(handler, (address) {
		reason_after = (message : String) {
			http.connect(address, (socket) {
				before = socket.closed()
				socket.send(message)
				(before, socket.receive(), socket.closed())
			})
		}
		// A reason has 123 bytes at most, and its last character is a whole one.
		testing.equal(reason_after("close"), (#None(), #None(), #Some((4001, strings.repeat("é", 61)))))
		testing.equal(reason_after("return"), (#None(), #None(), #Some((1000, ""))))
		http.connect(address, (socket) {
			socket.close(reason = "enough")
			// This side has closed it, and the other one only agrees.
			testing.check(not(socket.is_open()), "The socket is open after 'close'.")
		})
		testing.equal(soon(heard), #Some((1000, "enough")))
		http.connect(address, (socket) {
			testing.equal(
				testing.panics(() { socket.close(status = 1006) }),
				"http.close: a connection cannot be closed with the status 1006.",
			)
		})
		_ = soon(heard)
		()
	})
}

a_connection_has_a_protocol = () {
	handler = (request : #Request) -> #Response {
		known = http.header_values(request, "Sec-WebSocket-Protocol")
		protocol = @if(arrays.contains(known, "chat.v2"), "chat.v2", "")
		http.websocket((socket) { socket.send(strings.join(known, " ")) }, protocol = protocol)
	}
	both_ways(handler, (address) {
		greeted = (headers : Array[(String, String)]) {
			http.connect(address, (socket) { socket.receive() }, headers = headers)
		}
		testing.equal(greeted(arrays.of(("Sec-WebSocket-Protocol", "chat.v1, chat.v2"))), #Some("chat.v1 chat.v2"))
		testing.equal(
			greeted(arrays.of(("Sec-WebSocket-Protocol", "chat.v1"), ("Sec-WebSocket-Protocol", "chat.v3"))),
			#Some("chat.v1 chat.v3"),
		)
		testing.equal(greeted(arrays.of()), #Some(""))
	})
}

a_side_only_sends = () {
	left = queues.unbounded[String]()
	tick = (socket : http.#Socket, count : Int) <- (clock : #Clock) -> () {
		@if(socket.is_open(), {
			socket.send(show(count))
			clock.sleep(10)
			tick(socket, count + 1)
		}, ())
	}
	// It asks whether there is anybody left to send to.
	handler = (_ : #Request) -> #Response {
		http.websocket((socket) {
			tick(socket, 0)
			left.offer("done")
		})
	}
	both_ways(handler, (address) {
		http.connect(address, (socket) {
			testing.equal((socket.receive(), socket.receive()), (#Some("0"), #Some("1")))
			testing.check(socket.is_open(), "The socket is closed before 'close'.")
			socket.close()
			testing.check(not(socket.is_open()), "The socket is open after 'close'.")
		})
		testing.equal(soon(left), "done")
	})
}

a_server_waits_for_messages_and_for_news = () {
	left = queues.unbounded[String]()
	news = queues.unbounded[String]()
	handler = (_ : #Request) -> #Response {
		http.websocket((socket) {
			// Sends what others say until the client leaves, which ends the wait for more.
			tasks.race_first(arrays.of(
				() { http.each_message(socket, (_) { () }) },
				() { queues.each(news, socket.send) },
			))
			left.offer("done")
		})
	}
	both_ways(handler, (address) {
		news.offer("first")
		testing.equal(http.connect(address, (socket) { socket.receive() }), #Some("first"))
		testing.equal(soon(left), "done")
	})
}

a_wait_that_is_given_up_loses_no_message = () {
	handler = (_ : #Request) -> #Response {
		http.websocket((socket) {
			_ = socket.receive()
			socket.send("at last")
		})
	}
	both_ways(handler, (address) {
		http.connect(address, (socket) {
			testing.equal(tasks.timeout(time.milliseconds(50), socket.receive), #None())
			socket.send("go")
			testing.equal(socket.receive(), #Some("at last"))
		})
	})
}

a_message_that_is_given_up_leaves_the_connection = () {
	cancelled = queues.unbounded[()]()
	// The task that sends is cancelled in the middle of a message, for which the client has no room.
	handler = (_ : #Request) -> #Response {
		http.websocket((socket) <- (clock : #Clock) {
			scopes.run(() {
				sending = tasks.start(() {
					arrays.each(arrays.range(0, 3), (_) { socket.send("small") })
					socket.send(strings.repeat("x", 16000000))
				})
				clock.sleep(100)
				sending.cancel()
				cancelled.offer(())
				socket.send("after")
			})
		})
	}
	// receives_after reports whether "after" comes before the connection ends.
	receives_after = (socket : http.#Socket) -> Bool {
		socket.receive()
		|> (#Some("after")) { #True() }
		 & (#Some(_)) { receives_after(socket) }
		 & (#None()) { #False() }
	}
	both_ways(handler, (address) {
		http.connect(address, (socket) {
			soon(cancelled)
			testing.check(receives_after(socket), "The connection is lost.")
		})
	})
}

a_handler_refuses_a_connection = () {
	handler = (request : #Request) -> #Response {
		http.header(request, "Authorization")
		|> (#Some(name)) { http.websocket((socket) { socket.send("hello " <> name) }) }
		 & (#None()) { http.text("who are you?", status = 401) }
	}
	both_ways(handler, (address) {
		testing.raises(() { http.connect(address, (socket) { socket.receive() }) })
		|> (http.#Unreachable(url, ..)) { testing.equal(url, address) }
		 & (other : http.#InvalidUrl | http.#InvalidRequest) {
			testing.fail("Expected '#Unreachable', but got " <> show(other) <> ".")
		 }
		signed = arrays.of(("Authorization", "Ada"))
		testing.equal(http.connect(address, (socket) { socket.receive() }, headers = signed), #Some("hello Ada"))
		// A request that does not ask for a WebSocket is not given one.
		testing.equal(http.get(address, headers = signed).status, 426)
	})
}

an_address_without_a_server_is_unreachable = () {
	testing.real(() {
		http.live(() {
			testing.raises(() { http.get("http://127.0.0.1:1/") })
			|> (http.#Unreachable(url, ..)) { testing.equal(url, "http://127.0.0.1:1/") }
			 & (other : http.#InvalidUrl | http.#InvalidRequest) {
				testing.fail("Expected '#Unreachable', but got " <> show(other) <> ".")
			 }
			testing.each(arrays.of("", "/a", "not an address", "ftp://127.0.0.1/a"), (url) {
				testing.equal(testing.raises(() { http.get(url) }), http.#InvalidUrl(url = url))
			})
		})
	})
}

a_whole_body_has_a_limit = () {
	handler = (request : #Request) -> #Response {
		http.path(request)
		|> ("/parts") { http.text(show(byte_count(request))) }
		 & (_) { http.text(show(bytes.length(http.body_bytes(request)))) }
	}
	served(handler, (address) {
		body = (size : Int) { bytes.take(part, size) }
		testing.equal(http.post(address, body(1000)).body, "1000")
		testing.equal(http.post(address, body(1001)).status, 413)
		// A body that is taken in parts has no limit.
		testing.equal(http.post(address <> "/parts", body(1001)).body, "1001")
	}, body_size = 1000)
}

an_unknown_encoding_gives_bytes = () {
	handler = (request : #Request) -> #Response {
		media_type = "text/plain; charset=" <> options.default_value(http.query(request, "charset"), "")
		http.bytes(bytes.from_array(arrays.of(104, 233)), media_type = media_type)
	}
	served(handler, (address) {
		body = (charset : String) { http.get(address <> "/?charset=" <> charset).body }
		testing.equal((body("utf-8"), body("iso-8859-1")), ("h�", "hé"))
		testing.equal(body("klingon"), bytes.from_array(arrays.of(104, 233)))
	})
}

a_request_can_have_the_whole_address = () {
	served((request) { http.text(request.url <> " " <> http.path(request)) }, (address) {
		answer = (target : String) {
			host = strings.replace(address, "http://", "")
			request = "GET " <> target <> " HTTP/1.1\r\nHost: " <> host <> "\r\nConnection: close\r\n\r\n"
			arrays.last(strings.split(exchange(address, request), "\r\n\r\n"))
		}
		testing.equal(answer("/a?b"), #Some(address <> "/a?b /a"))
		testing.equal(answer(address <> "/a?b"), #Some(address <> "/a?b /a"))
	})
}

a_server_listens_until_it_is_cancelled = () {
	testing.real(() {
		said = queues.unbounded[String]()
		say = (message : String, .. = _ : Any) { said.offer(message) }
		(address, body) = tasks.race_first(arrays.of(
			() {
				server.listen((_ : #Request) { http.text("here") }, port = 0) <- (log.#Log(
					debug = say,
					info  = say,
					warn  = say,
					error = say,
				))
				("", "")
			},
			() {
				// It says where, and that is where it answers.
				address = strings.replace(soon(said), "Listening on ", "")
				(address, http.live(() { http.body_text(http.get(address)) }))
			},
		))
		testing.equal(body, "here")
		testing.check(strings.starts_with(address, "http://127.0.0.1:"), "The server listens at " <> address <> ".")
		testing.raises(() { http.live(() { http.get(address) }) })
		|> (_ : http.#Unreachable) { () }
		 & (other : http.#InvalidUrl | http.#InvalidRequest) {
			testing.fail("Expected '#Unreachable', but got " <> show(other) <> ".")
		 }
	})
}

a_server_does_not_wait_for_who_says_nothing = () {
	testing.each(arrays.of("", "PRI * HT"), (beginning) {
		testing.real(() {
			ended = tasks.timeout(time.seconds(20), () {
				server.serve((_) { http.text("") }, (address) {
					client = linger(address, beginning)
					// The server has seen the connection by the time that it answers another one.
					_ = http.live(() { http.get(address) })
					client
				})
			})
			ended |> (#Some(_)) { () } & (#None()) { testing.fail("The server does not end.") }
		})
	})
}

a_server_that_stops_answers_what_it_has_received = () {
	testing.each(arrays.of("http://", "h2c://"), (scheme) {
		testing.real(() {
			began = queues.unbounded[()]()
			// The handler is slow, and the server stops while it computes its answer.
			slow = (_ : #Request) -> #Response {
				began.offer(())
				time.sleep(time.milliseconds(300))
				http.text("answered")
			}
			scopes.run(() {
				answer = server.serve(slow, (address) {
					url = strings.replace(address, "http://", scheme)
					answer = tasks.start(() { http.live(() { http.get(url).body }) })
					_ = soon(began)
					answer
				})
				testing.equal(answer.join(), "answered")
			})
		})
	})
}

a_server_that_stops_does_not_wait_for_what_never_ends = () {
	// A stream of events that waits for ever does not keep the server from stopping. Its client sees that it was cut.
	testing.real(() {
		seen = queues.unbounded[String]()
		events = (_ : #Request) -> #Response {
			http.events((send) {
				send("first")
				time.sleep(time.hours(1))
			})
		}
		scopes.run(() {
			reading = server.serve(events, (address) {
				reading = tasks.start(() {
					catch(() {
						http.live(() <- (client : #Http) {
							client.receive(http.request("GET", address), (response) {
								http.each_event(response, (event) { seen.offer(event.data) })
							})
						})
					})
				})
				testing.equal(soon(seen), "first")
				reading
			}, grace = time.hours(1))
			ended = tasks.timeout(time.seconds(20), reading.join)
			testing.check(ended != #None(), "The stream did not end.")
		})
	})
}

a_server_that_stops_cancels_what_takes_longer_than_its_grace = () {
	testing.real(() {
		began = queues.unbounded[()]()
		left = queues.unbounded[String]()
		stuck = (_ : #Request) -> #Response {
			scopes.ensure(
				() {
					began.offer(())
					time.sleep(time.hours(1))
					http.empty()
				},
				() { left.offer("cleaned up") },
			)
		}
		scopes.run(() {
			answer = server.serve(stuck, (address) {
				answer = tasks.start(() { catch(() { http.live(() { http.get(address).status }) }) })
				_ = soon(began)
				answer
			}, grace = time.milliseconds(100))
			testing.equal(soon(left), "cleaned up")
			answer.join()
			|> (#Error(_ : http.HttpError)) { () }
			 & (#Ok(status)) { testing.fail("The request was answered with " <> show(status) <> ".") }
		})
	})
}

procedures_are_called_over_a_network = () {
	protocols.verify((handlers, body) {
		testing.real(() { server.serve(api.handler(handlers), (address) { http.live(() { body(api.client(address)) }) }) })
	})
}

a_client_keeps_no_cookies = () {
	handler = (request : #Request) -> #Response {
		http.with_header(http.text(show(http.header(request, "Cookie"))), "Set-Cookie", "id=1")
	}
	served(handler, (address) <- (client : #Http) {
		ask = () { http.body_text(client.send(http.request("GET", address))) }
		testing.equal((ask(), ask()), ("#None()", "#None()"))
	})
}

a_client_follows_redirects = () {
	handler = (request : #Request) -> #Response {
		http.path(request)
		|> ("/books/new") { http.redirect("../other/./title", status = 303) }
		 & ("/again") { http.redirect("/other/title", status = 307) }
		 & ("/other/title") {
			credentials = options.default_value(http.header(request, "Authorization"), "none")
			http.text(request.method <> ":" <> credentials <> ":" <> http.body_text(request))
		 }
		 & (_) { http.empty(404) }
	}
	served(handler, (address) {
		testing.each(arrays.of(address, with_http_2(address)), (base) {
			headers = arrays.of(("Authorization", "private"))
			testing.equal(http.post(base <> "/books/new", "Emma", headers = headers).body, "GET:none:")
			testing.equal(http.post(base <> "/again", "Emma", headers = headers).body, "POST:none:Emma")
		})
	})
}

a_client_checks_the_end_of_a_compressed_response = () {
	zipped = encoding.to_gzip("The title")
	handler = (request : #Request) -> #Response {
		data = @if(http.path(request) == "/short", bytes.take(zipped, bytes.length(zipped) - 1), zipped)
		http.with_header(http.bytes(data, media_type = "text/plain"), "Content-Encoding", "gzip")
	}
	served(handler, (address) {
		testing.equal(http.get(address).body, "The title")
		testing.raises(() { http.get(address <> "/short") })
		|> (http.#Unreachable(message = message, ..)) { testing.equal(message, "Invalid compressed content.") }
		 & (other) { testing.fail("Expected '#Unreachable', but got " <> show(other) <> ".") }
	})
}

an_idle_server_does_not_hold_back_the_clock = () <- (clock : #Clock) {
	testing.real(() {
		server.serve((_) { http.text(show(clock.now())) }, (address) {
			http.live(() {
				before = clock.now()
				testing.equal(http.get(address).body, show(before))
				clock.sleep(86400000)
				testing.equal(http.get(address).body, show(before + 86400000))
			})
		})
	})
}

a_client_whose_authority_holds_no_certificate_is_a_mistake = () {
	testing.real(() {
		testing.equal(
			testing.panics(() { http.live(() { http.get("https://127.0.0.1:1/") }, authority = "none") }),
			"http.live: 'authority' holds no certificate in PEM.",
		)
	})
}

a_body_that_arrives_is_taken_in_parts_once = () {
	served((_) { http.text("a") }, (address) <- (client : #Http) {
		message = testing.panics(() {
			client.receive(http.request("GET", address), (response) {
				http.each_chunk(response, (_) { () })
				http.each_chunk(response, (_) { () })
			})
		})
		testing.equal(message, "http.each_chunk: the body has been read in parts already.")
	})
}

a_body_is_gone_after_its_request_has_been_answered = () {
	testing.real(() {
		kept = queues.unbounded[#Request]()
		handler = (request : #Request) -> #Response {
			kept.offer(request)
			http.empty()
		}
		// The server has answered every request when it has stopped.
		_ = server.serve(handler, (address) { http.live(() { http.post(address, "a") }) })
		request = soon(kept)
		testing.equal(
			testing.panics(() { http.body_text(request) }),
			"http.arriving: the body is gone, because its connection has been closed.",
		)
	})
}

a_body_is_gone_when_receive_has_returned = () {
	// One body has arrived when its response has, and the other is still being written.
	handler = (request : #Request) -> #Response {
		@if(
			http.path(request) == "/whole",
			http.text("a"),
			http.stream((write) {
				write("a")
				time.sleep(time.seconds(60))
			}),
		)
	}
	gone = "http.arriving: the body is gone, because its connection has been closed."
	served(handler, (address) <- (client : #Http) {
		testing.each(arrays.of("/whole", "/parts"), (path) {
			kept = client.receive(http.request("GET", address <> path), (response) { response })
			testing.equal(testing.panics(() { http.body_text(kept) }), gone)
		})
		// A body that was taken whole stays.
		taken = client.receive(http.request("GET", address <> "/whole"), (response) {
			_ = http.body_text(response)
			response
		})
		testing.equal(http.body_text(taken), "a")
	})
}

a_server_with_a_setting_that_cannot_be_is_a_mistake = () {
	testing.real(() {
		idle = (_ : #Request) -> #Response { http.empty() }
		testing.equal(
			testing.panics(() { server.serve(idle, (_) { () }, concurrency = 0) }),
			"server.serve: 'concurrency' must be greater than 0.",
		)
		testing.equal(
			testing.panics(() { server.serve(idle, (_) { () }, connections = 0) }),
			"server.serve: 'connections' must be greater than 0.",
		)
		testing.equal(
			testing.panics(() { server.serve(idle, (_) { () }, quiet = time.milliseconds(0)) }),
			"server.serve: 'quiet' must be greater than 0.",
		)
		testing.equal(
			testing.panics(() { server.serve(idle, (_) { () }, grace = time.milliseconds(-1)) }),
			"server.serve: 'grace' must not be negative.",
		)
	})
}

a_server_that_cannot_listen_raises_why = () <- (_ : #Foreign) {
	(certificate, key) = make_certificate(#True())
	testing.real(() {
		idle = (_ : #Request) -> #Response { http.empty() }
		no_address = server.#ListenFailed(message = "'here' is not an IP address or 'localhost'.")
		testing.equal(testing.raises(() { server.serve(idle, (_) { () }, host = "here") }), no_address)
		testing.equal(testing.raises(() { server.listen(idle, 0, host = "here") }), no_address)
		unreadable = testing.raises(() { server.serve(idle, (_) { () }, certificate = "none", key = "none") })
		testing.contains(unreadable.message, "The certificate or its key cannot be read: ")
		unusable = testing.raises(() {
			server.serve(idle, (_) { () }, certificate = certificate, key = key)
		})
		testing.contains(unusable.message, "Cannot listen on '127.0.0.1:0': ")
		// An address that is not one of this computer.
		elsewhere = testing.raises(() { server.serve(idle, (_) { () }, host = "192.0.2.1") })
		testing.contains(elsewhere.message, "Cannot listen on '192.0.2.1:0': ")
		server.serve(idle, (address) {
			taken = options.or_panic(strings.parse_int(arrays.at(strings.split(address, ":"), 2)))
			failed = testing.raises(() { server.serve(idle, (_) { () }, port = taken) })
			testing.contains(failed.message, "Cannot listen on '127.0.0.1:" <> show(taken) <> "': ")
		})
	})
}

writing_after_a_response_has_ended_is_a_mistake = () {
	testing.real(() {
		written = queues.unbounded[(String | Bytes) -> ()]()
		handler = (_ : #Request) -> #Response { http.stream((write) { written.offer(write) }) }
		server.serve(handler, (address) {
			_ = http.live(() { http.get(address) })
			write = soon(written)
			testing.equal(testing.panics(() { write("late") }), "server.serve: the response has ended.")
		})
	})
}

a_client_verifies_the_certificate_of_a_server = () <- (_ : #Foreign) {
	(chain, key) = make_certificate(#False())
	(other, _) = make_certificate(#False())
	testing.real(() {
		server.serve((request) { http.text(http.path(request)) }, (address) {
			url = address <> "/private"
			answer = http.live(() { http.get(url) }, authority = chain)
			testing.equal(answer.body, "/private")
			testing.raises(() { http.live(() { http.get(url) }, authority = other) })
			|> (http.#Unreachable(..)) { () }
			 & (_) { testing.fail("Expected the client to reject an untrusted certificate.") }
		}, certificate = chain, key = key)
	})
}
