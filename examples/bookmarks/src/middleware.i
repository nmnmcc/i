// SPDX-License-Identifier: GPL-3.0-or-later

// What happens around every request is a function from a handler to a handler.

(
	(#Visitor) = bookmarks/service,
	(is_owner) = bookmarks/tokens,
	(#Key) = jose/jose,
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

// Provides who sends a request: the owner is who has a token that the server has signed.
identified = [N](handler : http.Handler[(..N, #Visitor)], key : #Key) -> http.Handler[(..N, #Clock)] {
	(request : #Request) -> #Response {
		token = http.header(request, "Authorization")
			|> (#Some(value) ? strings.starts_with(value, "Bearer ")) { strings.skip(value, 7) }
			 & (_) { "" }
		handler(request) <- (#Visitor(is_owner = is_owner(key, token)))
	}
}
