// SPDX-License-Identifier: GPL-3.0-or-later

// WebSockets, in memory and over the loopback interface: both directions at once, large messages, closing from either
// side, a side that only sends, waits that are given up, and requests that are refused. Ports differ from run to run, so no address is printed.

(
	(#Request, #Response) = std/http,
	(#Queue) = std/queues,
)

// 'left' holds what the server says when a connection is over, and 'news' what it passes on.
service = (left : #Queue[String], news : #Queue[String]) {
	(message : #Request) -> #Response {
		http.segments(message)
		|> arrays.get(0)
		|> (#Some("echo")) {
			http.websocket((socket) {
				http.each_message(socket, socket.send)
				// A client that has gone does not cancel what is left to do.
				time.sleep(time.milliseconds(50))
				left.offer("an echo ended")
			})
		}
		 & (#Some("count")) {
			http.websocket((socket) { arrays.each(arrays.range(1, 4), (n : Int) { socket.send(show(n)) }) })
		 }
		 & (#Some("later")) {
			http.websocket((socket) {
				_ = socket.receive()
				socket.send("at last")
			})
		 }
		 & (#Some("tick")) {
			http.websocket((socket) {
				tick(socket, 0)
				left.offer("the ticks ended")
			})
		 }
		 & (#Some("feed")) {
			http.websocket((socket) {
				// Sends what others say until the client leaves, which ends the wait for more.
				tasks.race(arrays.of(
					() { http.each_message(socket, (_ : http.Message) { () }) },
					() { queues.each(news, (item : String) { socket.send(item) }) },
				))
				left.offer("the feed ended")
			})
		 }
		 & (#Some("private")) {
			http.header(message, "Authorization")
			|> (#Some(name)) { http.websocket((socket) { socket.send("hello " <> name) }) }
			 & (#None()) { http.text("who are you?", status = 401) }
		 }
		 & (_) { http.text("", status = 404) }
	}
}

// Only sends, so it asks whether there is anybody left to send to.
tick = (socket : http.#Socket, count : Int) {
	@if(socket.is_open(), {
		socket.send(show(count))
		time.sleep(time.milliseconds(10))
		tick(socket, count + 1)
	}, ())
}

shown = (message : Option[http.Message]) { print(show(message)) }

exercise = (base : String, left : #Queue[String], news : #Queue[String]) <- (client : #Http) {
	http.connect(base <> "/echo", (socket) {
		socket.send("hello")
		shown(socket.receive())
		socket.send(encoding.to_utf8("bytes"))
		shown(socket.receive())
		large = bytes.of_array(arrays.init(1000000, (n : Int) -> Int { n % 251 }))
		socket.send(large)
		print(show(socket.receive() == #Some(large)))
		(_, received) = tasks.both(
			() { arrays.each(arrays.range(0, 100), (n : Int) { socket.send(show(n)) }) },
			() { arrays.map(arrays.range(0, 100), (_ : Int) -> Option[http.Message] { socket.receive() }) },
		)
		wanted = arrays.map(arrays.range(0, 100), (n : Int) -> Option[http.Message] { #Some(show(n)) })
		print(show(received == wanted))
		socket.close()
		socket.send("too late")
		shown(socket.receive())
		shown(socket.receive())
	})
	print(show(tasks.timeout(time.seconds(30), left.take)))
	http.connect(base <> "/tick", (socket) {
		shown(socket.receive())
		shown(socket.receive())
		print(show(socket.is_open()))
		socket.close()
		print(show(socket.is_open()))
	})
	print(show(tasks.timeout(time.seconds(30), left.take)))
	news.offer("first")
	http.connect(base <> "/feed", (socket) { shown(socket.receive()) })
	print(show(tasks.timeout(time.seconds(30), left.take)))
	http.connect(base <> "/count", (socket) { http.each_message(socket, (message : http.Message) { print(show(message)) }) })
	http.connect(base <> "/later", (socket) {
		// A wait that is given up loses nothing.
		print(show(tasks.timeout(time.milliseconds(100), socket.receive)))
		socket.send("go")
		shown(socket.receive())
	})
	refused = catch(() { http.connect(base <> "/private", (socket) { shown(socket.receive()) }) })
	print(refused |> (#Ok(_)) { "connected" } & (#Error(_)) { "refused" })
	http.connect(base <> "/private", (socket) { shown(socket.receive()) }, arrays.of(("Authorization", "Ada")))
	// The connection of a client that fails closes, and the server sees that.
	print(show(catch(() { http.connect(base <> "/echo", (_ : http.#Socket) { raise("gave up") }) })))
	print(show(tasks.timeout(time.seconds(30), left.take)))
	// A request that does not ask for a WebSocket is not given one.
	print(show(http.send(http.request("GET", base <> "/count")).status))
}

main = () {
	left = queues.unbounded[String]()
	news = queues.unbounded[String]()
	handler = service(left, news)
	print("-- in memory")
	http.fixed(handler, () { exercise("http://library", left, news) })
	print("-- over the network")
	server.serve(handler, (address : String) { http.online(() { exercise(address, left, news) }) })
}
