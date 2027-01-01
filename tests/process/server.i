// SPDX-License-Identifier: GPL-3.0-or-later

handle = (request : #Request) -> #Response {
	http.path(request)
	|> ("/panic") { ensure(() { panic("boom") }, () { print("released") }) }
	 & ("/header") { #Response(status = 200, headers = arrays.of(("X-Name", "a\nSet-Cookie: stolen")), body = "") }
	 & ("/half") {
		http.stream((write) {
			write("half of it")
			panic("no more")
		})
	 }
	 & ("/socket") { http.websocket((_socket) { panic("no talk") }) }
	 & (_) { http.text("fine") }
}

main = () {
	server.serve(handle, (address : String) {
		http.live(() {
			print(show(http.get(address <> "/panic").status))
			print(show(http.get(address <> "/header").status))
			// What is on its way cannot become a 500, so the client learns that the response is not complete.
			print(show(catch(() { http.get(address <> "/half").status }) |> (#Ok(_)) { #True() } & (#Error(_)) { #False() }))
			http.connect(address <> "/socket", (socket) { print(show(socket.receive())) })
			print(http.body_text(http.get(address)))
		})
	})
}
