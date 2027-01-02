// SPDX-License-Identifier: GPL-3.0-or-later

(
	(flags) = compiler/emit/slots,
	std/testing,
)

(
	slots_change_alone,
	a_state_comes_back,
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

a_state_comes_back = () {
	s = flags(40)
	arrays.each(arrays.of(1, 2, 35), s.set)
	before = s.read()
	s.clear(1)
	s.set(4)
	testing.equal(s.all(), arrays.of(2, 4, 35))
	after = s.read()
	s.put(before)
	testing.equal(s.all(), arrays.of(1, 2, 35))
	s.clear(35)
	s.join(after)
	testing.equal(s.all(), arrays.of(1, 2, 4, 35))
}
