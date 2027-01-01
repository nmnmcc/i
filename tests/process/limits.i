// SPDX-License-Identifier: GPL-3.0-or-later

(
	(#Queue) = std/concurrency/queues,
	(#State) = std/concurrency/states,
	(HttpError) = std/http,
)

// The state holds how many requests are being answered, and the most that were at once.
counted = (_request : #Request) <- (answering : #State[(Int, Int)]) -> #Response {
	_ = answering.update((seen : (Int, Int)) -> (Int, Int) { (seen.0 + 1, math.max(seen.1, seen.0 + 1)) })
	time.sleep(time.milliseconds(100))
	_ = answering.update((seen : (Int, Int)) -> (Int, Int) { (seen.0 - 1, seen.1) })
	http.text("")
}

// '/feed' stays open until something is put in 'release'.
held = (release : #Queue[()]) {
	(request : #Request) -> #Response {
		http.path(request)
		|> ("/feed") {
			http.events((send) {
				send("open")
				_ = release.take()
				()
			})
		}
		 & ("/socket") { http.websocket((socket) { socket.send("in") }) }
		 & (_) { http.text("plain") }
	}
}

// Whether something worked.
worked = [N](action : () <- (..N, #Fail[HttpError]) -> Int) -> String {
	catch(action) |> (#Ok(status)) { show(status) } & (#Error(_)) { "refused" }
}

// Calls 'meanwhile' while a feed is open, and then closes every feed, also that of a client that has left.
during = [N](address : String, release : #Queue[()], meanwhile : () <- (..N) -> ()) <- (client : #Http) {
	client.receive(http.request("GET", address <> "/feed"), (response) {
		http.each_event(response, (_event) {
			meanwhile()
			release.close()
		})
	})
}

main = () {
	(_, most) = states.run((0, 0), () {
		server.serve(
			counted,
			(address : String) {
				http.live(() {
					_ = tasks.map(arrays.range(0, 6), (_ : Int) -> Int { http.get(address).status }, 6)
					()
				})
			},
			concurrency = 2,
		)
	})
	print("at once: " <> show(most.1))
	release = queues.unbounded[()]()
	server.serve(
		held(release),
		(address : String) {
			http.live(() {
				during(address, release, () {
					print("plain: " <> worked(() { http.get(address).status }))
					print("second feed: " <> worked(() <- (client : #Http) {
						client.receive(http.request("GET", address <> "/feed"), (response) { response.status })
					}))
					print("socket: " <> worked(() {
						http.connect(address <> "/socket", (_socket) { 101 })
					}))
				})
			})
		},
		concurrency = 1,
	)
	last = queues.unbounded[()]()
	server.serve(
		held(last),
		(address : String) {
			http.live(() {
				during(address, last, () {
					print("second connection: " <> worked(() { http.get(address).status }))
				})
			})
		},
		connections = 1,
	)
}
