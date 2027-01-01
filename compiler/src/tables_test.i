// SPDX-License-Identifier: GPL-3.0-or-later

// The two kinds of table answer alike, whatever the order of the keys.

(
	(#Table, dense, table) = compiler/tables,
	std/testing,
)

(
	both_kinds_agree,
	a_copy_is_independent,
)

// Runs the same changes and returns what the table answers about each key.
answers = (t : #Table[Int, String]) -> (Array[Option[String]], Array[(Int, String)]) {
	arrays.each(arrays.of(3, 0, 1000, 64, 65, 3), (id) { t.put(id, show(id)) })
	t.put(64, "again")
	t.remove(65)
	t.remove(70000)
	t.remove(-1)
	(arrays.map(arrays.of(-1, 0, 1, 3, 64, 65, 999, 1000, 1001, 70000), t.find), maps.to_array(t.read()))
}

both_kinds_agree = () {
	expected = answers(table())
	testing.equal(answers(dense()), expected)
	testing.equal(arrays.length(expected.1), 4)
}

a_copy_is_independent = () {
	arrays.each(arrays.of(table[Int, String](), dense[String]()), (original) {
		original.put(1, "one")
		other = tables.copy(original)
		other.put(1, "uno")
		original.put(2, "two")
		testing.equal(original.find(1), #Some("one"))
		testing.equal(other.find(1), #Some("uno"))
		testing.equal(other.has(2), #False())
	})
}
