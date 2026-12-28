// SPDX-License-Identifier: GPL-3.0-or-later

// Where the notes are kept: the service '#Notes', and one that keeps them in memory.

(
	(#Note) = notes/contract,
)

(
	#Notes(..),
	memory,
)

// #Notes is where the notes are. Their numbers grow, from 1.
#Notes = (
	// add keeps a new note, with the next number, and returns it.
	add = (title : String, text : String) -> #Note,
	// all returns every note, the oldest first.
	all = () -> Array[#Note],
	// added tells of each new note.
	added = topics.#Topic[#Note],
)

// memory runs 'body' with notes that are gone when it ends.
memory = [A, N](body : () <- (..N, #Notes) -> A) -> A {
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
