// SPDX-License-Identifier: GPL-3.0-or-later

(
	(flags) = compiler/emit/slots,
	(cell) = compiler/tables,
	std/testing,
)

(
	slots_change_alone,
	a_choice_joins_both_ways,
)

slots_change_alone = () {
	s = flags(100)
	arrays.each(arrays.of(0, 31, 32, 99, 32), s.set)
	s.clear(31)
	s.clear(50)
	testing.equal(s.all(), arrays.of(0, 32, 99))
	s.reset()
	testing.equal(s.all(), arrays.of())
}

a_choice_joins_both_ways = () {
	s = flags(8)
	arrays.each(arrays.of(1, 2, 3), s.set)
	between = cell[Array[Int]](arrays.of())
	s.either(() {
		s.clear(1)
		s.clear(2)
		s.set(4)
		s.set(5)
		s.clear(5)
	}, () {
		between.put(s.all())
		s.clear(1)
		s.clear(3)
		s.set(6)
	})
	testing.equal(between.get(), arrays.of(1, 2, 3))
	testing.equal(s.all(), arrays.of(2, 3, 4, 6))
}
