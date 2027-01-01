// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Numbers. Int arithmetic is checked, so a result outside its range stops the program. 'wrapping_' functions and the
// bit operations use all 64 bits.
//
//     area = math.pi * math.pow(radius, 2.0)
//     page = math.clamp(requested, 1, pages)

(
	(if) = std/core,
)

(
	pi,
	e,
	infinity,
	nan,
	max_int,
	min_int,
	abs,
	sign,
	min,
	max,
	clamp,
	gcd,
	pow,
	sqrt,
	exp,
	log,
	log2,
	log10,
	sin,
	cos,
	tan,
	asin,
	acos,
	atan,
	atan2,
	floor,
	ceil,
	round,
	is_nan,
	is_infinite,
	bit_and,
	bit_or,
	bit_xor,
	bit_not,
	shift_left,
	shift_right,
	wrapping_add,
	wrapping_multiply,
)

// pi is the ratio of the circumference of a circle to its diameter.
pi : Float = 3.141592653589793

// e is the base of the natural logarithm.
e : Float = 2.718281828459045

// infinity is positive infinity.
infinity : Float = 1.0 / 0.0

// nan is 'not a number', such as 0.0 / 0.0. It is equal to no value, not even to itself.
nan : Float = 0.0 / 0.0

// max_int is the greatest 'Int'.
max_int : Int = 9223372036854775807

// min_int is the least 'Int'.
min_int : Int = -9223372036854775807 - 1

// abs returns the distance of the number from zero. 'abs(min_int)' stops the program.
abs =
	  (value : Int) -> Int { abs_int(value) }
	& (value : Float) -> Float { abs_float(value) }

// sign returns -1, 0, or 1, as the number is below, equal to, or above zero. 'nan' has no sign and stops the program.
sign =
	  (value : Int) -> Int { sign_int(value) }
	& (value : Float) -> Int { sign_float(value) }

// min returns the lesser of the two numbers, or 'nan' if one of them is 'nan'.
min =
	  (first : Int, second : Int) -> Int { @if(second < first, second, first) }
	& (first : Float, second : Float) -> Float { min_float(first, second) }

// max returns the greater of the two numbers, or 'nan' if one of them is 'nan'.
max =
	  (first : Int, second : Int) -> Int { @if(second > first, second, first) }
	& (first : Float, second : Float) -> Float { max_float(first, second) }

// clamp returns 'value', moved into the range from 'low' to 'high'. If 'low' is above 'high', it returns 'high'.
clamp =
	  (value : Int, low : Int, high : Int) -> Int { min(max(value, low), high) }
	& (value : Float, low : Float, high : Float) -> Float { min(max(value, low), high) }

// gcd returns the greatest common divisor of the two numbers, which is not negative. It stops the program where that
// does not fit in 'Int', as for 'gcd(min_int, 0)'.
gcd = (first : Int, second : Int) -> Int { @if(second == 0, abs_int(first), gcd(second, first % second)) }

// pow returns 'base' to the power of 'exponent'. For 'Int's, it stops the program if the exponent is negative or the
// result does not fit.
pow =
	  (base : Int, exponent : Int) -> Int {
		@if(exponent >= 0, pow_from(base, exponent, 1), panic("math.pow: the exponent must not be negative."))
	  }
	& (base : Float, exponent : Float) -> Float { pow_float(base, exponent) }

pow_from = (base : Int, exponent : Int, result : Int) -> Int {
	next = @if(exponent % 2 == 0, result, result * base)
	@if(exponent < 2, next, pow_from(base * base, exponent / 2, next))
}

abs_int = (value : Int) -> Int { @if(value < 0, -value, value) }

sign_int = (value : Int) -> Int { @if(value < 0, -1, @if(value == 0, 0, 1)) }

sign_float = (value : Float) -> Int {
	@if(is_nan(value), panic("math.sign: nan has no sign."), @if(value < 0.0, -1, @if(value == 0.0, 0, 1)))
}

