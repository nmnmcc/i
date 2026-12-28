// SPDX-License-Identifier: GPL-3.0-or-later

// The tests of the handlers. 'rpc.local' passes each call to them directly, so a test needs no server.

(
	notes/contract,
	notes/service,
	(#Notes, memory) = notes/store,
)

(
	a_note_is_found_by_its_number,
	a_note_is_found_by_its_words,
	who_follows_hears_of_old_and_new_notes,
	a_note_leads_to_related_ones,
)

// Runs 'body' as a client of a service with these notes.
with_client = [A, N](titles : Array[String], body : () <- (..N, #Remote, #Notes) -> A) -> A {
	memory(() {
		remote = rpc.local(service.handlers())
		arrays.each(titles, (title) {
			_ = rpc.call(contract.add_note, (title = title, text = "")) <- (remote)
			()
		})
		body() <- (remote)
	})
}

a_note_is_found_by_its_number = () {
	with_client(arrays.of("Bread", "Soup"), () {
		testing.equal(rpc.call(contract.find_note, (id = 2)), contract.#Note(id = 2, title = "Soup", text = ""))
		testing.equal(testing.raises(() { rpc.call(contract.find_note, (id = 3)) }), contract.#NoSuchNote(id = 3))
	})
}

a_note_is_found_by_its_words = () {
	ids = (words : String) { arrays.map(rpc.call(contract.search_notes, (words = words)), (note) { note.id }) }
	with_client(arrays.of("Onion soup", "Bread", "Soup of the day"), () {
		testing.equal(ids("soup"), arrays.of(1, 3))
		testing.equal(ids("SOUP day"), arrays.of(3))
		testing.equal(ids(""), arrays.of(1, 2, 3))
	})
}

who_follows_hears_of_old_and_new_notes = () {
	with_client(arrays.of("Bread"), () {
		heard = queues.unbounded[String]()
		scopes.run(() {
			_ = tasks.start(() { rpc.subscribe(contract.follow_notes, (), (note) { heard.offer(note.title) }) })
			testing.equal(heard.take(), #Some("Bread"))
			_ = rpc.call(contract.add_note, (title = "Soup", text = ""))
			testing.equal(heard.take(), #Some("Soup"))
		})
	})
}

// A link is there only for clients of GraphQL, so this one asks with a document.
a_note_leads_to_related_ones = () {
	titled = schemas.array(@schemas.of((title = schemas.string)))
	note = @schemas.of((title = schemas.string, related = titled))
	related = rpc.query("related", schemas.nothing, @schemas.of((search_notes = schemas.array(note))))
	document = graphql.operation(related, "{ searchNotes { title related { title } } }")
	with_client(arrays.of("Onion soup", "Bread", "Soup of the day"), () {
		answer = http.fixed(graphql.handler(service.handlers(), service.links()), () {
			rpc.call(related, ()) <- (graphql.client("http://notes/graphql", arrays.of(document)))
		})
		testing.equal(answer.search_notes, arrays.of(
			(title = "Onion soup", related = arrays.of((title = "Soup of the day"))),
			(title = "Bread", related = arrays.of()),
			(title = "Soup of the day", related = arrays.of((title = "Onion soup"))),
		))
	})
}
