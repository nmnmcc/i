// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Bytes: an immutable sequence of bytes, such as the content of a file or of a message. Unlike an array of integers,
// it takes one byte of memory for each byte, and a part of it shares its memory, so 'slice' takes constant time.
//
//     is_png = bytes.starts_with(files.read_bytes("photo"), bytes.from_array(arrays.of(137, 80, 78, 71)))
//
// Text in UTF-8, Base64, and hexadecimal are in 'std/data/encoding'.
// A C function can read the bytes directly for as long as it keeps the value.

(
	std/collections/arrays,
	(if) = std/core,
	(#None, #Some, Option) = std/options,
)

(
	Bytes,
	empty,
	from_array,
	to_array,
	length,
	at,
	slice,
	skip,
	concat,
	index_of,
	starts_with,
	is_empty,
	get,
	take,
)

// empty returns a sequence without bytes.
empty = () -> Bytes { from_array(arrays.of()) }

// skip returns what follows the first 'count' bytes.
skip = (data : Bytes, count : Int) -> Bytes { @if(count <= 0, data, slice(data, count, length(data))) }

// index_of returns where 'part' first starts at or after the index 'from', or '#None' if it does not.
index_of = (data : Bytes, part : Bytes, from : Int) -> Option[Int] {
	find(data, part, from) |> (-1) { #None() } & (index) { #Some(index) }
}

// starts_with reports whether the bytes begin with 'prefix'.
starts_with = (data : Bytes, prefix : Bytes) -> Bool { take(data, length(prefix)) == prefix }

// from_array returns the bytes whose values are the integers, which are each from 0 to 255. It stops the program for
// another integer.
from_array : (values : Array[Int]) -> Bytes = @extern("i_p_bytes_of", pure = #True())

// to_array returns the values of the bytes, each from 0 to 255.
to_array : (data : Bytes) -> Array[Int] = @extern("i_p_bytes_to_array", pure = #True())

// length returns the number of bytes.
length : (data : Bytes) -> Int = @extern("i_n_bytes_length", pure = #True(), plain = #True())

// at returns the byte at 'index'. It stops the program if there is none.
at : (data : Bytes, index : Int) -> Int = @extern("i_n_bytes_at", pure = #True(), plain = #True())

// slice returns up to 'count' bytes from the index 'start'. Parts outside the sequence are left out, as for arrays.
slice : (data : Bytes, start : Int, count : Int) -> Bytes = @extern("i_p_bytes_slice", pure = #True())

// concat returns the bytes of the parts, one after the other. It stops the program if they are more than a sequence can
// hold.
concat : (parts : Array[Bytes]) -> Bytes = @extern("i_p_bytes_join", pure = #True())
find : (Bytes, Bytes, Int) -> Int = @extern("i_p_bytes_find", pure = #True())

// Bytes is an immutable sequence of bytes. '==' compares the bytes, and 'compare' orders them as arrays are ordered.
Bytes = ByteSequence

// is_empty reports whether there are no bytes.
is_empty = (data : Bytes) -> Bool { length(data) == 0 }

// get returns the byte at 'index', or '#None' if there is none.
get = (data : Bytes, index : Int) -> Option[Int] {
	@if(index >= 0 && index < length(data), #Some(at(data, index)), #None())
}

// take returns the first 'count' bytes, or all of them if there are fewer.
take = (data : Bytes, count : Int) -> Bytes { slice(data, 0, count) }