abs_float : (value : Float) -> Float = @extern("i_p_abs_float", pure = #True())

// sqrt returns the square root, or 'nan' for a negative number.
sqrt : (value : Float) -> Float = @extern("i_p_sqrt", pure = #True())

// exp returns 'e' to the power of 'value'.
exp : (value : Float) -> Float = @extern("i_p_exp", pure = #True())

// log returns the natural logarithm.
log : (value : Float) -> Float = @extern("i_p_log", pure = #True())

// log2 returns the logarithm to base 2.
log2 : (value : Float) -> Float = @extern("i_p_log2", pure = #True())

// log10 returns the logarithm to base 10.
log10 : (value : Float) -> Float = @extern("i_p_log10", pure = #True())

// sin returns the sine of an angle in radians.
sin : (value : Float) -> Float = @extern("i_p_sin", pure = #True())

// cos returns the cosine of an angle in radians.
cos : (value : Float) -> Float = @extern("i_p_cos", pure = #True())

// tan returns the tangent of an angle in radians.
tan : (value : Float) -> Float = @extern("i_p_tan", pure = #True())

// asin returns the angle in radians whose sine is 'value'.
asin : (value : Float) -> Float = @extern("i_p_asin", pure = #True())

// acos returns the angle in radians whose cosine is 'value'.
acos : (value : Float) -> Float = @extern("i_p_acos", pure = #True())

// atan returns the angle in radians whose tangent is 'value'.
atan : (value : Float) -> Float = @extern("i_p_atan", pure = #True())

// floor returns the greatest whole number that is not above 'value'.
floor : (value : Float) -> Float = @extern("i_p_floor", pure = #True())

// ceil returns the least whole number that is not below 'value'.
ceil : (value : Float) -> Float = @extern("i_p_ceil", pure = #True())

// round returns the nearest whole number. A value halfway between two goes to the even one.
round : (value : Float) -> Float = @extern("i_p_round", pure = #True())

// is_nan reports whether the value is 'nan'.
is_nan : (value : Float) -> Bool = @extern("i_p_is_nan", pure = #True())

// is_infinite reports whether the value is positive or negative infinity.
is_infinite : (value : Float) -> Bool = @extern("i_p_is_infinite", pure = #True())
min_float : (Float, Float) -> Float = @extern("i_p_min_float", pure = #True())
max_float : (Float, Float) -> Float = @extern("i_p_max_float", pure = #True())
pow_float : (Float, Float) -> Float = @extern("i_p_pow_float", pure = #True())

// atan2 returns the angle in radians from the positive x axis to the point ('x', 'y').
atan2 : (Float, Float) -> Float = @extern("i_p_atan2", pure = #True())

// bit_and returns the bits that are set in both numbers.
bit_and : (Int, Int) -> Int = @extern("i_p_bit_and", pure = #True())

// bit_or returns the bits that are set in either number.
bit_or : (Int, Int) -> Int = @extern("i_p_bit_or", pure = #True())

// bit_xor returns the bits that are set in exactly one of the numbers.
bit_xor : (Int, Int) -> Int = @extern("i_p_bit_xor", pure = #True())

// shift_left returns the bits moved to the left by 'places' places, as if by one place at a time, so that 64 places or
// more leave none. It stops the program if 'places' is negative.
shift_left : (Int, Int) -> Int = @extern("i_p_shift_left", pure = #True())

// shift_right returns the bits moved to the right by 'places' places, with zeros from the left, as if by one place at a
// time. It stops the program if 'places' is negative.
shift_right : (Int, Int) -> Int = @extern("i_p_shift_right", pure = #True())

// wrapping_add returns the low 64 bits of the sum.
wrapping_add : (Int, Int) -> Int = @extern("i_p_wrapping_add", pure = #True())

// wrapping_multiply returns the low 64 bits of the product.
wrapping_multiply : (Int, Int) -> Int = @extern("i_p_wrapping_multiply", pure = #True())

// bit_not returns the bits of 'value', each inverted.
bit_not : (Int) -> Int = @extern("i_p_bit_not", pure = #True())
