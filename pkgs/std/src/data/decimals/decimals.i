// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The type of a decimal number and its operations, which 'std/data/decimals' exports. Not for other packages: import
// 'std/data/decimals'.

(
	std/collections/arrays,
	(if, show) = std/core,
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

Parts = (Int, Int, String)

parsed : (String) -> Array[Parts] = @extern("i_p_decimal_parse", pure = #True())
whole : (Parts) -> Array[Int] = @extern("i_p_decimal_int", pure = #True())
nearest_float : (Parts) -> Float = @extern("i_p_decimal_float", pure = #True())
plain_text : (Parts) -> String = @extern("i_p_decimal_text", pure = #True())
fixed_text : (Parts, Int, Int) -> String = @extern("i_p_decimal_format", pure = #True())
sum_of : (Parts, Parts) -> Parts = @extern("i_p_decimal_add", pure = #True())
difference : (Parts, Parts) -> Parts = @extern("i_p_decimal_subtract", pure = #True())
product : (Parts, Parts) -> Parts = @extern("i_p_decimal_multiply", pure = #True())
quotient : (Parts, Parts, Int, Int) -> Parts = @extern("i_p_decimal_divide", pure = #True())
rounded : (Parts, Int, Int) -> Parts = @extern("i_p_decimal_round", pure = #True())

// parse returns the number that a text writes, such as "12.50", "-3", or "1.5e3", or '#None' if it writes none. Spaces
// and separators of thousands are not a part of a number, and a number with more than 200,000 digits, or with an
// exponent beyond 200,000, is not read.
parse = (text : String) -> Option[#Decimal] { options.map(arrays.first(parsed(text)), from_parts) }

// of returns the number that 'text' writes, as 'parse' reads it, such as 'decimals.of("12.50")'. It stops the program
// if the text writes none.
of = (text : String) -> #Decimal {
	parse(text)
	|> (#Some(number)) { number }
	 & (#None()) { panic("decimals.of: '" <> text <> "' is not a decimal number.") }
}

// from_int returns the decimal of a whole number.
from_int = (number : Int) -> #Decimal { of(show(number)) }

// to_int returns the number as an 'Int', or '#None' if it has a fraction or an 'Int' cannot hold it.
to_int = (value : #Decimal) -> Option[Int] { arrays.first(whole(parts(value))) }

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
negate = (value : #Decimal) -> #Decimal { subtract(from_int(0), value) }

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
sum = (values : Array[#Decimal]) -> #Decimal { arrays.fold(values, from_int(0), add) }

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
