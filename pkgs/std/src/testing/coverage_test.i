// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/testing,
	std/testing/coverage,
)

(
	only_what_was_missed_is_listed,
	a_line_that_was_reached_ends_a_range,
	nothing_missed_is_said_in_one_line,
	a_line_of_json_has_a_file,
	lcov_has_a_line_once,
)

covered_files = () -> Array[coverage.Covered] {
	arrays.of(
		(file = "src/a.i", reached = arrays.of(3, 9, 9), missed = arrays.of(5, 6, 9, 12)),
		(file = "src/b.i", reached = arrays.of(1), missed = arrays.of()),
	)
}

only_what_was_missed_is_listed = () {
	text = "Statements that no test has reached:\n    src/a.i: 5-12\n50.0% of the statements were reached, 4 of 8\n"
	testing.equal(coverage.to_text(covered_files()), text)
}

a_line_that_was_reached_ends_a_range = () {
	scattered = (file = "src/a.i", reached = arrays.of(4, 10), missed = arrays.of(1, 3, 7, 11))
	text = "Statements that no test has reached:\n    src/a.i: 1-3, 7, 11\n33.3% of the statements were reached, 2 of 6\n"
	testing.equal(coverage.to_text(arrays.of(scattered)), text)
}

nothing_missed_is_said_in_one_line = () {
	testing.equal(coverage.to_text(arrays.skip(covered_files(), 1)), "100.0% of the statements were reached, 1 of 1\n")
	testing.equal(coverage.to_text(arrays.of()), "100.0% of the statements were reached, 0 of 0\n")
}

a_line_of_json_has_a_file = () {
	testing.equal(
		coverage.to_json(arrays.take(covered_files(), 1)),
		"{\"file\":\"src/a.i\",\"missed\":4,\"missed_lines\":\"5-12\",\"reached\":3}\n",
	)
}

lcov_has_a_line_once = () {
	testing.equal(
		coverage.to_lcov(covered_files()),
		"SF:src/a.i\nDA:3,1\nDA:5,0\nDA:6,0\nDA:9,0\nDA:12,0\nLF:5\nLH:1\nend_of_record\n"
			<> "SF:src/b.i\nDA:1,1\nLF:1\nLH:1\nend_of_record\n",
	)
}
