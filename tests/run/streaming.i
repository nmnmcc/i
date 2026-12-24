// SPDX-License-Identifier: GPL-3.0-or-later

// Bodies in parts, in memory and over the loopback interface: events as they are written, large uploads and downloads,
// clients that leave, and functions that fail while they write. Ports differ from run to run, so no address is printed.

(
	(#Event, #Request, #Response, Handler) = std/http,
	(#Queue) = std/queues,
)

part = bytes.of_array(arrays.init(65536, (n : Int) -> Int { n % 251 }))

depth = (n : Int) -> Int { n |> (0) { 0 } & (_) { 1 + depth(n - 1) } }

ticking = (send : (String) -> (), number : Int) <- (clock : #Clock) -> () {
	send(show(number))
	clock.sleep(5)
	ticking(send, number + 1)
}

// The number of bytes of a body, without keeping them.
counted = (message : #Request | #Response) -> Int {
	(_, total) = states.run(0, () <- (count : #State[Int]) {
		http.each_chunk(message, (chunk : Bytes) {
			_ = count.update((before : Int) -> Int { before + bytes.length(chunk) })
			()
		})
	})
	total
}

// 'seen' holds what the client says that it has received, and 'left' the streams that the server has let go of.
service = (seen : #Queue[Int], left : #Queue[Int]) {
	(message : #Request) <- (clock : #Clock) -> #Response {
		http.segments(message)
		|> arrays.get(0)
		|> (#Some("events")) {
			http.events((send) {
				send("first")
				// The second event is written when the first has arrived, so nothing is kept back.
				_ = seen.take()
				send(http.event("second\nof two lines", name = "note", id = "2"))
			})
		}
		 & (#Some("upload")) { http.text(show(counted(message))) }
		 & (#Some("whole")) { http.text(show(bytes.length(http.body_bytes(message)))) }
		 & (#Some("echo")) { http.stream((write) { http.each_chunk(message, write) }, "text/plain") }
		 & (#Some("download")) {
			number = http.query(message, "parts") |> options.bind(strings.parse_int) |> options.default_value(1)
			http.stream((write) { arrays.each(arrays.range(0, number), (_ : Int) { write(part) }) })
		 }
		 & (#Some("forever")) {
			http.events((send) {
				ensure(() { ticking(send, 0) }, () { left.offer(1) })
			})
		 }
		 & (#Some("deep")) { http.stream((write) { write(show(depth(100000))) }, "text/plain") }
		 & (_) { http.text("", status = 404) }
	}
}

// What a client sees is the same with a network and without one.
exercise = (base : String, seen : #Queue[Int], left : #Queue[Int]) <- (client : #Http) {
	get = (path : String) -> #Request { http.request("GET", base <> path) }
	http.receive(get("/events"), (response : #Response) {
		print(show(http.header(response, "Content-Type")))
		http.each_event(response, (found : #Event) {
			print(show(found))
			seen.offer(1)
		})
	})
	upload = http.parts((write) { arrays.each(arrays.range(0, 100), (_ : Int) { write(part) }) })
	print(http.body_text(http.post(base <> "/upload", upload)))
	lines = http.parts((write) {
		write("one\r\ntw")
		write("o\n\nlas")
		write(encoding.to_utf8("t"))
	})
	http.receive(http.request("POST", base <> "/echo", lines), (response : #Response) {
		http.each_line(response, (line : String) { print(show(line)) })
	})
	print(show(http.receive(get("/download?parts=100"), counted)))
	print(show(bytes.length(http.body_bytes(http.send(get("/download?parts=3"))))))
	print(http.body_text(http.post(base <> "/upload", http.parts((write) { write(show(depth(100000))) }))))
	print(http.body_text(http.send(get("/deep"))))
	// A client that has what it wants leaves, and the server lets go of what it holds.
	print(show(catch(() {
		http.receive(get("/forever"), (response : #Response) {
			http.each_event(response, (found : #Event) { @if(found.data == "3", raise("left at 3"), ()) })
		})
	})))
	print(show(tasks.timeout(time.seconds(30), () { left.take() })))
	// The failure of the function that writes a body is the failure of the request.
	print(show(catch(() {
		_ = http.post(base <> "/upload", http.parts((write) {
			write(part)
			raise("the source failed")
		}))
		"sent"
	})))
}

main = () {
	seen = queues.unbounded[Int]()
	left = queues.unbounded[Int]()
	handler = service(seen, left)
	print("-- in memory")
	http.fixed(handler, () { exercise("http://library", seen, left) })
	print("-- over the network")
	server.serve(
		handler,
		(address : String) {
			http.online(() {
				exercise(address, seen, left)
				// A body that is asked for whole has a limit. One that is taken in parts has none.
				large = bytes.of_array(arrays.repeat(0, 2000))
				print(show(http.post(address <> "/whole", large).status))
				print(http.body_text(http.post(address <> "/whole", bytes.take(large, 1000))))
				print(http.body_text(http.post(address <> "/upload", large)))
			})
		},
		limit = 1000,
	)
}
