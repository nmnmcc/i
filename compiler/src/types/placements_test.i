// SPDX-License-Identifier: GPL-3.0-or-later

// Names reserve their places before positional arguments arrive [4.16].

(
	(#Node) = compiler/syntax,
	(field, keys, named) = compiler/types,
	compiler/types/placements,
)

(
	labels_precede_positions,
	only_optional_keys_can_be_left_out,
	excess_positions_keep_their_order,
	keys_in_memory,
)

int = named("Int")
first = #Node(..int, parameter = "first")
text = named("String")
given = field(text, "first")

// The cases below only compare atoms.
place = (input : #Node, args : #Node) {
	placements.place(input, args, (a, b) { a.name == b.name }, (a, _) { a })
}

labels_precede_positions = () {
	input = keys(arrays.of(first, int))
	args = keys(arrays.of(int, given))
	testing.equal(placements.destinations(input, args), arrays.of(1, 0))
	testing.equal(place(input, args), (items = arrays.of(text, int), ok = #True()))
}

only_optional_keys_can_be_left_out = () {
	testing.equal(place(keys(arrays.of(first)), keys()).ok, #False())
	optional = #Node(..first, fallback = #Some(int))
	testing.equal(place(keys(arrays.of(optional)), keys()).ok, #True())
}

excess_positions_keep_their_order = () {
	input = keys(arrays.of(first, field(int, rest = "positions")))
	args = keys(arrays.of(int, int, given))
	testing.equal(placements.destinations(input, args), arrays.of(1, 1, 0))
	testing.equal(place(input, args), (items = arrays.of(text, int), ok = #True()))
}

keys_in_memory = () {
	input = keys(arrays.of(field(int, "z"), text, field(int, "a"), field(text, rest = "labels")))
	testing.equal(placements.layout(input), placements.#Layout(indices = arrays.of(1, 2, 0, 3), positions = 1, labels = 2, rest = 2))
	testing.equal(placements.same(keys(arrays.of(int, given)), keys(arrays.of(given, text))), #True())
	testing.equal(placements.same(input, input), #False())
}
