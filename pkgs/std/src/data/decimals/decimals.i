// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The part of 'std/data/decimals' that 'std/data/schemas' needs as well: the type and its operations. It cannot be in
// 'std/data/decimals', whose schema needs 'std/data/schemas'. It has the name of that module, which is what messages call
// its type.

(
	std/collections/arrays,
	(show) = std/core,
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

// A decimal number, which has every digit that is written: there is no rounding but where 'divide' and 'round' say so.
// Its parts are its sign, the power of ten above its first digit, and its digits without zeros at the end, written so
// that the parts order as the numbers do. So '==', 'compare', sorting, and maps need nothing of their own: of a negative
// number the power is negated, each digit is 9 minus the digit, and ':', which follows '9', ends them.
#Decimal = (Int, Int, String)

// How 'round' and 'divide' round: to the nearest number with the places, and from a half away from zero ('#HalfUp') or
// to the even one of the two ('#HalfEven'); or to the one toward zero ('#Down'), toward minus infinity ('#Floor'), or
// toward plus infinity ('#Ceiling').
#HalfUp = ()
#HalfEven = ()
#Down = ()
#Floor = ()
#Ceiling = ()
Rounding = #HalfUp | #HalfEven | #Down | #Floor | #Ceiling

--- csharp pure
using System;
using System.Collections.Immutable;
using System.Globalization;
using System.Numerics;
using System.Threading.Tasks;

// The most digits that a number can have before or after the point, so that a short text cannot take all the memory.
private const int Range = 200_000;

private static readonly BigInteger Ten = 10;

public static Option<(long, long, string)> Parsed(string text)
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
    if (digits.Length > Range || Math.Abs(exponent) > Range) return new None();
    exponent -= fraction.Length;
    var coefficient = BigInteger.Parse(digits, CultureInfo.InvariantCulture);
    return new Some<(long, long, string)>(Encoded(negative ? -coefficient : coefficient, exponent));
}

public static (long, long, string) FromInteger(long number) => Encoded(number, 0);

public static Option<long> Whole((long, long, string) value)
{
    var (coefficient, exponent) = Decoded(value);
    // The last digit of a number with a fraction is not zero.
    if (exponent < 0 || exponent > 19) return new None();
    var whole = coefficient * BigInteger.Pow(Ten, (int)exponent);
    return whole < long.MinValue || whole > long.MaxValue ? new None() : new Some<long>((long)whole);
}

public static double Nearest((long, long, string) value) => double.Parse(Written(value), CultureInfo.InvariantCulture);

public static string Written((long, long, string) value)
{
    var (sign, first, digits) = value;
    if (sign == 0) return "0";
    if (sign < 0) (digits, first) = (Complement(digits[..^1]), -first);
    var minus = sign < 0 ? "-" : "";
    if (first <= 0) return minus + "0." + new string('0', (int)-first) + digits;
    if (first >= digits.Length) return minus + digits + new string('0', (int)(first - digits.Length));
    return minus + digits[..(int)first] + "." + digits[(int)first..];
}

public static string Formatted((long, long, string) value, long places, long rounding)
{
    var text = Written(Rounded(value, places, rounding));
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
    var shift = i - j + Places(places);
    if (shift >= 0) x *= Power(shift);
    else y *= Power(-shift);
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
    var dropped = -Places(places) - exponent;
    if (dropped <= 0) return value;
    return Encoded(Divided(coefficient, Power(dropped), rounding), -places);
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

private static long Places(long places) =>
    places >= -Range && places <= Range ? places : throw new InvalidOperationException("decimal: there are too many places.");

private static BigInteger Power(long exponent) => BigInteger.Pow(Ten, checked((int)exponent));

private static (BigInteger, BigInteger, long) Aligned((BigInteger, long) a, (BigInteger, long) b)
{
    var (x, i) = a;
    var (y, j) = b;
    var exponent = Math.Min(i, j);
    return (x * Power(i - exponent), y * Power(j - exponent), exponent);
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

// The number that a text writes, such as "12.50", "-3", or "1.5e3", if it writes one. Spaces and separators of
// thousands are not a part of a number.
parse = (text : String) -> Option[#Decimal] {
	parsed(text)
	|> (#Some(found)) { #Some(made(found)) }
	 & (#None()) { #None() }
}

// The number that a text writes, such as 'decimals.of("12.50")'. A text that writes none stops the program.
of = (text : String) -> #Decimal {
	parse(text)
	|> (#Some(found)) { found }
	 & (#None()) { panic("decimals.of: " <> show(text) <> " is not a decimal number.") }
}

from_int = (number : Int) -> #Decimal { made(from_integer(number)) }

// The number as an 'Int', if it has no fraction and an 'Int' can hold it.
to_int = (value : #Decimal) -> Option[Int] { whole(parts(value)) }

// The nearest 'Float', which loses the digits that it cannot hold.
to_float = (value : #Decimal) -> Float { nearest(parts(value)) }

// The number with all its digits and without an exponent, such as "-0.5" or "1500".
to_text = (value : #Decimal) -> String { written(parts(value)) }

// The number rounded to this many places, with zeros up to them, such as "12.50".
format = (value : #Decimal, places : Int, rounding : Rounding = #HalfUp()) -> String {
	formatted(parts(value), places, code(rounding))
}

add = (first : #Decimal, second : #Decimal) -> #Decimal { made(sum_of(parts(first), parts(second))) }

subtract = (first : #Decimal, second : #Decimal) -> #Decimal { made(difference(parts(first), parts(second))) }

multiply = (first : #Decimal, second : #Decimal) -> #Decimal { made(product(parts(first), parts(second))) }

// The quotient rounded to this many places. Dividing by zero stops the program.
divide = (dividend : #Decimal, divisor : #Decimal, places : Int, rounding : Rounding = #HalfUp()) -> #Decimal {
	made(quotient(parts(dividend), parts(divisor), places, code(rounding)))
}

negate = (value : #Decimal) -> #Decimal { made(opposite(parts(value))) }

abs = (value : #Decimal) -> #Decimal { sign(value) < 0 |> (#True()) { negate(value) } & (#False()) { value } }

// -1, 0, or 1, as the number is below, equal to, or above zero.
sign = (#Decimal(sign, _, _)) -> Int { sign }

// The number rounded to this many places after the point. Negative places round to tens, hundreds, and so on.
round = (value : #Decimal, places : Int = 0, rounding : Rounding = #HalfUp()) -> #Decimal {
	made(rounded(parts(value), places, code(rounding)))
}

// The sum of the numbers, which is zero for none.
sum = (values : Array[#Decimal]) -> #Decimal {
	made(total(arrays.map(values, parts)))
}

// What 'show' writes for a number.
to_source = (value : #Decimal) -> String { "decimals.of(" <> show(to_text(value)) <> ")" }

parts = (#Decimal(sign, power, digits)) -> (Int, Int, String) { (sign, power, digits) }

made = (found : (Int, Int, String)) -> #Decimal { #Decimal(found.0, found.1, found.2) }

code = (rounding : Rounding) -> Int {
	rounding
	|> (#HalfUp()) { 0 }
	 & (#HalfEven()) { 1 }
	 & (#Down()) { 2 }
	 & (#Floor()) { 3 }
	 & (#Ceiling()) { 4 }
}
