// SPDX-License-Identifier: GPL-3.0-or-later

// Runs the service on a free port of this computer, visits it, and shows what the server logged. With the argument
// 'serve', it serves until it is interrupted, on port 8080 or the port that follows.

(
	bookmarks/client,
	bookmarks/contract,
	bookmarks/middleware,
	bookmarks/service,
	bookmarks/store,
	jose/jose,
)

password = "open sesame"

// The service, with its OpenAPI document at '/openapi.json'. It keeps the hash of the owner's password, and signs the
// tokens with a key of its own, so they are valid until it stops.
application = () {
	key = jose.secret_key(random.bytes(32))
	handlers = service.handlers(hashes.hash_password(password), key)
	api.described("Bookmarks", "1.0", handlers, contract.endpoints) |> middleware.logged
}

demonstrate = () {
	store.memory(() {
		captured = log.capture(() {
			server.serve(application(), (address : String) {
				http.live(() {
					client.visit(address, password)
					document = json.parse(http.body_text(http.get(address <> "/openapi.json")))
					paths = json.get(document, "paths")
						|> (#Some(paths : #Map[String, json.Json])) { maps.keys(paths) }
						 & (_) { arrays.of() }
					print("documented: " <> strings.join(paths, " "))
				})
			})
		})
		print("the server logged:")
		arrays.each(captured.messages, ((_, text, .. = about)) { print("  " <> text <> " " <> show(about)) })
	})
}

main = () <- (process : #Process) {
	arrays.get(process.arguments(), 0)
	|> (#Some("serve")) {
		port = arrays.get(process.arguments(), 1) |> options.flat_map(strings.parse_int) |> options.default_value(8080)
		store.memory(() { server.listen(application(), port) })
	}
	 & (_) { demonstrate() }
}
