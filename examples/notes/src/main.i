// SPDX-License-Identifier: GPL-3.0-or-later

// Offers the same notes over several protocols, visits each of them, and shows that a caller sees no difference. With the
// argument 'serve', it serves all of them until it is interrupted, on port 8080 or the port that follows, and with
// 'stdio' it answers JSON-RPC on standard input, as the program that starts it asks.

(
	(visit) = notes/client,
	(endpoints) = notes/contract,
	(handlers, in_memory) = notes/service,
)

// Each protocol is a function from the handlers to a server, and the path of a request says which one it is for.
application = () {
	rest = api.described("Notes", "1.0", handlers(), endpoints)
	calls = json_rpc.handler(json_rpc.described("Notes", "1.0", handlers()))
	(request : #Request) {
		http.path(request)
		|> ("/rpc") { calls(request) }
		 & ("/socket") { json_rpc.websocket(handlers()) }
		 & (_) { rest(request) }
	}
}

// Visits the notes on each way that there is. A protocol gives the client an '#Remote', and that is all.
demonstrate = () {
	show_visit = (name : String, lines : Array[String]) {
		print(name)
		arrays.each(lines, (line : String) { print("  " <> line) })
	}
	served = (body : (String) <- (#Http, #Fail[http.HttpError | RpcError]) -> Array[String]) -> Array[String] {
		in_memory(() { server.serve(application(), (address : String) { http.online(() { body(address) }) }) })
	}
	show_visit("in one program", in_memory(() { visit() <- (rpc.local(handlers())) }))
	show_visit("HTTP", served((address) { visit() <- (api.client(address, endpoints)) }))
	show_visit("JSON-RPC over HTTP", served((address) { visit() <- (json_rpc.client(address <> "/rpc")) }))
	show_visit("JSON-RPC over a WebSocket", served((address) {
		http.connect(address <> "/socket", (socket) { json_rpc.connect(json_rpc.over(socket), visit) })
	}))
}

main = () <- (process : #Process) {
	arguments = process.arguments()
	arrays.get(arguments, 0)
	|> (#Some("serve")) {
		port = arrays.get(arguments, 1) |> options.bind(strings.parse_int) |> options.default_value(8080)
		in_memory(() { server.listen(application(), port) })
	}
	 & (#Some("stdio")) { in_memory(() { json_rpc.stdio(json_rpc.described("Notes", "1.0", handlers())) }) }
	 & (_) { demonstrate() }
}
