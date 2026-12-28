// SPDX-License-Identifier: GPL-3.0-or-later

// Where the bookmarks are kept: the service '#Bookmarks', and one that keeps them in memory.

(
	(#AlreadySaved, #Bookmark) = bookmarks/contract,
)

(
	#Bookmarks(..),
	memory,
)

// #Bookmarks is where the bookmarks are.
#Bookmarks = (
	// add saves a bookmark with the next number, and returns it. It raises '#AlreadySaved' if the address is saved
	// already, so no address is saved twice.
	add = (url : String, title : String, tags : Array[String]) <- (#Fail[#AlreadySaved]) -> #Bookmark,
	// all returns every bookmark, in the order of their numbers.
	all = () -> Array[#Bookmark],
	// find returns the bookmark with the number, if there is one.
	find = (id : Int) -> Option[#Bookmark],
	// remove removes the bookmark with the number, and reports whether there was one.
	remove = (id : Int) -> Bool,
)

// Saved is the bookmarks by their numbers.
Saved = #Map[Int, #Bookmark]

// memory runs 'body' with bookmarks that are gone when it ends.
memory = [A, N](body : () <- (..N, #Bookmarks) -> A) -> A {
	empty : Saved = maps.empty()
	states.cell(empty, (read : () -> Saved, write : (Saved) -> (), change : ((Saved) -> Saved) -> Saved) -> A {
		// The cell as a state, so that 'states.modify' can answer from a change.
		saved = #State(get = read, put = write, update = change)
		body() <- (#Bookmarks(
			add = (url : String, title : String, tags : Array[String]) {
				// Looking for the address and keeping it are one step, so two requests cannot both save it.
				added = states.modify((before : Saved) -> (Saved, Option[#Bookmark]) {
					arrays.exists(maps.values(before), (bookmark : #Bookmark) -> Bool { bookmark.url == url })
					|> (#True()) { (before, #None()) }
					 & (#False()) {
						id = maps.max(before) |> (#Some((greatest, _))) { greatest + 1 } & (#None()) { 1 }
						bookmark = #Bookmark(id = id, url = url, title = title, tags = tags)
						(maps.insert(before, id, bookmark), #Some(bookmark))
					 }
				}) <- (saved)
				added |> (#Some(bookmark)) { bookmark } & (#None()) { raise(#AlreadySaved(url = url)) }
			},
			all  = () { maps.values(saved.get()) },
			find = (id) { maps.get(saved.get(), id) },
			remove = (id) {
				states.modify((before : Saved) -> (Saved, Bool) {
					(maps.remove(before, id), maps.contains_key(before, id))
				}) <- (saved)
			},
		))
	})
}
