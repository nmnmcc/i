// SPDX-License-Identifier: GPL-3.0-or-later

// Answers the procedures of the contract.

(
	(#NoSuchNote, #Note, add_note, find_note, follow_notes, note, search_notes) = notes/contract,
)

(
	#Notes(..),
	in_memory,
	handlers,
	links,
)

// Where the notes are. Their numbers grow, and 'added' tells of each new one.
#Notes = (
	add   = (title = String, text = String) -> #Note,
	all   = () -> Array[#Note],
	added = topics.#Topic[#Note],
)

// Runs 'body' with notes that are gone when it ends.
in_memory = [A, N](body : () <- (..N, #Notes) -> A) -> A {
	added = topics.unbounded[#Note]()
	states.cell(arrays.of[#Note](), (
		read   : () -> Array[#Note],
		_      : (Array[#Note]) -> (),
		change : ((Array[#Note]) -> Array[#Note]) -> Array[#Note],
	) {
		body() <- (#Notes(
			add = (title : String, text : String) {
				// Numbering a note and keeping it are one step, so two notes cannot get the same number.
				after = change((before : Array[#Note]) -> Array[#Note] {
					arrays.append(before, arrays.of(#Note(id = arrays.length(before) + 1, title = title, text = text)))
				})
				note = arrays.at(after, arrays.length(after) - 1)
				added.publish(note)
				note
			},
			all   = read,
			added = added,
		))
	})
}

// Whether a note has all of the words.
contains = (note : #Note, words : Array[String]) {
	text = strings.to_lower(note.title <> " " <> note.text)
	arrays.forall(words, (word : String) -> Bool { strings.contains(text, word) })
}

handlers = () <- (notes : #Notes) {
	arrays.of(
		rpc.handle(add_note, (draft) { notes.add(..draft) }),
		rpc.handle(find_note, (given) {
			arrays.get(notes.all(), given.id - 1)
			|> (#Some(note)) { note }
			 & (#None()) { raise(#NoSuchNote(id = given.id)) }
		}),
		rpc.handle(search_notes, (given) {
			words = strings.words(strings.to_lower(given.words))
			arrays.filter(notes.all(), (note) { contains(note, words) })
		}),
		rpc.publish(follow_notes, (_, send) {
			scopes.run(() {
				// Whoever subscribes before looking at what there is misses nothing, and can see a note twice.
				news = notes.added.subscribe()
				there = notes.all()
				arrays.each(there, send)
				queues.each(news, (note : #Note) { @if(note.id > arrays.length(there), send(note), ()) })
			})
		}),
	)
}

// What GraphQL adds to a note: the others that have a word of its title. It is asked once for all notes of an answer, so
// a place that is slow to reach would be reached once.
links = () <- (notes : #Notes) {
	arrays.of(graphql.link(note, "related", schema.nothing, schema.array(note), (these, _) {
		all = notes.all()
		arrays.map(these, (this) {
			words = strings.words(strings.to_lower(this.title))
			arrays.filter(all, (other) { other.id != this.id && arrays.exists(words, (word) { contains(other, arrays.of(word)) }) })
		})
	}, summary = "The other notes that have a word of its title"))
}
