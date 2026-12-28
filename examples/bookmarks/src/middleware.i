// SPDX-License-Identifier: GPL-3.0-or-later

// What happens around every request is a function from a handler to a handler.

(
	logged,
)

// logged returns 'handler' with each request logged: its method, its path, and the status of the response.
logged = [N](handler : http.Handler[(..N)]) -> http.Handler[(..N, #Log)] {
	(request : #Request) <- (log : #Log) -> #Response {
		response = catch(() { handler(request) }) |> (#Ok(response)) { response } & (#Error(response)) { response }
		log.info("answered", method = request.method, path = http.path(request), status = response.status)
		response
	}
}
