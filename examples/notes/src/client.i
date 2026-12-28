// SPDX-License-Identifier: GPL-3.0-or-later

// Calls every procedure, and says what came back. It needs '#Remote', and does not know which protocol that is.

(
	notes/contract,
)

(
	visit,
)

titles = (notes : Array[contract.#Note]) {
	strings.join(arrays.map(notes, (note : contract.#Note) -> String { note.title }), ", ")
}

// visit writes two notes, follows the notes while it writes a third, and returns a line for each thing that it saw.
visit = () -> Array[String] {
	first = rpc.call(contract.add_note, (title = "Bread", text = "flour, water, salt"))
	_ = rpc.call(contract.add_note, (title = "Soup", text = "water, onions, salt"))

	// Follows the notes in the background, while another one is written.
	heard = queues.unbounded[contract.#Note]()
	followed = scopes.run(() {
		_ = tasks.start(() { rpc.subscribe(contract.follow_notes, (), heard.offer) })
		_ = rpc.call(contract.add_note, (title = "Tea", text = "water, leaves"))
		arrays.map(arrays.range(0, 3), (_) { heard.take() |> (#Some(note)) { note.title } & (#None()) { "nothing" } })
	})

	arrays.of(
		"added:     " <> show(first.id) <> " " <> first.title,
		"with salt: " <> titles(rpc.call(contract.search_notes, (words = "salt water"))),
		"followed:  " <> strings.join(followed, ", "),
		"note 9:    " <> show(catch(() { rpc.call(contract.find_note, (id = 9)) })),
		"no title:  " <> show(catch(() { rpc.call(contract.add_note, (title = "", text = "")) })),
	)
}
