// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The type of a decimal number and its operations, which 'std/data/decimals' exports. Not for other packages: import
// 'std/data/decimals'.

(
	std/collections/arrays,
	(if, show) = std/core,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
)

(
	#Decimal,
	Rounding,
	#HalfUp(..),
	#HalfEven(..),
	#Down(..),
	#Floor(..),
	#Ceiling(..),
	parse,
	of,
	from_int,
	to_int,
	to_float,
	to_text,
	format,
	add,
	subtract,
	multiply,
	divide,
	negate,
	abs,
	sign,
	round,
	sum,
)

// 'std/data/schemas' needs these as well, so they cannot be in 'std/data/decimals', whose schema needs
// 'std/data/schemas'. The module has the name of that one, which is what messages call its type.

// The keys of a '#Decimal' are its sign, the power of ten above its first digit, and its digits without zeros at the
// end, written so that the keys order as the numbers do: of a negative number the power is negated, each digit is 9
// minus the digit, and ':', which follows '9', ends them. So '==', 'compare', sorting, and maps need nothing of their
// own.

// A #Decimal is a decimal number with every digit that is written: there is no rounding but where 'divide' and 'round'
// say so.
#Decimal = (Int, Int, String)

// Rounding is how 'round' and 'divide' round: to the nearest number with the places, and from a half away from zero
// ('#HalfUp') or to the even one of the two ('#HalfEven'); or to the one toward zero ('#Down'), toward minus infinity
// ('#Floor'), or toward plus infinity ('#Ceiling').
Rounding = #HalfUp | #HalfEven | #Down | #Floor | #Ceiling

#HalfUp = ()
#HalfEven = ()
#Down = ()
#Floor = ()
#Ceiling = ()

--- csharp pure
using System;
using System.Collections.Immutable;
using System.Globalization;
using System.Numerics;

// The most digits that a number can have before or after the point, so that a short text cannot take all the memory.
private const int MaxDigits = 200_000;

private static readonly BigInteger Ten = 10;

public static Option<(long, long, string)> ParseParts(string text)
{
    var at = 0;
    var negative = false;
    if (at < text.Length && text[at] is '+' or '-') negative = text[at++] == '-';
    var start = at;
    while (at < text.Length && char.IsAsciiDigit(text[at])) at++;
    var whole = text[start..at];
    var fraction = "";
    if (at < text.Length && text[at] == '.')
    {
        var from = ++at;
        while (at < text.Length && char.IsAsciiDigit(text[at])) at++;
        fraction = text[from..at];
    }
    if (whole.Length + fraction.Length == 0) return new None();
    long exponent = 0;
    if (at < text.Length && text[at] is 'e' or 'E')
    {
        if (!long.TryParse(text.AsSpan(at + 1), NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out exponent)) return new None();
        at = text.Length;
    }
    if (at != text.Length) return new None();
    var digits = (whole + fraction).TrimStart('0');
    if (digits.Length == 0) return new Some<(long, long, string)>((0, 0, ""));
    if (digits.Length > MaxDigits || Math.Abs(exponent) > MaxDigits) return new None();
    exponent -= fraction.Length;
    var coefficient = BigInteger.Parse(digits, CultureInfo.InvariantCulture);
    return new Some<(long, long, string)>(Encoded(negative ? -coefficient : coefficient, exponent));
}

public static (long, long, string) FromInteger(long number) => Encoded(number, 0);

public static Option<long> ToWhole((long, long, string) value)
{
    var (coefficient, exponent) = Decoded(value);
    // The last digit of a number with a fraction is not zero.
    if (exponent < 0 || exponent > 19) return new None();
    var whole = coefficient * BigInteger.Pow(Ten, (int)exponent);
    return whole < long.MinValue || whole > long.MaxValue ? new None() : new Some<long>((long)whole);
}

public static double NearestFloat((long, long, string) value) => double.Parse(PlainText(value), CultureInfo.InvariantCulture);

public static string PlainText((long, long, string) value)
{
    var (sign, first, digits) = value;
    if (sign == 0) return "0";
    if (sign < 0) (digits, first) = (Complement(digits[..^1]), -first);
    var minus = sign < 0 ? "-" : "";
    if (first <= 0) return minus + "0." + new string('0', (int)-first) + digits;
    if (first >= digits.Length) return minus + digits + new string('0', (int)(first - digits.Length));
    return minus + digits[..(int)first] + "." + digits[(int)first..];
}

