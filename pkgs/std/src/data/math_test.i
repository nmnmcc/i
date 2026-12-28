// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(not, show) = std/core,
	std/data/math,
	std/testing,
)

(
	abs_gives_the_distance_from_zero,
	sign_tells_on_which_side_of_zero_a_number_is,
	min_and_max_give_the_lesser_and_the_greater,
	clamp_moves_a_number_into_its_range,
	the_least_int_is_one_below_the_negated_greatest,
	nan_is_never_the_lesser_or_the_greater,
	only_infinity_is_infinite,
	gcd_gives_the_greatest_common_divisor,
	pow_raises_to_a_power,
	roots_and_logarithms_are_those_of_mathematics,
	angles_are_in_radians,
	floor_ceil_and_round_give_whole_numbers,
	bit_functions_work_on_all_64_bits,
	a_shift_by_all_places_leaves_nothing,
	wrapping_arithmetic_keeps_the_low_bits,
)

near = (actual : Float, expected : Float) {
	testing.check(math.abs(actual - expected) < 1.0e-12, show(actual) <> " is not near " <> show(expected) <> ".")
}

abs_gives_the_distance_from_zero = () {
	_ = testing.panics(() { math.abs(math.min_int) })
	testing.equal((math.abs(-3), math.abs(-2.5)), (3, 2.5))
}

sign_tells_on_which_side_of_zero_a_number_is = () {
	testing.equal((math.sign(-3), math.sign(0), math.sign(0.1)), (-1, 0, 1))
}

min_and_max_give_the_lesser_and_the_greater = () {
	testing.equal(math.min(1, 2), 1)
	testing.equal(math.max(1, 2), 2)
	testing.equal(math.min(1.5, 0.5), 0.5)
	testing.equal(math.max(1.5, 0.5), 1.5)
}

clamp_moves_a_number_into_its_range = () {
	testing.equal((math.clamp(15, 0, 10), math.clamp(-5, 0, 10), math.clamp(5, 0, 10)), (10, 0, 5))
	testing.equal(math.clamp(0.25, 0.5, 1.0), 0.5)
}

the_least_int_is_one_below_the_negated_greatest = () { testing.equal(math.max_int + math.min_int, -1) }

// What was computed with 'nan' stays 'nan', whatever the order of the arguments.
nan_is_never_the_lesser_or_the_greater = () {
	testing.equal(show(math.min(math.nan, 1.0)), "math.nan")
	testing.equal(show(math.min(1.0, math.nan)), "math.nan")
	testing.equal(show(math.max(math.nan, 1.0)), "math.nan")
	testing.equal(show(math.max(1.0, math.nan)), "math.nan")
	testing.equal(show(math.clamp(math.nan, 0.0, 1.0)), "math.nan")
}

only_infinity_is_infinite = () {
	testing.check(math.is_infinite(math.infinity), "Infinity is not infinite.")
	testing.check(not(math.is_infinite(1.0)), "1.0 is infinite.")
}

gcd_gives_the_greatest_common_divisor = () {
	testing.equal(math.gcd(12, 18), 6)
	testing.equal(math.gcd(-12, 18), 6)
	testing.equal(math.gcd(0, 5), 5)
	testing.equal(math.gcd(0, 0), 0)
	testing.equal(math.gcd(math.min_int, -1), 1)
}

pow_raises_to_a_power = () {
	testing.equal(math.pow(2, 10), 1024)
	testing.equal(math.pow(3, 3), 27)
	testing.equal(math.pow(0, 0), 1)
	testing.equal(math.pow(-2, 63), math.min_int)
	_ = testing.panics(() { math.pow(2, 63) })
	testing.equal(testing.panics(() { math.pow(2, -1) }), "math.pow: the exponent must not be negative.")
	testing.equal(math.pow(2.0, -1.0), 0.5)
}

roots_and_logarithms_are_those_of_mathematics = () {
	testing.equal(math.sqrt(9.0), 3.0)
	testing.equal(show(math.sqrt(-1.0)), "math.nan")
	testing.equal(math.log2(8.0), 3.0)
	testing.equal(math.log10(1000.0), 3.0)
	testing.equal(math.log(1.0), 0.0)
	near(math.exp(1.0), math.e)
}

angles_are_in_radians = () {
	near(math.sin(math.pi / 6.0), 0.5)
	near(math.cos(math.pi), -1.0)
	near(math.tan(math.pi / 4.0), 1.0)
	near(math.asin(1.0), math.pi / 2.0)
	near(math.acos(1.0), 0.0)
	near(math.atan(1.0), math.pi / 4.0)
	near(math.atan2(1.0, -1.0), math.pi * 0.75)
}

floor_ceil_and_round_give_whole_numbers = () {
	testing.equal(math.floor(-1.5), -2.0)
	testing.equal(math.ceil(-1.5), -1.0)
	testing.equal((math.round(2.5), math.round(3.5)), (2.0, 4.0))
	testing.equal(math.round(-0.4), 0.0)
}

bit_functions_work_on_all_64_bits = () {
	testing.equal(math.bit_and(12, 10), 8)
	testing.equal(math.bit_or(12, 10), 14)
	testing.equal(math.bit_xor(12, 10), 6)
	testing.equal(math.bit_not(0), -1)
}

// As if by one place at a time, so a shift by all places or more leaves nothing.
a_shift_by_all_places_leaves_nothing = () {
	testing.equal(math.shift_left(1, 40), 1099511627776)
	testing.equal(math.shift_left(1, 63), math.min_int)
	testing.equal(math.shift_right(-1, 63), 1)
	testing.each(arrays.of(64, 65, math.max_int), (places) {
		testing.equal(math.shift_left(1, places), 0)
		testing.equal(math.shift_right(-1, places), 0)
	})
	testing.equal(
		testing.panics(() { math.shift_left(1, -1) }),
		"math.shift_left: the number of places must not be negative.",
	)
	testing.equal(
		testing.panics(() { math.shift_right(1, -1) }),
		"math.shift_right: the number of places must not be negative.",
	)
}

wrapping_arithmetic_keeps_the_low_bits = () {
	testing.equal(math.wrapping_add(math.max_int, 1), math.min_int)
	testing.equal(math.wrapping_multiply(math.max_int, 3), math.max_int - 2)
}
