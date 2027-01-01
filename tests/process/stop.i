// SPDX-License-Identifier: GPL-3.0-or-later

(
	std/concurrency/queues,
)

handle = (_request : #Request) -> #Response {
	http.websocket((socket) { ensure(() { http.each_message(socket, socket.send) }, () { print("released") }) })
}

main = () {
	started = queues.unbounded[String]()
	connected = queues.unbounded[Int]()
	_ = tasks.both(
		() {
			server.serve(handle, (address : String) {
				started.offer(address)
				// Stops once the socket of the client is open, however slow the computer is.
				_ = connected.take()
				()
			})
			print("stopped")
		},
		() {
			address = started.take() |> (#Some(found)) { found } & (#None()) { "" }
			http.live(() {
				// Says nothing more after the echo, and stays connected until the server has gone.
				http.connect(address, (socket) {
					socket.send("here")
					_ = socket.receive()
					connected.offer(1)
					print(show(socket.receive()))
					print(show(socket.is_open()))
				})
			})
		},
	)
	()
}
