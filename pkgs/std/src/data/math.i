// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Numbers. Int arithmetic is checked, so a result outside its range stops the program. 'wrapping_' functions and the
// bit operations use all 64 bits.
//
//     area = math.pi * math.pow(radius, 2.0)
//     page = math.clamp(requested, 1, pages)

(
	(if) = std/core,
	(csharp) = std/languages,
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

--- csharp pure
using System;
using I.Runtime;

public static long AbsInt(long value) => Math.Abs(value);

public static double AbsFloat(double value) => Math.Abs(value);

public static long SignInt(long value) => Math.Sign(value);

public static long SignFloat(double value) => Math.Sign(value);

public static double MinFloat(double first, double second) => Math.Min(first, second);

public static double MaxFloat(double first, double second) => Math.Max(first, second);

// sqrt returns the square root, or 'nan' for a negative number.
public static double Sqrt(double value) => Math.Sqrt(value);

public static double PowFloat(double value, double exponent) => Math.Pow(value, exponent);

// exp returns 'e' to the power of 'value'.
public static double Exp(double value) => Math.Exp(value);

// log returns the natural logarithm.
public static double Log(double value) => Math.Log(value);

// log2 returns the logarithm to base 2.
public static double Log2(double value) => Math.Log2(value);

// log10 returns the logarithm to base 10.
public static double Log10(double value) => Math.Log10(value);

// sin returns the sine of an angle in radians.
public static double Sin(double value) => Math.Sin(value);

// cos returns the cosine of an angle in radians.
public static double Cos(double value) => Math.Cos(value);

// tan returns the tangent of an angle in radians.
public static double Tan(double value) => Math.Tan(value);

// asin returns the angle in radians whose sine is 'value'.
public static double Asin(double value) => Math.Asin(value);

// acos returns the angle in radians whose cosine is 'value'.
public static double Acos(double value) => Math.Acos(value);

// atan returns the angle in radians whose tangent is 'value'.
public static double Atan(double value) => Math.Atan(value);

// atan2 returns the angle in radians from the positive x axis to the point ('x', 'y').
public static double Atan2(double y, double x) => Math.Atan2(y, x);

// floor returns the greatest whole number that is not above 'value'.
public static double Floor(double value) => Math.Floor(value);

// ceil returns the least whole number that is not below 'value'.
public static double Ceil(double value) => Math.Ceiling(value);

// round returns the nearest whole number. A value halfway between two goes to the even one.
public static double Round(double value) => Math.Round(value);

// is_nan reports whether the value is 'nan'.
public static bool IsNan(double value) => double.IsNaN(value);

// is_infinite reports whether the value is positive or negative infinity.
public static bool IsInfinite(double value) => double.IsInfinity(value);

// bit_and returns the bits that are set in both numbers.
public static long BitAnd(long first, long second) => first & second;

// bit_or returns the bits that are set in either number.
public static long BitOr(long first, long second) => first | second;

// bit_xor returns the bits that are set in exactly one of the numbers.
public static long BitXor(long first, long second) => first ^ second;

// bit_not returns the bits of 'value', each inverted.
public static long BitNot(long value) => ~value;

// shift_left returns the bits moved to the left by 'places' places, as if by one place at a time, so that 64 places or
// more leave none. It stops the program if 'places' is negative.
public static long ShiftLeft(long value, long places) => CheckedPlaces(places, "shift_left") < 64 ? value << (int)places : 0;

// shift_right returns the bits moved to the right by 'places' places, with zeros from the left, as if by one place at a
// time. It stops the program if 'places' is negative.
public static long ShiftRight(long value, long places) =>
    CheckedPlaces(places, "shift_right") < 64 ? value >>> (int)places : 0;

private static long CheckedPlaces(long places, string function) =>
    places >= 0 ? places : throw new ProgramStoppedException($"math.{function}: the number of places must not be negative.");

// wrapping_add returns the low 64 bits of the sum.
public static long WrappingAdd(long first, long second) => unchecked(first + second);

// wrapping_multiply returns the low 64 bits of the product.
public static long WrappingMultiply(long first, long second) => unchecked(first * second);
