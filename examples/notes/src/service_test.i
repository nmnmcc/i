// SPDX-License-Identifier: GPL-3.0-or-later

// The tests of the handlers. 'rpc.local' passes each call to them directly, so a test needs no server.

(
	(#NoSuchNote, #Note, add_note, find_note, follow_notes, search_notes) = notes/contract,
	(#Notes, handlers, in_memory, links) = notes/service,
)

(
	a_note_is_found_by_its_number,
	a_note_is_found_by_its_words,
	who_follows_hears_of_old_and_new_notes,
	a_note_leads_to_related_ones,
)

// Runs 'body' as a client of a service with these notes.
visited = [A, N](titles : Array[String], body : () <- (..N, #Remote, #Notes) -> A) -> A {
	in_memory(() {
		remote = rpc.local(handlers())
		arrays.each(titles, (title) {
			_ = rpc.call(add_note, (title = title, text = "")) <- (remote)
			()
		})
		body() <- (remote)
	})
}

a_note_is_found_by_its_number = () {
	visited(arrays.of("Bread", "Soup"), () {
		testing.equal(rpc.call(find_note, (id = 2)), #Note(id = 2, title = "Soup", text = ""))
		testing.equal(testing.raises(() { rpc.call(find_note, (id = 3)) }), #NoSuchNote(id = 3))
	})
}

a_note_is_found_by_its_words = () {
	found = (words : String) { arrays.map(rpc.call(search_notes, (words = words)), (note) { note.id }) }
	visited(arrays.of("Onion soup", "Bread", "Soup of the day"), () {
		testing.equal(found("soup"), arrays.of(1, 3))
		testing.equal(found("SOUP day"), arrays.of(3))
		testing.equal(found(""), arrays.of(1, 2, 3))
	})
}

who_follows_hears_of_old_and_new_notes = () {
	visited(arrays.of("Bread"), () {
		heard = queues.unbounded[String]()
		scopes.run(() {
			_ = tasks.start(() { rpc.subscribe(follow_notes, (), (note) { heard.offer(note.title) }) })
			testing.equal(heard.take(), #Some("Bread"))
			_ = rpc.call(add_note, (title = "Soup", text = ""))
			testing.equal(heard.take(), #Some("Soup"))
		})
	})
}

// A link is there only for clients of GraphQL, so this one asks with a document.
a_note_leads_to_related_ones = () {
	titled = schemas.array(@schemas.of((title = schemas.string)))
	related = rpc.query("related", schemas.nothing, @schemas.of((search_notes = schemas.array(@schemas.of((title = schemas.string, related = titled))))))
	document = graphql.operation(related, "{ searchNotes { title related { title } } }")
	visited(arrays.of("Onion soup", "Bread", "Soup of the day"), () {
		found = http.fixed(graphql.handler(handlers(), links()), () {
			rpc.call(related, ()) <- (graphql.client("http://notes/graphql", arrays.of(document)))
		})
		testing.equal(found.search_notes, arrays.of(
			(title = "Onion soup", related = arrays.of((title = "Soup of the day"))),
			(title = "Bread", related = arrays.of()),
			(title = "Soup of the day", related = arrays.of((title = "Onion soup"))),
		))
	})
}
