// SPDX-License-Identifier: GPL-3.0-or-later

// Uses the service at an address through the contract. Calls have the types of the procedures, and an error arrives as
// the value that the server raised.

(
	(#Bookmark, add_bookmark, find_bookmark, list_bookmarks, remove_bookmark, sign_in) = bookmarks/contract,
)

(
	visit,
)

describe_bookmark = (bookmark : #Bookmark) -> String {
	id = show(bookmark.id)
	id <> "  " <> bookmark.title <> "  " <> bookmark.url <> "  [" <> strings.join(bookmark.tags, ", ") <> "]"
}

describe_bookmarks = (bookmarks : Array[#Bookmark]) -> String {
	strings.join(arrays.map(bookmarks, describe_bookmark), "; ")
}

// Prints what a call returns, or the error that it raises.
print_result = [A, E, N](what : String, attempt : () <- (..N, #Fail[E]) -> A, describe : (A) -> String) {
	catch(attempt)
	|> (#Ok(value)) { print(what <> ": " <> describe(value)) }
	 & (#Error(error)) { print(what <> ": " <> show(error)) }
}

// visit signs in to the service at 'address', calls every procedure, and prints what each call returns.
visit = (address : String, password : String) <- (client : #Http) -> () {
	manual = (url = "https://example.com/manual", title = "The manual", tags = arrays.of("docs"))
	paper = (url = "https://example.com/paper", title = "The paper", tags = arrays.of("docs", "research"))

	stranger = api.client(address, contract.endpoints)
	guess = () { rpc.call(sign_in, (password = "guess")) <- (stranger) }
	print_result("sign in with a guess", guess, (_) { "signed in" })
	session = rpc.call(sign_in, (password = password)) <- (stranger)
	owner = api.client(address, contract.endpoints) <- (http.authorized(client, session.token))

	print_result("add without a token", () { rpc.call(add_bookmark, manual) <- (stranger) }, describe_bookmark)
	print_result("add", () { rpc.call(add_bookmark, manual) <- (owner) }, describe_bookmark)
	print_result("add", () { rpc.call(add_bookmark, paper) <- (owner) }, describe_bookmark)
	print_result("add again", () { rpc.call(add_bookmark, manual) <- (owner) }, describe_bookmark)

	research = () { rpc.call(list_bookmarks, (tag = #Some("research"))) <- (stranger) }
	print_result("tagged research", research, describe_bookmarks)
	print_result("find 2", () { rpc.call(find_bookmark, (id = 2)) <- (stranger) }, describe_bookmark)
	print_result("find 7", () { rpc.call(find_bookmark, (id = 7)) <- (stranger) }, describe_bookmark)
	print_result("remove 1", () { rpc.call(remove_bookmark, (id = 1)) <- (owner) }, (_ : ()) { "done" })
	print_result("list", () { rpc.call(list_bookmarks, (tag = #None())) <- (stranger) }, describe_bookmarks)

	// A request that the contract does not accept is answered with the reasons.
	headers = arrays.of(("Content-Type", "application/json"))
	response = http.post(address <> "/bookmarks", "{\"url\": \"ftp://example.com\", \"title\": \"\"}", headers)
	print("bad request: " <> show(response.status) <> " " <> http.body_text(response))
}
