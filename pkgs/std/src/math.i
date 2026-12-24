// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Numbers. Int arithmetic is checked, so a result outside its range stops the program. 'wrapping_' functions and the
// bit operations use all 64 bits.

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
	power,
	sqrt,
	pow,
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

--- C#
using System;

public static long AbsInt(long value) => Math.Abs(value);

public static double AbsFloat(double value) => Math.Abs(value);

public static long SignInt(long value) => Math.Sign(value);

public static long SignFloat(double value) => Math.Sign(value);

public static double Sqrt(double value) => Math.Sqrt(value);

public static double Pow(double value, double exponent) => Math.Pow(value, exponent);

public static double Exp(double value) => Math.Exp(value);

// The natural logarithm.
public static double Log(double value) => Math.Log(value);

public static double Log2(double value) => Math.Log2(value);

public static double Log10(double value) => Math.Log10(value);

public static double Sin(double value) => Math.Sin(value);

public static double Cos(double value) => Math.Cos(value);

public static double Tan(double value) => Math.Tan(value);

public static double Asin(double value) => Math.Asin(value);

public static double Acos(double value) => Math.Acos(value);

public static double Atan(double value) => Math.Atan(value);

public static double Atan2(double y, double x) => Math.Atan2(y, x);

public static double Floor(double value) => Math.Floor(value);

public static double Ceil(double value) => Math.Ceiling(value);

// The nearest integer. A value halfway between two integers goes to the even one.
public static double Round(double value) => Math.Round(value);

public static bool IsNan(double value) => double.IsNaN(value);

public static bool IsInfinite(double value) => double.IsInfinity(value);

public static long BitAnd(long a, long b) => a & b;

public static long BitOr(long a, long b) => a | b;

public static long BitXor(long a, long b) => a ^ b;

public static long BitNot(long value) => ~value;

public static long ShiftLeft(long value, long places) => value << (int)places;

// Shifts in zeros from the left.
public static long ShiftRight(long value, long places) => value >>> (int)places;

// The low 64 bits of the sum.
public static long WrappingAdd(long a, long b) => unchecked(a + b);

// The low 64 bits of the product.
public static long WrappingMultiply(long a, long b) => unchecked(a * b);

--- i
pi : Float = 3.141592653589793

e : Float = 2.718281828459045

infinity : Float = 1.0 / 0.0

nan : Float = 0.0 / 0.0

max_int : Int = 9223372036854775807

min_int : Int = -9223372036854775807 - 1

// The distance from zero. 'abs(min_int)' stops the program.
abs = (value : Int) -> Int { abs_int(value) } & (value : Float) -> Float { abs_float(value) }

// -1, 0, or 1.
sign = (value : Int) -> Int { sign_int(value) } & (value : Float) -> Int { sign_float(value) }

// The lesser of two values.
min =
	  (a : Int, b : Int) -> Int { b < a |> (#True()) { b } & (#False()) { a } }
	& (a : Float, b : Float) -> Float { b < a |> (#True()) { b } & (#False()) { a } }

// The greater of two values.
max =
	  (a : Int, b : Int) -> Int { b > a |> (#True()) { b } & (#False()) { a } }
	& (a : Float, b : Float) -> Float { b > a |> (#True()) { b } & (#False()) { a } }

// The value, moved into the range from 'low' to 'high'.
clamp =
	  (value : Int, low : Int, high : Int) -> Int { min(max(value, low), high) }
	& (value : Float, low : Float, high : Float) -> Float { min(max(value, low), high) }

// The greatest common divisor, which is not negative.
gcd = (a : Int, b : Int) -> Int {
	b == 0 |> (#True()) { abs_int(a) } & (#False()) { gcd(b, a % b) }
}

// 'base' to the power of 'exponent', which must not be negative.
power = (base : Int, exponent : Int) -> Int {
	exponent >= 0
	|> (#True()) { power_from(base, exponent, 1) }
	 & (#False()) { panic("math.power: the exponent must not be negative.") }
}

power_from = (base : Int, exponent : Int, result : Int) -> Int {
	exponent == 0 |> (#True()) { result } & (#False()) {
		next = exponent % 2 == 0 |> (#True()) { result } & (#False()) { result * base }
		exponent / 2 == 0 |> (#True()) { next } & (#False()) { power_from(base * base, exponent / 2, next) }
	}
}
