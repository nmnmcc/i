// SPDX-License-Identifier: GPL-3.0-or-later

// Passes share definitions by number. A compilation owns the tables that give those numbers
// meaning. A syntax tree never keeps a reference to a table or to a mutable definition.

(
	#Table(..),
	table,
	dense,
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
	copy   = () -> #Table[K, V],
)

// table makes an empty table. One compiler pass updates a table at a time.
table = [K, V]() -> #Table[K, V] { from_map(maps.empty[K, V]()) }

// dense makes an empty table whose keys are identities of a whole compilation. It has a place for every identity up to
// the highest one, so that no operation searches. Use 'table' for the few definitions that one function or block needs.
dense = [V]() -> #Table[Int, V] { from_places(arrays.of()) }

// copy lets a child pass share the original entries until either table changes.
copy = [K, V](original : #Table[K, V]) -> #Table[K, V] { original.copy() }

from_map = [K, V](initial : #Map[K, V]) -> #Table[K, V] {
	states.cell(initial, (read, write, _) -> #Table[K, V] {
		#Table(
			find   = (k : K & Data) { maps.get(read(), k) },
			get    = (k : K & Data) { options.or_panic(maps.get(read(), k)) },
			has    = (k : K & Data) { maps.contains_key(read(), k) },
			put    = (k : K & Data, v : V) { write(maps.insert(read(), k, v)) },
			remove = (k : K & Data) { write(maps.remove(read(), k)) },
			read   = read,
			copy   = () { from_map(read()) },
		)
	})
}

// first evaluates both arguments in order and returns the first.
first = [A](value : A, _ : ()) -> A { value }

// A document outside the program has a negative number, and so no place.
place = [V](places : Array[Option[V]], id : Int) -> Option[V] {
	@if(id >= 0 && id < arrays.length(places), arrays.at(places, id), #None())
}

from_places = [V](initial : Array[Option[V]]) -> #Table[Int, V] {
	states.cell(initial, (read, write, _) -> #Table[Int, V] {
		// The cell gives up its array while it changes. An array with one owner changes in place.
		take = () -> Array[Option[V]] { first(read(), write(arrays.of())) }
		store = (id : Int, value : Option[V]) -> () {
			length = arrays.length(read())
			@if(id < length, (), {
				more = @if(id < 2 * length, length, id + 64 - length)
				write(arrays.append(take(), arrays.repeat(#None(), more)))
			})
			write(arrays.set(take(), id, value))
		}
		#Table(
			find   = (id : Int) { place(read(), id) },
			get    = (id : Int) { options.or_panic(place(read(), id)) },
			has    = (id : Int) { options.is_some(place(read(), id)) },
			put    = (id : Int, value : V) { store(id, #Some(value)) },
			remove = (id : Int) { @if(options.is_some(place(read(), id)), store(id, #None()), ()) },
			read = () {
				maps.from_array(arrays.choose(arrays.indexed(read()), ((id, entry)) { options.map(entry, (value) { (id, value) }) }))
			},
			copy = () { from_places(read()) },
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
