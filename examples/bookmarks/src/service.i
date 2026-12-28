// SPDX-License-Identifier: GPL-3.0-or-later

// Answers the procedures of the contract. The bookmarks are behind the service '#Bookmarks', so a test or a different
// program chooses where they live. The owner signs in with a password, of which the service keeps only the hash, and
// gets a token; the procedures that change something ask for it.

(
	(
		#NotFound,
		#Unauthorized,
		#WrongPassword,
		add_bookmark,
		find_bookmark,
		list_bookmarks,
		remove_bookmark,
		sign_in,
	) = bookmarks/contract,
	(#Bookmarks) = bookmarks/store,
	bookmarks/tokens,
	(#Key) = jose/jose,
)

(
	handlers,
)

// handlers returns what answers each procedure. 'password_hash' is what 'hashes.hash_password' made of the password of
// the owner, and 'key' signs the tokens.
handlers = (password_hash : String, key : #Key) <- (
	bookmarks : #Bookmarks,
) -> Array[rpc.#Handler[(rpc.#Caller, #Clock)]] {
	// Refuses a caller who does not show the token of the owner.
	require_owner = () {
		rpc.token()
		|> (#Some(token) ? tokens.is_owner(key, token)) { () }
		 & (_) { raise(#Unauthorized()) }
	}
	arrays.of(
		rpc.handle(sign_in, (input) {
			@if(hashes.verify_password(input.password, password_hash), (), raise(#WrongPassword()))
			(token = tokens.issue(key))
		}),
		rpc.handle(list_bookmarks, (input) {
			all = bookmarks.all()
			input.tag
			|> (#Some(tag)) { arrays.filter(all, (bookmark) { arrays.contains(bookmark.tags, tag) }) }
			 & (#None()) { all }
		}),
		rpc.handle(find_bookmark, (input) {
			bookmarks.find(input.id)
			|> (#Some(bookmark)) { bookmark }
			 & (#None()) { raise(#NotFound(id = input.id)) }
		}),
		rpc.handle_authenticated(add_bookmark, require_owner, (draft, _) { bookmarks.add(..draft) }),
		rpc.handle_authenticated(remove_bookmark, require_owner, (input, _) {
			@if(bookmarks.remove(input.id), (), raise(#NotFound(id = input.id)))
		}),
	)
}