public static string FixedText((long, long, string) value, long places, long rounding)
{
    CheckPlaces(places, "format");
    var text = PlainText(Rounded(value, places, rounding));
    if (places <= 0) return text;
    var point = text.IndexOf('.');
    var written = point < 0 ? 0 : text.Length - point - 1;
    return text + (point < 0 ? "." : "") + new string('0', (int)(places - written));
}

public static (long, long, string) SumOf((long, long, string) a, (long, long, string) b)
{
    var (x, y, exponent) = Aligned(Decoded(a), Decoded(b));
    return Encoded(x + y, exponent);
}

public static (long, long, string) Difference((long, long, string) a, (long, long, string) b)
{
    var (x, y, exponent) = Aligned(Decoded(a), Decoded(b));
    return Encoded(x - y, exponent);
}

public static (long, long, string) Product((long, long, string) a, (long, long, string) b)
{
    var (x, i) = Decoded(a);
    var (y, j) = Decoded(b);
    return Encoded(x * y, i + j);
}

public static (long, long, string) Quotient((long, long, string) a, (long, long, string) b, long places, long rounding)
{
    var (x, i) = Decoded(a);
    var (y, j) = Decoded(b);
    if (y.IsZero) throw new InvalidOperationException("decimals.divide: division by zero.");
    // The quotient with the places is 'x / y' times this power of ten, as a whole number.
    CheckPlaces(places, "divide");
    var shift = i - j + places;
    if (shift >= 0) x *= PowerOfTen(shift);
    else y *= PowerOfTen(-shift);
    return Encoded(Divided(x, y, rounding), -places);
}

public static (long, long, string) Opposite((long, long, string) value)
{
    var (coefficient, exponent) = Decoded(value);
    return Encoded(-coefficient, exponent);
}

public static (long, long, string) Rounded((long, long, string) value, long places, long rounding)
{
    var (coefficient, exponent) = Decoded(value);
    CheckPlaces(places, "round");
    var dropped = -places - exponent;
    if (dropped <= 0) return value;
    return Encoded(Divided(coefficient, PowerOfTen(dropped), rounding), -places);
}

public static (long, long, string) Total(ImmutableArray<(long, long, string)> values)
{
    var sum = BigInteger.Zero;
    long exponent = 0;
    foreach (var value in values)
    {
        var (x, y, common) = Aligned((sum, exponent), Decoded(value));
        (sum, exponent) = (x + y, common);
    }
    return Encoded(sum, exponent);
}

// Stops the program if 'places' is beyond 'MaxDigits', in the name of the function 'decimals.<function>'.
private static void CheckPlaces(long places, string function)
{
    if (places < -MaxDigits || places > MaxDigits)
        throw new InvalidOperationException($"decimals.{function}: there are too many places.");
}

private static BigInteger PowerOfTen(long exponent) => BigInteger.Pow(Ten, checked((int)exponent));

private static (BigInteger, BigInteger, long) Aligned((BigInteger, long) a, (BigInteger, long) b)
{
    var (x, i) = a;
    var (y, j) = b;
    var exponent = Math.Min(i, j);
    return (x * PowerOfTen(i - exponent), y * PowerOfTen(j - exponent), exponent);
}

// 'n / d' rounded to a whole number as 'rounding' says: 0 to 4 for the cases of 'Rounding' in their order.
private static BigInteger Divided(BigInteger n, BigInteger d, long rounding)
{
    if (d.Sign < 0) (n, d) = (-n, -d);
    var quotient = BigInteger.DivRem(n, d, out var rest);
    if (rest.IsZero) return quotient;
    // 'quotient' is the one toward zero, and 'away' the step to the one on the other side.
    var away = n.Sign;
    var half = (BigInteger.Abs(rest) * 2).CompareTo(d);
    var further = rounding switch
    {
        0 => half >= 0,
        1 => half > 0 || half == 0 && !quotient.IsEven,
        2 => false,
        3 => away < 0,
        _ => away > 0,
    };
    return further ? quotient + away : quotient;
}

private static (long, long, string) Encoded(BigInteger coefficient, long exponent)
{
    if (coefficient.IsZero) return (0, 0, "");
    var digits = BigInteger.Abs(coefficient).ToString(CultureInfo.InvariantCulture);
    var first = exponent + digits.Length;
    digits = digits.TrimEnd('0');
    return coefficient.Sign > 0 ? (1, first, digits) : (-1, -first, Complement(digits) + ":");
}

