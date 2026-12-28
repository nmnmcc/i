// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Decimal numbers, for money and whatever else must keep every digit. A 'Float' is binary, and holds 0.1 only nearly.
//
//     price = decimals.of("19.99")
//     total = decimals.multiply(price, decimals.from_int(3)) // 59.97
//     text = decimals.format(total, 2)                       // "59.97"
//
// A decimal has as many digits as it needs: adding, subtracting, and multiplying are exact, and 'divide' and 'round'
// say how they round. '==', 'compare', 'arrays.sort', maps, and sets treat decimals as the numbers that they are, so
// '1.50' is '1.5'; 'format' writes the zeros that a text needs.

(
	(
		#Ceiling,
		#Decimal,
		#Down,
		#Floor,
		#HalfEven,
		#HalfUp,
		Rounding,
		abs,
		add,
		divide,
		format,
		from_int,
		multiply,
		negate,
		of,
		parse,
		round,
		sign,
		subtract,
		sum,
		to_float,
		to_int,
		to_text,
	) = std/data/decimals/decimals,
	std/data/schemas,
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
	schema,
)

// schema describes a decimal as a text, such as "12.50", which keeps the digits that a number of JSON would lose.
schema = schemas.decimal
