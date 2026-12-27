// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/data/math,
	std/testing,
)

(
	signs,
	extremes,
	nan_is_never_the_lesser_or_the_greater,
	divisors,
	powers,
	roots_and_logarithms,
	angles,
	rounding,
	bits,
	shifts,
	wrapping_arithmetic,
)

near = (actual : Float, expected : Float) {
	testing.check(math.abs(actual - expected) < 1.0e-12, "The numbers are nearly equal.")
}

signs = () {
	testing.equal((math.abs(-3), math.abs(-2.5)), (3, 2.5))
	testing.equal((math.sign(-3), math.sign(0), math.sign(0.1)), (-1, 0, 1))
	testing.check(testing.panics(() { math.abs(math.min_int) }) != "", "It says something.")
}

extremes = () {
	testing.equal((math.min(1, 2), math.max(1, 2)), (1, 2))
	testing.equal((math.min(1.5, 0.5), math.max(1.5, 0.5)), (0.5, 1.5))
	testing.equal((math.clamp(15, 0, 10), math.clamp(-5, 0, 10), math.clamp(5, 0, 10)), (10, 0, 5))
	testing.equal(math.clamp(0.25, 0.5, 1.0), 0.5)
	testing.equal(math.max_int + math.min_int, -1)
}

// What was computed with 'nan' stays 'nan', whatever the order of the arguments.
nan_is_never_the_lesser_or_the_greater = () {
	testing.equal((math.is_nan(math.min(math.nan, 1.0)), math.is_nan(math.min(1.0, math.nan))), (#True(), #True()))
	testing.equal((math.is_nan(math.max(math.nan, 1.0)), math.is_nan(math.max(1.0, math.nan))), (#True(), #True()))
	testing.equal(math.is_nan(math.clamp(math.nan, 0.0, 1.0)), #True())
	testing.equal((math.is_infinite(math.infinity), math.is_infinite(1.0)), (#True(), #False()))
}

divisors = () {
	testing.equal(math.gcd(12, 18), 6)
	testing.equal(math.gcd(-12, 18), 6)
	testing.equal(math.gcd(0, 5), 5)
	testing.equal(math.gcd(0, 0), 0)
	testing.equal(math.gcd(math.min_int, -1), 1)
}

powers = () {
	testing.equal(math.power(2, 10), 1024)
	testing.equal(math.power(0, 0), 1)
	testing.equal(math.power(-2, 63), math.min_int)
	testing.check(testing.panics(() { math.power(2, 63) }) != "", "It says something.")
	testing.equal(testing.panics(() { math.power(2, -1) }), "math.power: the exponent must not be negative.")
	testing.equal(math.pow(2.0, -1.0), 0.5)
}

roots_and_logarithms = () {
	testing.equal(math.sqrt(9.0), 3.0)
	testing.equal(math.is_nan(math.sqrt(-1.0)), #True())
	testing.equal((math.log2(8.0), math.log10(1000.0), math.log(1.0)), (3.0, 3.0, 0.0))
	near(math.exp(1.0), math.e)
}

angles = () {
	near(math.sin(math.pi / 6.0), 0.5)
	near(math.cos(math.pi), -1.0)
	near(math.tan(math.pi / 4.0), 1.0)
	near(math.asin(1.0), math.pi / 2.0)
	near(math.acos(1.0), 0.0)
	near(math.atan(1.0), math.pi / 4.0)
	near(math.atan2(1.0, -1.0), math.pi * 0.75)
}

rounding = () {
	testing.equal((math.floor(-1.5), math.ceil(-1.5)), (-2.0, -1.0))
	testing.equal((math.round(2.5), math.round(3.5), math.round(-0.4) == 0.0), (2.0, 4.0, #True()))
}

bits = () {
	testing.equal((math.bit_and(12, 10), math.bit_or(12, 10), math.bit_xor(12, 10)), (8, 14, 6))
	testing.equal(math.bit_not(0), -1)
}

// As if by one place at a time, so a shift by all places or more leaves nothing.
shifts = () {
	testing.equal(math.shift_left(1, 40), 1099511627776)
	testing.equal(math.shift_left(1, 63), math.min_int)
	testing.equal(math.shift_right(-1, 63), 1)
	testing.each(arrays.of(64, 65, math.max_int), (places : Int) {
		testing.equal((math.shift_left(1, places), math.shift_right(-1, places)), (0, 0))
	})
	testing.equal(testing.panics(() { math.shift_left(1, -1) }), "math: the number of places must not be negative.")
}

wrapping_arithmetic = () {
	testing.equal(math.wrapping_add(math.max_int, 1), math.min_int)
	testing.equal(math.wrapping_multiply(math.max_int, 3), math.max_int - 2)
}
