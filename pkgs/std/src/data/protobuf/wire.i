// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The wire representation of individual fields, shared by the schema encoder and protocol exporters.

(
	(Bytes) = std/data/bytes,
)

(
	varint,
	four_bytes,
	eight_bytes,
	tagged,
	bits_of,
)

// varint encodes an integer in groups of seven bits, least significant first.
varint : (Int) -> Bytes = @extern("i_p_varint", pure = #True())
// four_bytes writes the low 32 bits, least significant byte first.
four_bytes : (Int) -> Bytes = @extern("i_p_four_bytes", pure = #True())
// eight_bytes writes a 64-bit integer, least significant byte first.
eight_bytes : (Int) -> Bytes = @extern("i_p_eight_bytes", pure = #True())
// tagged adds a field number, wire type, and for wire type 2 the length of the value.
tagged : (Int, Int, Bytes) -> Bytes = @extern("i_p_tagged", pure = #True())
// bits_of returns the 64 bits of a floating-point number.
bits_of : (Float) -> Int = @extern("i_n_float_bits", pure = #True(), plain = #True())
