// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/primitives/values,
	std/testing,
)

(
	code_points_and_units,
	numbers_and_bits,
)

code_points_and_units = () {
	testing.equal(values.string_find("a😀a", "a", 1), 3)
	testing.equal(values.string_find("a😀a", "", 10), 4)
	testing.equal(values.unicode_lower(65), 97)
	testing.equal(values.unicode_upper(97), 65)
	testing.equal(values.unicode_category(65), 0)
	testing.equal(values.unicode_category(55357), 16)
	testing.equal(values.unicode_category(128512), 28)
}

numbers_and_bits = () {
	testing.equal(values.shift_right(-1, 63), 1)
	testing.equal(values.wrapping_add(9223372036854775807, 1), -9223372036854775808)
	testing.equal(values.float_from_bits(values.float_bits(-1.25)), -1.25)
	testing.equal(values.parse_float("-1.25"), arrays.of(-1.25))
	testing.equal(values.float_fixed(-1.25, 2), "-1.25")
}
