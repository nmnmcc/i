// SPDX-License-Identifier: GPL-3.0-or-later

// A directed edge can leave the block or enter a component that is already complete.

(
	compiler/groups,
)

(
	singletons,
	cycles,
	cross_edges,
)

singletons = () {
	graph = maps.from_array(arrays.of((1, arrays.of(2)), (2, arrays.of(2, 3)), (3, arrays.of(9))))
	testing.equal(groups.components(graph), arrays.of(arrays.of(2)))
}

cycles = () {
	graph = maps.from_array(arrays.of(
		(1, arrays.of(2, 4)),
		(2, arrays.of(1, 3)),
		(3, arrays.of(4)),
		(4, arrays.of(3, 4)),
	))
	testing.equal(groups.components(graph), arrays.of(arrays.of(4, 3), arrays.of(2, 1)))
}

cross_edges = () {
	graph = maps.from_array(arrays.of(
		(1, arrays.of(2, 3)),
		(2, arrays.of(1)),
		(3, arrays.of(4)),
		(4, arrays.of(2)),
	))
	testing.equal(groups.components(graph), arrays.of(arrays.of(4, 3, 2, 1)))
}
