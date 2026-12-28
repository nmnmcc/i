// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(show) = std/core,
	std/data/math,
	std/system/random,
	std/testing,
)

(
	a_seed_decides_the_numbers,
	numbers_are_in_their_range,
	every_number_of_a_range_occurs,
	elements_are_shuffled,
	an_element_is_picked,
)

// 'count' results of 'draw'.
drawn = [A](count : Int, draw : () <- (random.#Random) -> A) <- (_ : random.#Random) -> Array[A] {
	arrays.init(count, (_) { draw() })
}

a_seed_decides_the_numbers = () {
	draw = (seed : Int) { random.seeded(seed, () { drawn(3, () { random.int(0, 100) }) }) }
	testing.equal(draw(1), arrays.of(56, 74, 97))
	testing.equal(draw(1), draw(1))
	testing.not_equal(draw(1), draw(2))
}

numbers_are_in_their_range = () {
	testing.equal(arrays.filter(drawn(1000, () { random.int(-3, 3) }), (n) { n < -3 || n >= 3 }), arrays.of())
	testing.equal(arrays.filter(drawn(1000, random.float), (x) { x < 0.0 || x >= 1.0 }), arrays.of())
	whole = drawn(1000, () { random.int(math.min_int, math.max_int) })
	testing.check(arrays.exists(whole, (n) { n < 0 }), "No number is negative.")
	testing.check(arrays.exists(whole, (n) { n > 0 }), "No number is positive.")
	testing.equal(random.int(5, 6), 5)
	testing.equal(testing.panics(() { random.int(5, 5) }), "random.int: there is no integer from 5 up to 5.")
}

every_number_of_a_range_occurs = () {
	rolls = drawn(4000, () { random.int(0, 4) })
	testing.each(arrays.range(0, 4), (n) {
		count = arrays.count(rolls, (roll) { roll == n })
		testing.check(count > 900 && count < 1100, show(n) <> " came " <> show(count) <> " times in 4000.")
	})
	heads = arrays.count(drawn(4000, random.bool), (head) { head })
	testing.check(heads > 1900 && heads < 2100, "Heads came " <> show(heads) <> " times in 4000.")
}

elements_are_shuffled = () {
	xs = arrays.range(0, 50)
	shuffled = random.shuffle(xs)
	testing.not_equal(shuffled, xs)
	testing.equal(arrays.sort(shuffled), xs)
	none : Array[Int] = arrays.of()
	testing.equal(random.shuffle(none), none)
}

an_element_is_picked = () {
	xs = arrays.of("a", "b", "c")
	testing.equal(arrays.sort(arrays.distinct(drawn(100, () { random.pick(xs) }))), xs)
	none : Array[Int] = arrays.of()
	testing.equal(testing.panics(() { random.pick(none) }), "random.pick: the array is empty.")
}
