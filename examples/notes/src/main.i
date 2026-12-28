// SPDX-License-Identifier: GPL-3.0-or-later

// Offers the same notes over several protocols, visits each of them, and shows that a caller sees no difference. With the
// argument 'serve', it serves all of them until it is interrupted, on port 8080 or the port that follows. With 'stdio' it
// answers JSON-RPC on standard input, as the program that starts it asks, and with 'mcp' the Model Context Protocol. With
// 'proto' it prints the definitions for programs that call it with gRPC.

(
	(visit) = notes/client,
	(endpoints, features, service_name) = notes/contract,
	(handlers, in_memory, links) = notes/service,
	mcp_client = std/rpc/mcp/client,
)

// Each protocol is a function from the handlers to a server, and the path of a request says which one it is for.
application = () {
	rest = api.described("Notes", "1.0", handlers(), endpoints)
	calls = json_rpc.handler(json_rpc.described("Notes", "1.0", handlers()))
	graph = graphql.handler(handlers(), links())
	tools = mcp.handler(model_context())
	remote_calls = grpc.handler(library(), grpc.reflection(library()))
	sockets = json_rpc.websocket(handlers())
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
library = () { grpc.service(service_name, handlers()) }

// The notes for programs with a language model: the procedures are tools, and a note is also a resource.
model_context = () { mcp.server("Notes", "1.0", handlers(), features) }

// Visits the notes on each way that there is. A protocol gives the client an '#Remote', and that is all.
demonstrate = () {
	show_visit = (name : String, lines : Array[String]) {
		print(name)
		arrays.each(lines, (line : String) { print("  " <> line) })
	}
	served = (body : (String) <- (#Http, #Fail[http.HttpError | RpcError]) -> Array[String]) -> Array[String] {
		in_memory(() { server.serve(application(), (address : String) { http.live(() { body(address) }) }) })
	}
	show_visit("in one program", in_memory(() { visit() <- (rpc.local(handlers())) }))
	show_visit("HTTP", served((address) { visit() <- (api.client(address, endpoints)) }))
	show_visit("JSON-RPC over HTTP", served((address) { visit() <- (json_rpc.client(address <> "/rpc")) }))
	show_visit("JSON-RPC over a WebSocket", served((address) {
		http.connect(address <> "/socket", (socket) { json_rpc.connect(json_rpc.over(socket), visit) })
	}))
	show_visit("GraphQL", served((address) { visit() <- (graphql.client(address <> "/graphql")) }))
	show_visit("GraphQL over a WebSocket", served((address) { graphql.connect(address <> "/graphql", visit) }))
	show_visit("gRPC", served((address) { visit() <- (grpc.client(address, service_name)) }))
	show_visit("Model Context Protocol", served((address) {
		connection = mcp_client.connect(address <> "/mcp", "visitor", "1.0")
		visit() <- (mcp_client.remote(connection, features))
	}))
}

main = () <- (process : #Process) {
	arguments = process.arguments()
	arrays.get(arguments, 0)
	|> (#Some("serve")) {
		port = arrays.get(arguments, 1) |> options.flat_map(strings.parse_int) |> options.default_value(8080)
		in_memory(() { server.listen(application(), port) })
	}
	 & (#Some("stdio")) { in_memory(() { json_rpc.stdio(json_rpc.described("Notes", "1.0", handlers())) }) }
	 & (#Some("proto")) { in_memory(() { print(grpc.document(library())) }) }
	 & (#Some("mcp")) { in_memory(() { mcp.stdio(model_context()) }) }
	 & (_) { demonstrate() }
}
