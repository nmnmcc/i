// SPDX-License-Identifier: GPL-3.0-or-later

feed = (_request : #Request) <- (clock : #Clock) -> #Response {
	http.events((send) {
		send("open")
		clock.sleep(60000)
	})
}

main = () {
	server.serve(feed, (address : String) {
		http.live(() <- (client : #Http) {
			_ = tasks.map(
				arrays.range(0, 1000),
				(_ : Int) -> Int {
					client.receive(http.request("GET", address <> "/feed"), (response) { response.status })
				},
				32,
			)
			()
		})
	})
}
