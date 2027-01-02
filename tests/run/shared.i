// SPDX-License-Identifier: GPL-3.0-or-later

// Values that several tasks can reach have counts of another kind. They behave like all others.
(
	std/concurrency/states,
	std/concurrency/tasks,
)

(
	share,
	lend,
)

// share makes a value ready for other tasks.
share : [A](A) -> A = @extern("shared_value", pure = #True())
// count takes references to a value and gives them up, many times.
count : [A](A) -> A = @extern("shared_count", pure = #True())

// lend counts references to a value on several processors at the same time.
lend = [A](value : A) -> A {
	_ = tasks.replicate(4, () { count(value) })
	value
}

push : [A](Array[A], A) -> Array[A] = @extern("i_p_array_push", pure = #True())

Entry = (value = Int, read = () -> Int)

// The cell keeps a function that keeps the cell.
remember = (value : Int) -> () -> Int {
	initial : Entry = (value = 0, read = () { 0 })
	states.cell(initial, (get, put, _) {
		put(share((value = value, read = () { get().value })))
		share(get().read)
	})
}

squares = (first : Int, last : Int, before : #Map[Int, Int]) -> #Map[Int, Int] {
	arrays.fold(arrays.range(first, last), before, (m, i) { maps.insert(m, i, i * i) })
}

main = () {
	// Another reference to the value keeps it as it was.
	items = lend(share(arrays.of(show(1), show(2))))
	longer = push(items, "3")
	print(show((items, longer, lend(share(longer)))))
	// The last reference can change it in place, and what it refers to is still shared.
	parts = push(share(arrays.of(items, longer)), arrays.of("4"))
	print(show(arrays.set(parts, 0, arrays.of())))
	some = share(squares(0, 1000, maps.empty()))
	all = squares(1000, 2000, some)
	print(show((maps.size(some), maps.size(all), maps.get(some, 1500), maps.get(all, 1500))))
	kept = arrays.init(1024, remember)
	arrays.each(arrays.range(0, 4096), (index) {
		_ = remember(index)
		()
	})
	print(show(arrays.sum(arrays.map(kept, (read) { read() }))))
}