private static (BigInteger, long) Decoded((long, long, string) value)
{
    var (sign, first, digits) = value;
    if (sign == 0) return (BigInteger.Zero, 0);
    if (sign < 0) (digits, first) = (Complement(digits[..^1]), -first);
    var coefficient = BigInteger.Parse(digits, CultureInfo.InvariantCulture);
    return (sign < 0 ? -coefficient : coefficient, first - digits.Length);
}

private static string Complement(string digits) =>
    string.Create(digits.Length, digits, static (span, digits) =>
    {
        for (var i = 0; i < digits.Length; i++) span[i] = (char)('0' + '9' - digits[i]);
    });

--- i

// parse returns the number that a text writes, such as "12.50", "-3", or "1.5e3", or '#None' if it writes none. Spaces
// and separators of thousands are not a part of a number, and a number with more than 200,000 digits, or with an
// exponent beyond 200,000, is not read.
parse = (text : String) -> Option[#Decimal] { options.map(parse_parts(text), from_parts) }

// of returns the number that 'text' writes, as 'parse' reads it, such as 'decimals.of("12.50")'. It stops the program
// if the text writes none.
of = (text : String) -> #Decimal {
	parse(text)
	|> (#Some(number)) { number }
	 & (#None()) { panic("decimals.of: '" <> text <> "' is not a decimal number.") }
}

// from_int returns the decimal of a whole number.
from_int = (number : Int) -> #Decimal { from_parts(from_integer(number)) }

// to_int returns the number as an 'Int', or '#None' if it has a fraction or an 'Int' cannot hold it.
to_int = (value : #Decimal) -> Option[Int] { to_whole(parts(value)) }

// to_float returns the nearest 'Float', which loses the digits that it cannot hold.
to_float = (value : #Decimal) -> Float { nearest_float(parts(value)) }

// to_text returns the number with all its digits and without an exponent, such as "-0.5" or "1500".
to_text = (value : #Decimal) -> String { plain_text(parts(value)) }

// format returns the number rounded to 'places' places after the point, with zeros up to them, such as "12.50".
// Negative places round to tens, hundreds, and so on. It stops the program if there are more than 200,000 places.
format = (value : #Decimal, places : Int, rounding : Rounding = #HalfUp()) -> String {
	fixed_text(parts(value), places, code_of(rounding))
}

// add returns the exact sum of the numbers.
add = (first : #Decimal, second : #Decimal) -> #Decimal { from_parts(sum_of(parts(first), parts(second))) }

// subtract returns 'first' minus 'second', exactly.
subtract = (first : #Decimal, second : #Decimal) -> #Decimal { from_parts(difference(parts(first), parts(second))) }

// multiply returns the exact product of the numbers.
multiply = (first : #Decimal, second : #Decimal) -> #Decimal { from_parts(product(parts(first), parts(second))) }

// divide returns the quotient rounded to 'places' places. It stops the program if the divisor is zero, or if there are
// more than 200,000 places.
divide = (dividend : #Decimal, divisor : #Decimal, places : Int, rounding : Rounding = #HalfUp()) -> #Decimal {
	from_parts(quotient(parts(dividend), parts(divisor), places, code_of(rounding)))
}

// negate returns the number with the other sign.
negate = (value : #Decimal) -> #Decimal { from_parts(opposite(parts(value))) }

// abs returns the number without its sign.
abs = (value : #Decimal) -> #Decimal { @if(sign(value) < 0, negate(value), value) }

// sign returns -1, 0, or 1, as the number is below, equal to, or above zero.
sign = (#Decimal(sign, _, _)) -> Int { sign }

// round returns the number rounded to 'places' places after the point. Negative places round to tens, hundreds, and so
// on. It stops the program if there are more than 200,000 places.
round = (value : #Decimal, places : Int = 0, rounding : Rounding = #HalfUp()) -> #Decimal {
	from_parts(rounded(parts(value), places, code_of(rounding)))
}

// sum returns the exact sum of the numbers, which is zero for none.
sum = (values : Array[#Decimal]) -> #Decimal { from_parts(total(arrays.map(values, parts))) }

// to_source is what 'show' writes for a number.
to_source = (value : #Decimal) -> String { "decimals.of(" <> show(to_text(value)) <> ")" }

parts = (#Decimal(sign, power, digits)) -> (Int, Int, String) { (sign, power, digits) }

from_parts = (values : (Int, Int, String)) -> #Decimal { #Decimal(..values) }

code_of : (Rounding) -> Int =
	  (#HalfUp()) { 0 }
	& (#HalfEven()) { 1 }
	& (#Down()) { 2 }
	& (#Floor()) { 3 }
	& (#Ceiling()) { 4 }
