// SPDX-License-Identifier: GPL-3.0-or-later

// Answers the procedures of the contract. The bookmarks are in the service '#State', so a test or a different program
// chooses where they live. The owner signs in with a password, of which the service keeps only the hash, and gets a
// token; the procedures that change something ask for it.

(
	(#AlreadySaved, #Bookmark, #NotFound, #Unauthorized, #WrongPassword, add_bookmark, find_bookmark, list_bookmarks, remove_bookmark, sign_in) = bookmarks/contract,
	(is_owner, issued) = bookmarks/tokens,
	(#Key) = jose/jose,
	std/data/hashes,
)

(
	Saved,
	handlers,
)

Saved = #Map[Int, #Bookmark]

handlers = (password_hash : String, key : #Key) <- (saved : #State[Saved]) {
	// Refuses a caller who does not show the token of the owner.
	owner = () {
		rpc.token()
		|> (#Some(token) ? is_owner(key, token)) { () }
		 & (_) { raise(#Unauthorized()) }
	}
	arrays.of(
		rpc.handle(sign_in, (input) {
			@if(hashes.verify_password(input.password, password_hash), (), raise(#WrongPassword()))
			(token = issued(key))
		}),
		rpc.handle(list_bookmarks, (input) {
			all = maps.values(saved.get())
			input.tag
			|> (#Some(tag)) { arrays.filter(all, (each : #Bookmark) -> Bool { arrays.contains(each.tags, tag) }) }
			 & (#None()) { all }
		}),
		rpc.handle(find_bookmark, (input) {
			maps.get(saved.get(), input.id)
			|> (#Some(found)) { found }
			 & (#None()) { raise(#NotFound(id = input.id)) }
		}),
		rpc.handle_authenticated(add_bookmark, owner, (draft, _) {
			// Looking for the address and storing it are one step, so two requests cannot both save it.
			states.modify((before : Saved) -> (Saved, Option[#Bookmark]) {
				arrays.exists(maps.values(before), (each : #Bookmark) -> Bool { each.url == draft.url })
				|> (#True()) { (before, #None()) }
				 & (#False()) {
					number = maps.max(before) |> (#Some((greatest, _))) { greatest + 1 } & (#None()) { 1 }
					added = #Bookmark(id = number, url = draft.url, title = draft.title, tags = draft.tags)
					(maps.insert(before, number, added), #Some(added))
				 }
			})
			|> (#Some(added)) { added }
			 & (#None()) { raise(#AlreadySaved(url = draft.url)) }
		}),
		rpc.handle_authenticated(remove_bookmark, owner, (input, _) {
			found = states.modify((before : Saved) -> (Saved, Bool) {
				(maps.remove(before, input.id), maps.contains_key(before, input.id))
			})
			@if(found, (), raise(#NotFound(id = input.id)))
		}),
	)
}
