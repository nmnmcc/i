// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Numbers. Int arithmetic is checked, so a result outside its range stops the program. 'wrapping_' functions and the
// bit operations use all 64 bits.

(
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

--- csharp pure
using System;
using I.Runtime;

public static long AbsInt(long value) => Math.Abs(value);

public static double AbsFloat(double value) => Math.Abs(value);

public static long SignInt(long value) => Math.Sign(value);

public static long SignFloat(double value) => Math.Sign(value);

public static double MinFloat(double first, double second) => Math.Min(first, second);

public static double MaxFloat(double first, double second) => Math.Max(first, second);

public static double Sqrt(double value) => Math.Sqrt(value);

public static double PowFloat(double value, double exponent) => Math.Pow(value, exponent);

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

public static long BitAnd(long first, long second) => first & second;

public static long BitOr(long first, long second) => first | second;

public static long BitXor(long first, long second) => first ^ second;

public static long BitNot(long value) => ~value;

// The bits moved to the left by a number of places, as if by one place at a time.
public static long ShiftLeft(long value, long places) => Places(places) < 64 ? value << (int)places : 0;

// The bits moved to the right by a number of places, with zeros from the left.
public static long ShiftRight(long value, long places) => Places(places) < 64 ? value >>> (int)places : 0;

private static long Places(long places) =>
    places >= 0 ? places : throw new ProgramStoppedException("math: the number of places must not be negative.");

// The low 64 bits of the sum.
public static long WrappingAdd(long first, long second) => unchecked(first + second);

// The low 64 bits of the product.
public static long WrappingMultiply(long first, long second) => unchecked(first * second);

--- i
pi : Float = 3.141592653589793

e : Float = 2.718281828459045

infinity : Float = 1.0 / 0.0

nan : Float = 0.0 / 0.0

max_int : Int = 9223372036854775807

min_int : Int = -9223372036854775807 - 1

// The distance from zero. 'abs(min_int)' stops the program.
abs = (value : Int) -> Int { abs_int(value) } & (value : Float) -> Float { abs_float(value) }

// -1, 0, or 1. 'nan' has no sign and stops the program.
sign = (value : Int) -> Int { sign_int(value) } & (value : Float) -> Int { sign_float(value) }

// The lesser of two values. It is 'nan' if one of them is.
min =
	  (first : Int, second : Int) -> Int { second < first |> (#True()) { second } & (#False()) { first } }
	& (first : Float, second : Float) -> Float { min_float(first, second) }

// The greater of two values. It is 'nan' if one of them is.
max =
	  (first : Int, second : Int) -> Int { second > first |> (#True()) { second } & (#False()) { first } }
	& (first : Float, second : Float) -> Float { max_float(first, second) }

// The value, moved into the range from 'low' to 'high'.
clamp =
	  (value : Int, low : Int, high : Int) -> Int { min(max(value, low), high) }
	& (value : Float, low : Float, high : Float) -> Float { min(max(value, low), high) }

// The greatest common divisor, which is not negative.
gcd = (first : Int, second : Int) -> Int {
	second == 0 |> (#True()) { abs_int(first) } & (#False()) { gcd(second, first % second) }
}

// 'base' to the power of 'exponent'. An 'Int' exponent must not be negative.
pow =
	  (base : Int, exponent : Int) -> Int {
		exponent >= 0
		|> (#True()) { pow_from(base, exponent, 1) }
		 & (#False()) { panic("math.pow: the exponent must not be negative.") }
	  }
	& (base : Float, exponent : Float) -> Float { pow_float(base, exponent) }

pow_from = (base : Int, exponent : Int, result : Int) -> Int {
	exponent == 0 |> (#True()) { result } & (#False()) {
		next = exponent % 2 == 0 |> (#True()) { result } & (#False()) { result * base }
		exponent / 2 == 0 |> (#True()) { next } & (#False()) { pow_from(base * base, exponent / 2, next) }
	}
}
