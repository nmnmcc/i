// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The operations on numbers, strings, bytes, and arrays that need access to the representation of a value.
// The compiler runs these same functions when it evaluates a call at compile time.

(
	bit_and,
	bit_or,
	bit_xor,
	bit_not,
	shift_left,
	shift_right,
	wrapping_add,
	wrapping_multiply,
	to_float,
	truncate,
	float_bits,
	float_from_bits,
	floor,
	ceil,
	round_even,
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
	pow,
	atan2,
	float_text,
	float_fixed,
	parse_float,
	string_length,
	string_code,
	string_slice,
	string_of_codes,
	string_join,
	string_find,
	utf8_encode,
	utf8_decode,
	unicode_upper,
	unicode_lower,
	unicode_category,
	bytes_length,
	bytes_at,
	bytes_slice,
	bytes_of,
	bytes_join,
	bytes_find,
	array_length,
	array_at,
	array_slice,
	array_push,
	array_set,
	array_join,
	set_labels,
	set_values,
	show,
	order,
	hash,
	bound,
)

// bit_and returns the bits that are set in both numbers.
bit_and : (first : Int, second : Int) -> Int = @extern("i_n_bit_and", pure = #True(), plain = #True())

// bit_or returns the bits that are set in either number.
bit_or : (first : Int, second : Int) -> Int = @extern("i_n_bit_or", pure = #True(), plain = #True())

// bit_xor returns the bits that are set in exactly one of the numbers.
bit_xor : (first : Int, second : Int) -> Int = @extern("i_n_bit_xor", pure = #True(), plain = #True())

// bit_not returns the bits of 'value', each inverted.
bit_not : (value : Int) -> Int = @extern("i_n_bit_not", pure = #True(), plain = #True())

// shift_left returns the bits moved to the left by 'places' places, from 0 to 63.
shift_left : (value : Int, places : Int) -> Int = @extern("i_n_shift_left", pure = #True(), plain = #True())

// shift_right returns the bits moved to the right by 'places' places, from 0 to 63, with zeros from the left.
shift_right : (value : Int, places : Int) -> Int = @extern("i_n_shift_right", pure = #True(), plain = #True())

// wrapping_add returns the low 64 bits of the sum.
wrapping_add : (first : Int, second : Int) -> Int = @extern("i_n_wrapping_add", pure = #True(), plain = #True())

// wrapping_multiply returns the low 64 bits of the product.
wrapping_multiply : (first : Int, second : Int) -> Int = @extern("i_n_wrapping_multiply", pure = #True(), plain = #True())

// to_float returns the Float that is nearest to 'value'.
to_float : (value : Int) -> Float = @extern("i_n_to_float", pure = #True(), plain = #True())

// truncate returns the integer part of 'value', rounded toward zero. A value that is not in the range of Int stops the
// program.
truncate : (value : Float) -> Int = @extern("i_n_truncate", pure = #True(), plain = #True())

// float_bits returns the bits that a Float consists of, as an integer.
float_bits : (value : Float) -> Int = @extern("i_n_float_bits", pure = #True(), plain = #True())

// float_from_bits returns the Float that consists of these bits.
float_from_bits : (bits : Int) -> Float = @extern("i_n_from_bits", pure = #True(), plain = #True())

// floor returns the greatest whole number that is not above 'value'.
floor : (value : Float) -> Float = @extern("i_n_floor", pure = #True(), plain = #True())

// ceil returns the least whole number that is not below 'value'.
ceil : (value : Float) -> Float = @extern("i_n_ceil", pure = #True(), plain = #True())

// round_even returns the nearest whole number. A value halfway between two goes to the even one.
round_even : (value : Float) -> Float = @extern("i_n_round", pure = #True(), plain = #True())

// sqrt returns the square root, or what is not a number for a negative number.
sqrt : (value : Float) -> Float = @extern("i_n_sqrt", pure = #True(), plain = #True())

// exp returns 'e' to the power of 'value'.
exp : (value : Float) -> Float = @extern("i_n_exp", pure = #True(), plain = #True())

// log returns the natural logarithm.
log : (value : Float) -> Float = @extern("i_n_log", pure = #True(), plain = #True())

// log2 returns the logarithm to base 2.
log2 : (value : Float) -> Float = @extern("i_n_log2", pure = #True(), plain = #True())

// log10 returns the logarithm to base 10.
log10 : (value : Float) -> Float = @extern("i_n_log10", pure = #True(), plain = #True())

// sin returns the sine of an angle in radians.
sin : (value : Float) -> Float = @extern("i_n_sin", pure = #True(), plain = #True())

// cos returns the cosine of an angle in radians.
cos : (value : Float) -> Float = @extern("i_n_cos", pure = #True(), plain = #True())

// tan returns the tangent of an angle in radians.
tan : (value : Float) -> Float = @extern("i_n_tan", pure = #True(), plain = #True())

// asin returns the angle in radians whose sine is 'value'.
asin : (value : Float) -> Float = @extern("i_n_asin", pure = #True(), plain = #True())

// acos returns the angle in radians whose cosine is 'value'.
acos : (value : Float) -> Float = @extern("i_n_acos", pure = #True(), plain = #True())

// atan returns the angle in radians whose tangent is 'value'.
atan : (value : Float) -> Float = @extern("i_n_atan", pure = #True(), plain = #True())

// pow returns 'base' to the power of 'exponent'.
pow : (base : Float, exponent : Float) -> Float = @extern("i_n_pow_float", pure = #True(), plain = #True())

// atan2 returns the angle in radians from the positive x axis to the point ('x', 'y').
atan2 : (y : Float, x : Float) -> Float = @extern("i_n_atan2", pure = #True(), plain = #True())

// float_text returns the shortest text that 'parse_float' reads back as 'value', as 'show' writes it.
float_text : (value : Float) -> String = @extern("i_p_show", pure = #True())

// float_fixed returns 'value' with 'places' places after the point, from 0 to 99. It is exact, and rounds half away from
// zero.
float_fixed : (value : Float, places : Int) -> String = @extern("i_p_float_fixed", pure = #True())

// parse_float returns an array of the number that the whole text writes, with an optional sign, fraction, and exponent. It
// is empty if the text writes none, or one outside the range of Float.
parse_float : (text : String) -> Array[Float] = @extern("i_p_parse_float", pure = #True())

// string_length returns the number of code units.
string_length : (text : String) -> Int = @extern("i_n_string_length", pure = #True(), plain = #True())

// string_code returns the code unit at 'index', which counts from 0.
string_code : (text : String, index : Int) -> Int = @extern("i_n_string_code", pure = #True(), plain = #True())

// string_slice returns up to 'count' code units from the index 'start'. Parts outside the text are left out.
string_slice : (text : String, start : Int, count : Int) -> String = @extern("i_p_string_slice", pure = #True())

// string_of_codes returns the text of these code units. A code outside 0 to 65535 stops the program.
string_of_codes : (codes : Array[Int]) -> String = @extern("i_p_string_of_codes", pure = #True())

// string_join returns the parts with 'separator' between each two.
string_join : (parts : Array[String], separator : String) -> String = @extern("i_p_string_join", pure = #True())

// string_find returns where 'part' first starts at or after the index 'from', or -1 if it does not.
string_find : (text : String, part : String, from : Int) -> Int = @extern("i_p_find_after", pure = #True())

// utf8_encode returns the UTF-8 of a text, with U+FFFD for half a surrogate pair.
utf8_encode : (text : String) -> ByteSequence = @extern("i_p_utf8_encode", pure = #True())

// utf8_decode returns the text of UTF-8, with U+FFFD for what is wrong.
utf8_decode : (data : ByteSequence) -> String = @extern("i_p_utf8_decode", pure = #True())

// unicode_upper returns the code point that is the upper case of 'code' alone, or 'code'.
unicode_upper : (code : Int) -> Int = @extern("i_p_unicode_upper", pure = #True())

// unicode_lower returns the code point that is the lower case of 'code' alone, or 'code'.
unicode_lower : (code : Int) -> Int = @extern("i_p_unicode_lower", pure = #True())

// unicode_category returns the general category of a code point, as its place in this list: Lu, Ll, Lt, Lm, Lo, Mn, Mc,
// Me, Nd, Nl, No, Zs, Zl, Zp, Cc, Cf, Cs, Co, Pc, Pd, Ps, Pe, Pi, Pf, Po, Sm, Sc, Sk, So, Cn.
unicode_category : (code : Int) -> Int = @extern("i_p_unicode_category", pure = #True())

// bytes_length returns the number of bytes.
bytes_length : (data : ByteSequence) -> Int = @extern("i_n_bytes_length", pure = #True(), plain = #True())

// bytes_at returns the byte at 'index', which counts from 0.
bytes_at : (data : ByteSequence, index : Int) -> Int = @extern("i_n_bytes_at", pure = #True(), plain = #True())

// bytes_slice returns up to 'count' bytes from the index 'start'. Parts outside the sequence are left out.
bytes_slice : (data : ByteSequence, start : Int, count : Int) -> ByteSequence =
	@extern("i_p_bytes_slice", pure = #True())

// bytes_of returns the bytes whose values are the integers. An integer outside 0 to 255 stops the program.
bytes_of : (values : Array[Int]) -> ByteSequence = @extern("i_p_bytes_of", pure = #True())

// bytes_join returns the bytes of the parts, one after the other.
bytes_join : (parts : Array[ByteSequence]) -> ByteSequence = @extern("i_p_bytes_join", pure = #True())

// bytes_find returns where 'part' first starts at or after the index 'from', or -1 if it does not.
bytes_find : (data : ByteSequence, part : ByteSequence, from : Int) -> Int = @extern("i_p_bytes_find", pure = #True())

// array_length returns the number of elements.
array_length : [A](items : Array[A]) -> Int = @extern("i_n_array_length", pure = #True(), plain = #True())

// array_at returns the element at 'index', which counts from 0.
array_at : [A](items : Array[A], index : Int) -> A = @extern("i_n_array_at", pure = #True(), plain = #True())

// array_slice returns up to 'count' elements from the index 'start'. Parts outside the array are left out.
array_slice : [A](items : Array[A], start : Int, count : Int) -> Array[A] = @extern("i_p_array_slice", pure = #True())

// array_push returns the array with 'value' after its elements. A native program adds it in place where nothing else has
// the array, so an array that is built in this way takes time in proportion to its length.
array_push : [A](items : Array[A], value : A) -> Array[A] = @extern("i_p_array_push", pure = #True())

// array_set returns the array with 'value' at 'index'. A native program sets it in place where nothing else has the array.
array_set : [A](items : Array[A], index : Int, value : A) -> Array[A] = @extern("i_p_array_set", pure = #True())

// array_join returns the elements of the parts, in order.
array_join : [A](parts : Array[Array[A]]) -> Array[A] = @extern("i_p_array_join", pure = #True())

// set_labels returns the labels of a set, in the order of their code units.
set_labels : (set : Any) -> Array[String] = @extern("i_p_set_labels", pure = #True())

// set_values returns the values of a set: those at its positions, and then those at its labels in the same order.
set_values : [A]((..A)) -> Array[A] = @extern("i_p_set_values", pure = #True())

// show returns 'value' written as i source text.
show : [A](value : A) -> String = @extern("i_p_show", pure = #True())

// order returns -1, 0, or 1, as 'first' orders before, equal to, or after 'second'. Both are data.
order : (Data, Data) -> Int = @extern("i_n_order", pure = #True(), plain = #True())

// hash returns a number that equal values share. The value is data.
hash : (Data) -> Int = @extern("i_n_hash", pure = #True(), plain = #True())

// bound returns a function that keeps the services of its caller.
bound : [A, B, N]((A) <- (..N) -> B) <- (..N) -> (A) -> B = @extern("i_p_bound", pure = #True())
