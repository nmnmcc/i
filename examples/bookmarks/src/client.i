// SPDX-License-Identifier: GPL-3.0-or-later

// Uses the service at an address through the contract. Calls have the types of the endpoints, and an error of an
// endpoint arrives as the value that the server raised.

(
	(#Bookmark, add, find, list, remove) = bookmarks/contract,
)

(
	visit,
)

line = (saved : #Bookmark) -> String {
	show(saved.id) <> "  " <> saved.title <> "  " <> saved.url <> "  [" <> strings.join(saved.tags, ", ") <> "]"
}

// Prints what a call returns, or the error that it raises.
shown = [A, E, N](what : String, attempt : () <- (..N, #Fail[E]) -> A, result : (A) -> String) {
	catch(attempt)
	|> (#Ok(value)) { print(what <> ": " <> result(value)) }
	 & (#Error(error)) { print(what <> ": " <> show(error)) }
}

// An '#Http' that sends the token with every request.
signed = (token : String) <- (client : #Http) -> #Http {
	#Http(send = (message : #Request) {
		client.send(http.with_header(message, "Authorization", "Bearer " <> token))
	})
}

visit = (base : String, token : String) <- (client : #Http) {
	manual = (url = "https://example.com/manual", title = "The manual", tags = arrays.of("docs"))
	paper = (url = "https://example.com/paper", title = "The paper", tags = arrays.of("docs", "research"))

	shown("add without a token", () { api.call(add, base, (), manual) }, line)

	owner = signed(token)
	shown("add", () { api.call(add, base, (), manual) <- (owner) }, line)
	shown("add", () { api.call(add, base, (), paper) <- (owner) }, line)
	shown("add again", () { api.call(add, base, (), manual) <- (owner) }, line)

	all = (found : Array[#Bookmark]) -> String { strings.join(arrays.map(found, line), "; ") }
	shown("tagged research", () { api.call(list, base, (tag = #Some("research")), ()) }, all)
	shown("find 2", () { api.call(find, base, (id = 2), ()) }, line)
	shown("find 7", () { api.call(find, base, (id = 7), ()) }, line)
	shown("remove 1", () { api.call(remove, base, (id = 1), ()) <- (owner) }, (_ : ()) { "done" })
	shown("list", () { api.call(list, base, (tag = #None()), ()) }, all)

	// A request that the contract does not accept is answered with the reasons.
	bad = http.post(base <> "/bookmarks", "{\"url\": \"ftp://example.com\", \"title\": \"\"}")
	print("bad request: " <> show(bad.status) <> " " <> http.body_text(bad))
}
