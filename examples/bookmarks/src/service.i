// SPDX-License-Identifier: GPL-3.0-or-later

// Answers the endpoints of the contract. The bookmarks are in the service '#State', so a test or a different program
// chooses where they live.

(
	(#AlreadySaved, #Bookmark, #NotFound, #Unauthorized, add, find, list, remove) = bookmarks/contract,
)

(
	Saved,
	routes,
	authorized,
)

Saved = #Map[Int, #Bookmark]

// Whether a request carries the token that changes are allowed with.
authorized = (request : #Request, token : String) -> Bool {
	http.header(request, "Authorization")
	|> (#Some(given)) { given == "Bearer " <> token }
	 & (#None()) { #False() }
}

routes = (token : String) <- (saved : #State[Saved]) {
	arrays.of(
		api.handle(list, (query, _) {
			all = maps.values(saved.get())
			query.tag
			|> (#Some(tag)) { arrays.filter(all, (each : #Bookmark) -> Bool { arrays.contains(each.tags, tag) }) }
			 & (#None()) { all }
		}),
		api.handle(find, (query, _) {
			maps.get(saved.get(), query.id)
			|> (#Some(found)) { found }
			 & (#None()) { raise(#NotFound(id = query.id)) }
		}),
		api.handle(add, (_, draft) <- (request : #Request) {
			@if(authorized(request, token), (), raise(#Unauthorized()))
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
		api.handle(remove, (query, _) <- (request : #Request) {
			@if(authorized(request, token), (), raise(#Unauthorized()))
			found = states.modify((before : Saved) -> (Saved, Bool) {
				(maps.remove(before, query.id), maps.contains_key(before, query.id))
			})
			@if(found, (), raise(#NotFound(id = query.id)))
		}),
	)
}
