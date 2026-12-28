// SPDX-License-Identifier: GPL-3.0-or-later

// Answers the procedures of the contract with the notes of a '#Notes'.

(
	notes/contract,
	(#Notes) = notes/store,
)

(
	handlers,
	links,
)

// handlers returns what answers each procedure.
handlers = () <- (notes : #Notes) -> Array[rpc.#Handler[()]] {
	arrays.of(
		rpc.handle(contract.add_note, (draft) { notes.add(..draft) }),
		rpc.handle(contract.find_note, (input) {
			arrays.get(notes.all(), input.id - 1)
			|> (#Some(note)) { note }
			 & (#None()) { raise(contract.#NoSuchNote(id = input.id)) }
		}),
		rpc.handle(contract.search_notes, (input) {
			words = strings.words(strings.to_lower(input.words))
			arrays.filter(notes.all(), (note) { contains(note, words) })
		}),
		rpc.publish(contract.follow_notes, (_, send) {
			scopes.run(() {
				// Whoever subscribes before looking at what there is misses nothing, and can see a note twice.
				news = notes.added.subscribe()
				current = notes.all()
				arrays.each(current, send)
				queues.each(news, (note : contract.#Note) { @if(note.id > arrays.length(current), send(note), ()) })
			})
		}),
	)
}

// links returns what GraphQL adds to a note: the others that have a word of its title, as 'related'. They are looked up
// once for all notes of an answer, so a place that is slow to reach is reached once.
links = () <- (notes : #Notes) -> Array[graphql.#Link[()]] {
	arrays.of(graphql.link(contract.note, "related", schemas.nothing, schemas.array(contract.note), (answer_notes, _) {
		all = notes.all()
		arrays.map(answer_notes, (note) {
			words = strings.words(strings.to_lower(note.title))
			arrays.filter(all, (other) {
				other.id != note.id && arrays.exists(words, (word) { contains(other, arrays.of(word)) })
			})
		})
	}, summary = "The other notes that have a word of its title"))
}

// contains reports whether a note has all of the words.
contains = (note : contract.#Note, words : Array[String]) -> Bool {
	text = strings.to_lower(note.title <> " " <> note.text)
	arrays.all(words, (word : String) -> Bool { strings.contains(text, word) })
}
