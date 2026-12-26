// SPDX-License-Identifier: GPL-3.0-or-later

// Answers the procedures of the contract. The bookmarks are in the service '#State', so a test or a different program
// chooses where they live, and who calls is in the service '#Visitor'. The owner signs in with a password, of which
// the service keeps only the hash.

(
	(#AlreadySaved, #Bookmark, #NotFound, #Unauthorized, #WrongPassword, add_bookmark, find_bookmark, list_bookmarks, remove_bookmark, sign_in) = bookmarks/contract,
	(issued) = bookmarks/tokens,
	(#Key) = jose/jose,
	std/hashes,
)

(
	#Visitor(..),
	Saved,
	handlers,
)

// Who sends a request. Only the owner can change something.
#Visitor = (is_owner = Bool)

Saved = #Map[Int, #Bookmark]

check_owner = () <- (visitor : #Visitor) { @if(visitor.is_owner, (), raise(#Unauthorized())) }

handlers = (password_hash : String, key : #Key) <- (saved : #State[Saved]) {
	arrays.of(
		rpc.handle(sign_in, (given) {
			@if(hashes.verify_password(given.password, password_hash), (), raise(#WrongPassword()))
			(token = issued(key))
		}),
		rpc.handle(list_bookmarks, (given) {
			all = maps.values(saved.get())
			given.tag
			|> (#Some(tag)) { arrays.filter(all, (each : #Bookmark) -> Bool { arrays.contains(each.tags, tag) }) }
			 & (#None()) { all }
		}),
		rpc.handle(find_bookmark, (given) {
			maps.get(saved.get(), given.id)
			|> (#Some(found)) { found }
			 & (#None()) { raise(#NotFound(id = given.id)) }
		}),
		rpc.handle(add_bookmark, (draft) {
			check_owner()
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
		rpc.handle(remove_bookmark, (given) {
			check_owner()
			found = states.modify((before : Saved) -> (Saved, Bool) {
				(maps.remove(before, given.id), maps.contains_key(before, given.id))
			})
			@if(found, (), raise(#NotFound(id = given.id)))
		}),
	)
}
