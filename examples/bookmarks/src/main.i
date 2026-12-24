// SPDX-License-Identifier: GPL-3.0-or-later

// Runs the service on a free port of this computer, visits it, and shows what the server logged. With the argument
// 'serve', it serves until it is interrupted, on port 8080 or the port that follows.

(
	(visit) = bookmarks/client,
	(logged) = bookmarks/middleware,
	(Saved, routes) = bookmarks/service,
)

token = "open sesame"

// The service, with its OpenAPI document at '/openapi.json'.
application = () <- (saved : #State[Saved]) {
	logged(api.router(..routes(token), api.described("Bookmarks", "1.0", ..routes(token))))
}

demonstrate = () {
	_ = states.run(maps.empty(), () <- (saved : #State[Saved]) {
		record = log.capture(() {
			server.serve(application(), (address : String) {
				http.online(() {
					visit(address, token)
					document = json.parse(http.body_text(http.get(address <> "/openapi.json")))
					paths = json.get(document, "paths")
						|> (#Some(found : #Map[String, json.Json])) { maps.keys(found) }
						 & (_) { arrays.of() }
					print("documented: " <> strings.join(paths, " "))
				})
			})
		})
		print("the server logged:")
		arrays.each(record.messages, (message : (String, String)) { print("  " <> message.1) })
	})
	()
}

main = () {
	arrays.get(process.arguments(), 0)
	|> (#Some("serve")) {
		port = arrays.get(process.arguments(), 1) |> options.bind(strings.parse_int) |> options.default_value(8080)
		_ = states.run(maps.empty(), () <- (saved : #State[Saved]) {
			server.listen(application(), port)
		})
		()
	}
	 & (_) { demonstrate() }
}
