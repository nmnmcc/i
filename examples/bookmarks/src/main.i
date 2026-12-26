// SPDX-License-Identifier: GPL-3.0-or-later

// Runs the service on a free port of this computer, visits it, and shows what the server logged. With the argument
// 'serve', it serves until it is interrupted, on port 8080 or the port that follows.

(
	(visit) = bookmarks/client,
	(endpoints) = bookmarks/contract,
	(identified, logged) = bookmarks/middleware,
	(handlers) = bookmarks/service,
	jose/jose,
	std/hashes,
)

password = "open sesame"

// The service, with its OpenAPI document at '/openapi.json'. It keeps the hash of the owner's password, and signs the
// tokens with a key of its own, so they are valid until it stops.
application = () {
	key = jose.secret(random.bytes(32))
	api.described("Bookmarks", "1.0", handlers(hashes.hash_password(password), key), endpoints)
	|> identified(key)
	|> logged
}

demonstrate = () {
	_ = states.run(maps.empty(), () {
		record = log.capture(() {
			server.serve(application(), (address : String) {
				http.online(() {
					visit(address, password)
					document = json.parse(http.body_text(http.get(address <> "/openapi.json")))
					paths = json.get(document, "paths")
						|> (#Some(found : #Map[String, json.Json])) { maps.keys(found) }
						 & (_) { arrays.of() }
					print("documented: " <> strings.join(paths, " "))
				})
			})
		})
		print("the server logged:")
		arrays.each(record.messages, ((_, text, .. = about)) { print("  " <> text <> " " <> show(about)) })
	})
	()
}

main = () <- (process : #Process) {
	arrays.get(process.arguments(), 0)
	|> (#Some("serve")) {
		port = arrays.get(process.arguments(), 1) |> options.bind(strings.parse_int) |> options.default_value(8080)
		_ = states.run(maps.empty(), () {
			server.listen(application(), port)
		})
		()
	}
	 & (_) { demonstrate() }
}
