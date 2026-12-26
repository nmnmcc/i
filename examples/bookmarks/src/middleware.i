// SPDX-License-Identifier: GPL-3.0-or-later

// What happens around every request is a function from a handler to a handler.

(
	(#Visitor) = bookmarks/service,
)

(
	logged,
	identified,
)

// Logs the method, the path, and the status of each request.
logged = [N](handler : http.Handler[(..N)]) -> http.Handler[(..N, #Log)] {
	(request : #Request) <- (log : #Log) -> #Response {
		response = catch(() { handler(request) }) |> (#Ok(found)) { found } & (#Error(found)) { found }
		log.info("answered", method = request.method, path = http.path(request), status = response.status)
		response
	}
}

// Provides who sends a request: the owner is who knows the token.
identified = [N](handler : http.Handler[(..N, #Visitor)], token : String) -> http.Handler[(..N)] {
	(request : #Request) -> #Response {
		handler(request) <- (#Visitor(is_owner = http.header(request, "Authorization") == #Some("Bearer " <> token)))
	}
}
