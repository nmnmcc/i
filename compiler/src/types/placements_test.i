// SPDX-License-Identifier: GPL-3.0-or-later

(
	(#Parameter) = compiler/types,
	(#Others, place) = compiler/types/placements,
)

(
	labels_precede_positions,
	only_optional_keys_can_be_left_out,
	excess_positions_keep_their_order,
)

closed = #Others(any = #False(), positions = #False(), labels = #False())
first = #Parameter(key = 0, name = #Some("first"), is_optional = #False())

labels_precede_positions = () {
	placed = place(arrays.of(first), arrays.of(0, 1), closed, arrays.of(0, "first"))
	testing.equal(placed, #Some(arrays.of(#Some(1), #Some(0))))
}

only_optional_keys_can_be_left_out = () {
	testing.equal(place(arrays.of(first), arrays.of(0), closed, arrays.of()), #None())
	optional = #Parameter(..first, is_optional = #True())
	testing.equal(place(arrays.of(optional), arrays.of(0), closed, arrays.of()), #Some(arrays.of()))
}

excess_positions_keep_their_order = () {
	open = #Others(..closed, positions = #True())
	placed = place(arrays.of(first), arrays.of(0), open, arrays.of(0, 1, "first"))
	testing.equal(placed, #Some(arrays.of(#Some(1), #Some(2), #Some(0))))
}
