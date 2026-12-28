// SPDX-License-Identifier: GPL-3.0-or-later

// Offers the same notes over several protocols, visits each of them, and shows that a caller sees no difference. With
// the argument 'serve', it serves all of them until it is interrupted, on port 8080 or the port that follows. With
// 'stdio' it answers JSON-RPC on standard input, as the program that starts it asks, and with 'mcp' the Model Context
// Protocol. With 'proto' it prints the definitions for programs that call it with gRPC.

(
	notes/client,
	notes/contract,
	notes/service,
	notes/store,
	mcp_client = std/rpc/mcp/client,
)

// Each protocol is a function from the handlers to a server, and the path of a request says which one it is for.
application = () {
	rest = api.described("Notes", "1.0", service.handlers(), contract.endpoints)
	calls = json_rpc.handler(json_rpc.described("Notes", "1.0", service.handlers()))
	graph = graphql.handler(service.handlers(), service.links())
	tools = mcp.handler(mcp_server())
	remote_calls = grpc.handler(grpc_service(), grpc.reflection(grpc_service()))
	sockets = json_rpc.websocket(service.handlers())
	(request : #Request) {
		http.path(request)
		|> (_ ? grpc.is_call(request)) { remote_calls(request) }
		 & ("/rpc") { calls(request) }
		 & ("/socket") { sockets(request) }
		 & ("/graphql") { graph(request) }
		 & ("/mcp") { tools(request) }
		 & (_) { rest(request) }
	}
}

// The notes as a service of gRPC.
grpc_service = () { grpc.service(contract.service_name, service.handlers()) }

// The notes for programs with a language model: the procedures are tools, and a note is also a resource.
mcp_server = () { mcp.server("Notes", "1.0", service.handlers(), contract.features) }

// Visits the notes on each way that there is. A protocol gives the client an '#Remote', and that is all.
demonstrate = () {
	show_visit = (name : String, lines : Array[String]) {
		print(name)
		arrays.each(lines, (line : String) { print("  " <> line) })
	}
	served = (body : (String) <- (#Http, #Fail[http.HttpError | RpcError]) -> Array[String]) -> Array[String] {
		store.memory(() {
			server.serve(application(), (address : String) { http.live(() { body(address) }) })
		})
	}
	show_visit("in one program", store.memory(() { client.visit() <- (rpc.local(service.handlers())) }))
	show_visit("HTTP", served((address) { client.visit() <- (api.client(address, contract.endpoints)) }))
	show_visit("JSON-RPC over HTTP", served((address) { client.visit() <- (json_rpc.client(address <> "/rpc")) }))
	show_visit("JSON-RPC over a WebSocket", served((address) {
		http.connect(address <> "/socket", (socket) { json_rpc.connect(json_rpc.over(socket), client.visit) })
	}))
	show_visit("GraphQL", served((address) { client.visit() <- (graphql.client(address <> "/graphql")) }))
	show_visit("GraphQL over a WebSocket", served((address) { graphql.connect(address <> "/graphql", client.visit) }))
	show_visit("gRPC", served((address) { client.visit() <- (grpc.client(address, contract.service_name)) }))
	show_visit("Model Context Protocol", served((address) {
		connection = mcp_client.connect(address <> "/mcp", "visitor", "1.0")
		client.visit() <- (mcp_client.remote(connection, contract.features))
	}))
}

main = () <- (process : #Process) {
	arguments = process.arguments()
	arrays.get(arguments, 0)
	|> (#Some("serve")) {
		port = arrays.get(arguments, 1) |> options.flat_map(strings.parse_int) |> options.default_value(8080)
		store.memory(() { server.listen(application(), port) })
	}
	 & (#Some("stdio")) {
		store.memory(() { json_rpc.stdio(json_rpc.described("Notes", "1.0", service.handlers())) })
	 }
	 & (#Some("proto")) { store.memory(() { print(grpc.document(grpc_service())) }) }
	 & (#Some("mcp")) { store.memory(() { mcp.stdio(mcp_server()) }) }
	 & (_) { demonstrate() }
}
