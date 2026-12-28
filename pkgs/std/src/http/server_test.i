// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What a client sees is the same in memory, where the clock of the test decides the time, and over the network with both
// versions of HTTP.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	(#Queue) = std/concurrency/queues,
	std/concurrency/scopes,
	std/concurrency/tasks,
	(if, not, show) = std/core,
	bytes = (Bytes) = std/data/bytes,
	std/data/encoding,
	std/data/strings,
	(catch, raise) = std/failures,
	(#Network) = std/host,
	(#Http, #Request, #Response, #Socket) = std/http,
	std/http/server,
	(csharp) = std/languages,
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
)

--- csharp pure
using System;
using System.IO;
using System.Net.Sockets;
using System.Text;
using System.Threading.Tasks;

// Connects, says the beginning of something, and stays.
public static object Linger(string address, string beginning, [Need] Network network)
{
    var target = new Uri(address);
    var client = new TcpClient(target.Host, target.Port);
    client.GetStream().Write(Encoding.ASCII.GetBytes(beginning));
    return client;
}

// Sends a text as it is and returns the answer, which the server ends.
public static async Task<string> Exchange(string address, string request, [Need] Network network)
{
    var target = new Uri(address);
    using var client = new TcpClient();
    await client.ConnectAsync(target.Host, target.Port);
    using var stream = client.GetStream();
    await stream.WriteAsync(Encoding.ASCII.GetBytes(request));
    return await new StreamReader(stream).ReadToEndAsync();
}

--- i
// Runs 'body' with the address of 'handler', in memory and over the network with HTTP/1.1 and with HTTP/2.
both_ways = [E](
	handler : http.Handler[(#Clock)],
	body    : (String) <- (#Clock, #Http, #Fail[E], testing.#Test) -> (),
) -> () {
	testing.step("in memory", () { http.fixed(handler, () { body("http://server") }) })
	testing.step("over the network", () { served(handler, body) })
	testing.step("over the network with HTTP/2", () { served(handler, (address) { body(with_http_2(address)) }) })
}

with_http_2 = (address : String) -> String { strings.replace(address, "http://", "h2c://") }

served = [E](
	handler : http.Handler[(#Clock)],
	body    : (String) <- (#Clock, #Http, #Network, #Fail[E], testing.#Test) -> (),
	limit   : Int = 30000000,
) -> () {
	testing.real(() { server.serve(handler, (address : String) { http.live(() { body(address) }) }, limit = limit) })
}

// Waits for a value that arrives for certain.
soon = [A](queue : #Queue[A]) -> A {
	tasks.timeout(time.seconds(30), queue.take)
	|> (#Some(#Some(value))) { value }
	 & (_) { testing.fail("Nothing has arrived.") }
}

a_request_reaches_the_handler = () {
	handler = (message : #Request) -> #Response {
		http.text(show((
			message.method,
			http.path(message),
			http.queries(message, "q"),
			http.header(message, "x-name"),
			http.header(message, "Content-Type"),
			http.body_text(message),
			// A body that was taken whole is kept, so it can be taken again.
			bytes.length(http.body_bytes(message)),
		)))
	}
	both_ways(handler, (address) <- (client : #Http) {
		found = (message : #Request) { http.body_text(client.send(message)) }
		plain = http.request("GET", address)
		testing.equal(found(plain), show(("GET", "/", arrays.of(), #None(), #None(), "", 0)))
		headers = arrays.of(("X-Name", "é"), ("Content-Type", "text/x"))
		put = http.request("PUT", address <> "/a%20b?q=a+b%26&q=c", body = "é", headers = headers)
		testing.equal(found(put), show(("PUT", "/a%20b", arrays.of("a b&", "c"), #Some("é"), #Some("text/x"), "é", 2)))
	})
}

a_response_reaches_the_client = () {
	handler = (message : #Request) -> #Response {
		http.path(message)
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
		testing.equal((head.status, head.body, http.is_success(head)), (200, "", #True()))
	})
}

part = bytes.from_array(arrays.init(65536, (n : Int) -> Int { n % 251 }))

bytes_are_not_changed = () {
	handler = (message : #Request) -> #Response {
		reversed = bytes.from_array(arrays.reverse(bytes.to_array(http.body_bytes(message))))
		http.bytes(reversed, media_type = options.default_value(http.header(message, "X-Kind"), "image/png"))
	}
	both_ways(handler, (address) {
		small = http.post(address, bytes.from_array(arrays.of(0, 1, 255, 128)))
		testing.equal(small.body, bytes.from_array(arrays.of(128, 255, 1, 0)))
		large = bytes.from_array(arrays.init(1000000, (n : Int) -> Int { n % 251 }))
		twice = http.post(address, http.body_bytes(http.post(address, large)))
		testing.equal(twice.body == large, #True())
		// A client gives a text where the content type says so.
		text = http.post(address, "ab", headers = arrays.of(("X-Kind", "application/x+json")))
		testing.equal(text.body, "ba")
	})
}

depth = (n : Int) -> Int { n == 0 |> (#True()) { 0 } & (#False()) { 1 + depth(n - 1) } }

a_handler_can_call_deeply = () {
	handler = (message : #Request) -> #Response {
		http.path(message)
		|> ("/parts") { http.stream((write) { write(show(depth(100000))) }, "text/plain") }
		 & (_) { http.text(show(depth(100000))) }
	}
	both_ways(handler, (address) {
		testing.equal(http.get(address).body, "100000")
		testing.equal(http.get(address <> "/parts").body, "100000")
	})
}

// Each waits until all of them have arrived.
requests_are_answered_at_the_same_time = () {
	arrived = queues.unbounded[Int]()
	together = queues.unbounded[Int]()
	handler = (_ : #Request) -> #Response {
		arrived.offer(1)
		http.text(show(together.take()))
	}
	both_ways(handler, (address) {
		(answers, _) = tasks.both(
			() { tasks.map(arrays.range(0, 100), (_ : Int) { http.body_text(http.get(address)) }, concurrency = 100) },
			() {
				arrays.each(arrays.range(0, 100), (_ : Int) {
					_ = arrived.take()
					()
				})
				arrays.each(arrays.range(0, 100), (n : Int) { together.offer(n) })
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
		testing.equal((won, soon(left)), (5, "cleaned up"))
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
		found = client.receive(http.request("GET", address), (response) {
			testing.equal(http.header(response, "Content-Type"), #Some("text/event-stream"))
			coroutines.collect((yield : (http.#Event) -> ()) {
				http.each_event(response, (event) {
					yield(event)
					seen.offer(event.data)
				})
			})
		})
		testing.equal(found, arrays.of(http.event("first"), http.event("second\nof two lines", name = "note", id = "2")))
		testing.equal(soon(seen), "second\nof two lines")
	})
}

// The handler waits for the client to see that the stream is alive, so the test does not depend on how fast it runs.
a_quiet_stream_shows_that_it_is_alive = () {
	seen = queues.unbounded[()]()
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
					arrays.filter(lines, (line) { not(line == "" || line == ":") }),
					arrays.of("data: first", "data: second"),
				)
			})
		}, quiet = time.milliseconds(50))
	})
}

// The number of bytes of a body, without keeping them.
counted = (message : #Request | #Response) -> Int {
	arrays.sum(coroutines.collect((yield : (Int) -> ()) {
		http.each_chunk(message, (chunk) { yield(bytes.length(chunk)) })
	}))
}

bodies_are_sent_in_parts = () {
	handler = (message : #Request) -> #Response {
		http.path(message)
		|> ("/count") { http.text(show(counted(message))) }
		 & ("/echo") { http.stream((write) { http.each_chunk(message, write) }, "text/plain") }
		 & (_) { http.stream((write) { arrays.each(arrays.range(0, 100), (_ : Int) { write(part) }) }) }
	}
	both_ways(handler, (address) <- (client : #Http) {
		sent = http.parts((write) { arrays.each(arrays.range(0, 100), (_ : Int) { write(part) }) })
		testing.equal(http.post(address <> "/count", sent).body, "6553600")
		testing.equal(client.receive(http.request("GET", address), counted), 6553600)
		testing.equal(bytes.length(http.body_bytes(http.get(address))), 6553600)
		lines = http.parts((write) {
			write("one\r\ntw")
			write("o\n\nlas")
			write(encoding.to_utf8("t"))
		})
		found = client.receive(http.request("POST", address <> "/echo", body = lines), (response) {
			coroutines.collect((yield : (String) -> ()) { http.each_line(response, yield) })
		})
		testing.equal(found, arrays.of("one", "two", "", "last"))
	})
}

// What a client receives after the body, or what goes wrong.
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
	both_ways((message) { http.text(http.body_text(message)) }, (address) {
		sent = http.parts((write) {
			write("all")
			arrays.of(("x-count", "1"))
		})
		testing.equal(testing.panics(() { http.post(address, sent) }), "http: a request cannot have trailers.")
	})
}

// Each side waits for the other before it sends the next part.
both_sides_send_at_the_same_time = () {
	handler = (message : #Request) -> #Response { http.stream((write) { http.each_line(message, (line) { write(strings.to_upper(line) <> "\n") }) }) }
	served(handler, (address) <- (client : #Http) {
		answers = queues.unbounded[String]()
		sent = http.parts((write) {
			write("one\n")
			testing.equal(soon(answers), "ONE")
			write("two\n")
			testing.equal(soon(answers), "TWO")
		})
		client.receive(http.request("POST", with_http_2(address), body = sent), (response) { http.each_line(response, answers.offer) })
	})
}

ticking = (send : (String) -> (), number : Int) <- (clock : #Clock) -> () {
	send(show(number))
	clock.sleep(5)
	ticking(send, number + 1)
}

// A client that has what it wants leaves, and the server lets go of what it holds.
a_client_leaves_a_response_that_does_not_end = () {
	left = queues.unbounded[String]()
	handler = (_ : #Request) -> #Response {
		http.events((send) { scopes.ensure(() { ticking(send, 0) }, () { left.offer("cleaned up") }) })
	}
	both_ways(handler, (address) <- (client : #Http) {
		raised = testing.raises(() {
			client.receive(http.request("GET", address), (response) {
				http.each_event(response, (event) {
					event.data == "3" |> (#True()) { raise("enough") } & (#False()) { () }
				})
			})
		})
		testing.equal((raised, soon(left)), ("enough", "cleaned up"))
	})
}

// The failure of the function that writes a body is the failure of the request.
what_writes_a_body_can_fail = () {
	both_ways((message) { http.text(show(counted(message))) }, (address) {
		raised = testing.raises(() {
			http.post(address, http.parts((write) {
				write(part)
				raise("the source failed")
			}))
		})
		testing.equal(raised, "the source failed")
	})
}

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
			large = bytes.from_array(arrays.init(1000000, (n : Int) -> Int { n % 251 }))
			socket.send(large)
			testing.equal(socket.receive() == #Some(large), #True())
			(_, received) = tasks.both(
				() { arrays.each(arrays.range(0, 100), (n : Int) { socket.send(show(n)) }) },
				() { arrays.init(100, (_ : Int) -> Option[http.Message] { socket.receive() }) },
			)
			testing.equal(received, arrays.init(100, (n : Int) -> Option[http.Message] { #Some(show(n)) }))
		})
	})
}

a_closed_connection_ends_the_messages = () {
	left = queues.unbounded[String]()
	handler = (message : #Request) <- (clock : #Clock) -> #Response {
		http.path(message)
		|> ("/three") {
			http.websocket((socket) { arrays.each(arrays.range(0, 3), (n : Int) { socket.send(show(n)) }) })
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
		raised = testing.raises(() { http.connect(address, (_ : #Socket) { raise("gave up") }) })
		testing.equal((raised, soon(left)), ("gave up", "done"))
		// The server closes, and what it has sent still arrives.
		found = http.connect(address <> "/three", (socket) {
			coroutines.collect((yield : (http.Message) -> ()) { http.each_message(socket, yield) })
		})
		testing.equal(found, arrays.of("0", "1", "2"))
	})
}

a_connection_says_why_it_closes = () {
	heard = queues.unbounded[Option[(Int, String)]]()
	handler = (_ : #Request) -> #Response {
		http.websocket((socket) {
			socket.receive()
			|> (#Some("close")) { socket.close(4001, strings.repeat("é", 100)) }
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
			testing.equal(socket.is_open(), #False())
		})
		testing.equal(soon(heard), #Some((1000, "enough")))
		http.connect(address, (socket) {
			testing.equal(testing.panics(() { socket.close(1006) }), "http: a connection cannot be closed with the status 1006.")
		})
		_ = soon(heard)
		()
	})
}

a_connection_has_a_protocol = () {
	handler = (message : #Request) -> #Response {
		known = http.header_values(message, "Sec-WebSocket-Protocol")
		http.websocket((socket) { socket.send(strings.join(known, " ")) }, protocol = @if(arrays.contains(known, "chat.v2"), "chat.v2", ""))
	}
	both_ways(handler, (address) {
		greeted = (headers : Array[(String, String)]) { http.connect(address, (socket) { socket.receive() }, headers = headers) }
		testing.equal(greeted(arrays.of(("Sec-WebSocket-Protocol", "chat.v1, chat.v2"))), #Some("chat.v1 chat.v2"))
		testing.equal(greeted(arrays.of(("Sec-WebSocket-Protocol", "chat.v1"), ("Sec-WebSocket-Protocol", "chat.v3"))), #Some("chat.v1 chat.v3"))
		testing.equal(greeted(arrays.of()), #Some(""))
	})
}

// It asks whether there is anybody left to send to.
a_side_only_sends = () {
	left = queues.unbounded[String]()
	tick = (socket : #Socket, count : Int) <- (clock : #Clock) -> () {
		socket.is_open() |> (#False()) { () } & (#True()) {
			socket.send(show(count))
			clock.sleep(10)
			tick(socket, count + 1)
		}
	}
	handler = (_ : #Request) -> #Response {
		http.websocket((socket) {
			tick(socket, 0)
			left.offer("done")
		})
	}
	both_ways(handler, (address) {
		http.connect(address, (socket) {
			testing.equal((socket.receive(), socket.receive()), (#Some("0"), #Some("1")))
			testing.equal(socket.is_open(), #True())
			socket.close()
			testing.equal(socket.is_open(), #False())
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
				() { http.each_message(socket, (_ : http.Message) { () }) },
				() { queues.each(news, (item : String) { socket.send(item) }) },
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

// The task that sends is cancelled in the middle of a message, for which the client has no room.
a_message_that_is_given_up_leaves_the_connection = () {
	cancelled = queues.unbounded[()]()
	handler = (_ : #Request) -> #Response {
		http.websocket((socket) <- (clock : #Clock) {
			scopes.run(() {
				sending = tasks.start(() {
					arrays.each(arrays.range(0, 3), (_ : Int) { socket.send("small") })
					socket.send(strings.repeat("x", 16000000))
				})
				clock.sleep(100)
				sending.cancel()
				cancelled.offer(())
				socket.send("after")
			})
		})
	}
	until_after = (socket : #Socket) -> Bool {
		socket.receive() |> (#Some("after")) { #True() } & (#Some(_)) { until_after(socket) } & (#None()) { #False() }
	}
	both_ways(handler, (address) {
		http.connect(address, (socket) {
			soon(cancelled)
			testing.check(until_after(socket), "The connection is lost.")
		})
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

a_handler_refuses_a_connection = () {
	handler = (message : #Request) -> #Response {
		http.header(message, "Authorization")
		|> (#Some(names)) { http.websocket((socket) { socket.send("hello " <> names) }) }
		 & (#None()) { http.text("who are you?", status = 401) }
	}
	both_ways(handler, (address) {
		raised = testing.raises(() { http.connect(address, (socket) { socket.receive() }) })
		testing.equal(raised |> (http.#Unreachable(url, ..)) { url } & (_) { "" }, address)
		signed = arrays.of(("Authorization", "Ada"))
		testing.equal(http.connect(address, (socket) { socket.receive() }, headers = signed), #Some("hello Ada"))
		// A request that does not ask for a WebSocket is not given one.
		testing.equal(http.get(address, headers = signed).status, 426)
	})
}

an_address_without_a_server_is_unreachable = () {
	testing.real(() {
		http.live(() {
			refused = testing.raises(() { http.get("http://127.0.0.1:1/") })
			testing.equal(refused |> (http.#Unreachable(url, ..)) { url } & (_) { "" }, "http://127.0.0.1:1/")
			testing.each(arrays.of("", "/a", "not an address", "ftp://127.0.0.1/a"), (url : String) {
				testing.equal(testing.raises(() { http.get(url) }), http.#InvalidUrl(url = url))
			})
		})
	})
}

// One that is taken in parts has none.
a_whole_body_has_a_limit = () {
	handler = (message : #Request) -> #Response {
		http.path(message)
		|> ("/parts") { http.text(show(counted(message))) }
		 & (_) { http.text(show(bytes.length(http.body_bytes(message)))) }
	}
	served(handler, (address) {
		body = (size : Int) { bytes.take(part, size) }
		testing.equal(http.post(address, body(1000)).body, "1000")
		testing.equal(http.post(address, body(1001)).status, 413)
		testing.equal(http.post(address <> "/parts", body(1001)).body, "1001")
	}, limit = 1000)
}

an_unknown_encoding_gives_bytes = () {
	handler = (message : #Request) -> #Response {
		media_type = "text/plain; charset=" <> options.default_value(http.query(message, "charset"), "")
		http.bytes(bytes.from_array(arrays.of(104, 233)), media_type = media_type)
	}
	served(handler, (address) {
		body = (charset : String) { http.get(address <> "/?charset=" <> charset).body }
		testing.equal((body("utf-8"), body("iso-8859-1")), ("h�", "hé"))
		testing.equal(body("klingon"), bytes.from_array(arrays.of(104, 233)))
	})
}

a_request_can_have_the_whole_address = () {
	served((message) { http.text(message.url <> " " <> http.path(message)) }, (address) {
		answer = (target : String) {
			host = strings.replace(address, "http://", "")
			found = exchange(address, "GET " <> target <> " HTTP/1.1\r\nHost: " <> host <> "\r\nConnection: close\r\n\r\n")
			arrays.last(strings.split(found, "\r\n\r\n"))
		}
		testing.equal(answer("/a?b"), #Some(address <> "/a?b /a"))
		testing.equal(answer(address <> "/a?b"), #Some(address <> "/a?b /a"))
	})
}

// It says where, and that is where it answers.
a_server_listens_until_it_is_cancelled = () {
	testing.real(() {
		said = queues.unbounded[String]()
		say = (message : String, .. = _ : Any) { said.offer(message) }
		listened = tasks.race_first(arrays.of(
			() {
				server.listen((_ : #Request) { http.text("here") }, 0) <- (log.#Log(debug = say, info = say, warn = say, error = say))
				""
			},
			() {
				address = strings.replace(soon(said), "Listening on ", "")
				http.live(() { testing.equal(http.get(address).body, "here") })
				address
			},
		))
		testing.check(strings.starts_with(listened, "http://127.0.0.1:"), listened)
		testing.equal(testing.raises(() { http.live(() { http.get(listened) }) }) |> (_ : http.#Unreachable) { "gone" } & (_) { "" }, "gone")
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

// The handler is slow, and the server stops while it computes its answer.
a_server_that_stops_answers_what_it_has_received = () {
	testing.each(arrays.of((address : String) -> String { address }, with_http_2), (version) {
		testing.real(() {
			began = queues.unbounded[()]()
			slow = (_ : #Request) -> #Response {
				began.offer(())
				time.sleep(time.milliseconds(300))
				http.text("answered")
			}
			scopes.run(() {
				answer = server.serve(slow, (address) {
					answer = tasks.start(() { http.live(() { http.get(version(address)).body }) })
					_ = soon(began)
					answer
				})
				testing.equal(answer.join(), "answered")
			})
		})
	})
}

// A stream of events that waits for ever does not keep the server from stopping. Its client sees that it was cut.
a_server_that_stops_does_not_wait_for_what_never_ends = () {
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
			testing.check(answer.join() |> (#Error(_)) { #True() } & (#Ok(_)) { #False() }, "The request was answered.")
		})
	})
}

procedures_are_called_over_a_network = () {
	protocols.verify((handlers, body) {
		testing.real(() { server.serve(api.handler(handlers), (address) { http.live(() { body(api.client(address)) }) }) })
	})
}

a_client_keeps_no_cookies = () {
	handler = (message : #Request) -> #Response {
		http.with_header(http.text(show(http.header(message, "Cookie"))), "Set-Cookie", "id=1")
	}
	served(handler, (address) <- (client : #Http) {
		ask = () { http.body_text(client.send(http.request("GET", address))) }
		testing.equal((ask(), ask()), ("#None()", "#None()"))
	})
}
