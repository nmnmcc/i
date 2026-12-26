// SPDX-License-Identifier: GPL-3.0-or-later

// Uses the service at an address through the contract. Calls have the types of the procedures, and an error arrives as
// the value that the server raised.

(
	(#Bookmark, add_bookmark, endpoints, find_bookmark, list_bookmarks, remove_bookmark, sign_in) = bookmarks/contract,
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
	http.map_request(client, (message : #Request) { http.with_header(message, "Authorization", "Bearer " <> token) })
}

visit = (base : String, password : String) {
	manual = (url = "https://example.com/manual", title = "The manual", tags = arrays.of("docs"))
	paper = (url = "https://example.com/paper", title = "The paper", tags = arrays.of("docs", "research"))

	stranger = api.client(base, endpoints)
	shown("sign in with a guess", () { rpc.call(sign_in, (password = "guess")) <- (stranger) }, (_) { "signed in" })
	session = rpc.call(sign_in, (password = password)) <- (stranger)
	owner = api.client(base, endpoints) <- (signed(session.token))

	shown("add without a token", () { rpc.call(add_bookmark, manual) <- (stranger) }, line)
	shown("add", () { rpc.call(add_bookmark, manual) <- (owner) }, line)
	shown("add", () { rpc.call(add_bookmark, paper) <- (owner) }, line)
	shown("add again", () { rpc.call(add_bookmark, manual) <- (owner) }, line)

	all = (found : Array[#Bookmark]) -> String { strings.join(arrays.map(found, line), "; ") }
	shown("tagged research", () { rpc.call(list_bookmarks, (tag = #Some("research"))) <- (stranger) }, all)
	shown("find 2", () { rpc.call(find_bookmark, (id = 2)) <- (stranger) }, line)
	shown("find 7", () { rpc.call(find_bookmark, (id = 7)) <- (stranger) }, line)
	shown("remove 1", () { rpc.call(remove_bookmark, (id = 1)) <- (owner) }, (_ : ()) { "done" })
	shown("list", () { rpc.call(list_bookmarks, (tag = #None())) <- (stranger) }, all)

	// A request that the contract does not accept is answered with the reasons.
	content = arrays.of(("Content-Type", "application/json"))
	bad = http.post(base <> "/bookmarks", "{\"url\": \"ftp://example.com\", \"title\": \"\"}", content)
	print("bad request: " <> show(bad.status) <> " " <> http.body_text(bad))
}
