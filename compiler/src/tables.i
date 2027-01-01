// SPDX-License-Identifier: GPL-3.0-or-later

// Passes share definitions by number. A compilation owns the tables that give those numbers
// meaning. A syntax tree never keeps a reference to a table or to a mutable definition.

(
	#Table(..),
	table,
	copy,
	cell,
	counter,
)

// A #Table maps a key to the current value. Use 'get' only for a known key.
#Table = [K, V](
	find   = (K & Data) -> Option[V],
	get    = (K & Data) -> V,
	has    = (K & Data) -> Bool,
	put    = (K & Data, V) -> (),
	remove = (K & Data) -> (),
	read   = () -> #Map[K, V],
)

// table makes an empty table. One compiler pass updates a table at a time.
table = [K, V]() -> #Table[K, V] { from_map(maps.empty[K, V]()) }

// copy lets a child pass share the original entries until either table changes.
copy = [K, V](original : #Table[K, V]) -> #Table[K, V] { from_map(original.read()) }

from_map = [K, V](initial : #Map[K, V]) -> #Table[K, V] {
	states.cell(initial, (read, write, _) -> #Table[K, V] {
		#Table(
			find   = (k : K & Data) { maps.get(read(), k) },
			get    = (k : K & Data) { options.or_panic(maps.get(read(), k)) },
			has    = (k : K & Data) { maps.contains_key(read(), k) },
			put    = (k : K & Data, v : V) { write(maps.insert(read(), k, v)) },
			remove = (k : K & Data) { write(maps.remove(read(), k)) },
			read   = read,
		)
	})
}

// cell is a private state for one compilation.
cell = [A](initial : A) -> #State[A] {
	states.cell(initial, (read, write, change) -> #State[A] { #State(get = read, put = write, update = change) })
}

// counter returns successive identities. Zero denotes the absence of an identity.
counter = () -> () -> Int {
	serial = cell[Int](0)
	() { serial.update((n) { n + 1 }) }
}
