//// Functions for `BitArray`, the type of lists of bits.
////
//// A bit array may have any number of bits, not only whole bytes. Functions
//// that count bytes say so. The `base16` and `base64` functions work on
//// whole bytes: they first fill the last byte with zero bits.
////
//// Every failure raises one `BitArrayError` through `Fail(BitArrayError)`:
//// the name of the function, its input, and a `BitProblem` that says what
//// is wrong. A problem with a place in the input (`InvalidUtf8`,
//// `BadEncoding`) has its byte offset; the others have no data.
////
//// Stability: stable. Since: 1.0.0.
(
	i/core
	order = (Order, Less, Equal, Greater) = i/order
)

(
	from_string
	to_string
	BitArrayError(..)
	BitProblem(..)
	is_utf8
	bit_size
	byte_size
	append
	concat
	slice
	starts_with
	pad_to_bytes
	compare
	base16_encode
	base16_decode
	base64_encode
	base64_decode
	base64_url_encode
	base64_url_decode
)

/// The UTF-8 bytes of a string.
from_string = (string : String) -> BitArray { <<string:utf8>> }

Bounds = ()
InvalidUtf8 = (offset = Int)
BadEncoding = (offset = Int)
Unaligned = ()
/// What is wrong in a failed operation of `i/bit_array`:
///
/// - `Bounds`: `slice` was asked for bytes that are not all in the bit
///   array.
/// - `InvalidUtf8(offset)`: `to_string` found bytes that are not correct
///   UTF-8. `offset` is the byte offset of the first sequence that is not.
/// - `BadEncoding(offset)`: a decoder found text that is not in its
///   encoding: a character outside its alphabet, a missing base 16 digit,
///   base 64 text that ends part-way through a group, or `=` in the wrong
///   place. `offset` is the UTF-8 byte offset of the first byte that cannot
///   be used, the start of a group that cannot be completed, or the end of
///   base 16 text with a missing digit.
/// - `Unaligned`: `to_string` was given bits that are not whole bytes.
BitProblem = Bounds | InvalidUtf8 | BadEncoding | Unaligned

/// A failed operation of `i/bit_array`: the name of the function, its input
/// (the text for a decoder, and else the arguments as `core.inspect` writes
/// them), and what is wrong.
BitArrayError = (operation = String, input = String, reason = BitProblem)

// The value of `result`, or its problem raised as a `BitArrayError`.
checked = <A>(
	operation : String,
	input : String,
	result : Result(A, BitProblem)
) <- (error : Fail(BitArrayError)) -> A {
	result |>
		(Ok(value)) { value }
		& (Error(reason)) {
			error.raise(
				BitArrayError(
					operation = operation,
					input = input,
					reason = reason,
				),
			)
		}
}

_to_string_result = (bits : BitArray) -> Result(String, BitProblem) {
	core.bit_array_to_string(bits) |>
		(Ok(text)) { Ok(text) }
		& (Error(_)) {
			{ core.bit_size(bits) % 8 == 0 } |>
				(True()) { Error(InvalidUtf8(offset = utf8_error(bits, 0))) }
				& (False()) { Error(Unaligned()) }
		}
}

// The byte offset of the first UTF-8 sequence in whole bytes that is not
// correct (RFC 3629), counting from `at`, or the end when all are correct.
utf8_error = (bytes : BitArray, at : Int) -> Int {
	bytes |>
		(<<>>) { at }
		& (<<a, rest:bytes>> ? a < 128) { utf8_error(rest, at + 1) }
		& (<<a, b, rest:bytes>> ? within(a, 194, 223) && follows(b)) {
			utf8_error(rest, at + 2)
		}
		& (<<a, b, c, rest:bytes>> ? second_of_three(a, b) && follows(c)) {
			utf8_error(rest, at + 3)
		}
		& (
			<<a, b, c, d, rest:bytes>>
			? second_of_four(a, b) && follows(c) && follows(d)
		) { utf8_error(rest, at + 4) }
		& (_) { at }
}

within = (x : Int, low : Int, high : Int) -> Bool { x >= low && x <= high }

// A continuation byte, 0x80 to 0xBF.
follows = (x : Int) -> Bool { within(x, 128, 191) }

// The first two bytes of a correct three-byte sequence: no overlong form
// after 0xE0 and no surrogate after 0xED.
second_of_three = (a : Int, b : Int) -> Bool {
	{ a == 224 && within(b, 160, 191) } ||
		{ { within(a, 225, 236) || within(a, 238, 239) } && follows(b) } ||
		{ a == 237 && within(b, 128, 159) }
}

// The first two bytes of a correct four-byte sequence: no overlong form
// after 0xF0 and nothing above U+10FFFF after 0xF4.
second_of_four = (a : Int, b : Int) -> Bool {
	{ a == 240 && within(b, 144, 191) } ||
		{ within(a, 241, 243) && follows(b) } ||
		{ a == 244 && within(b, 128, 143) }
}

/// `True` when the bits are whole bytes of correct UTF-8.
is_utf8 = (bits : BitArray) -> Bool {
	core.bit_array_to_string(bits) |>
		(Ok(_)) { True() }
		& (Error(_)) { False() }
}

/// The number of bits.
bit_size = (bits : BitArray) -> Int { core.bit_size(bits) }

/// The number of bytes, counting a last byte that is not whole as one.
///
/// ```i
/// bit_array.byte_size(<<1, 2:u4>>)  // 2
/// ```
byte_size = (bits : BitArray) -> Int { { core.bit_size(bits) + 7 } / 8 }

/// The bits of `to`, then the bits of `suffix`.
append = (to : BitArray, suffix : BitArray) -> BitArray {
	<<to:bits, suffix:bits>>
}

/// The bit arrays one after the other, made with one copy. Their sizes may
/// be any number of bits.
///
/// ```i
/// bit_array.concat([<<1>>, <<2, 3>>])  // <<1, 2, 3>>
/// ```
concat = (bit_arrays : List(BitArray)) -> BitArray {
	core.bit_array_concat(bit_arrays)
}

reverse = <A>(list : List(A)) -> List(A) {
	go = (rest, acc) {
		rest |> ([]) { acc } & ([x, ..xs]) { go(xs, [x, ..acc]) }
	}
	go(list, [])
}

_slice_result = (from : BitArray, at : Int, take : Int) -> Result(
	BitArray,
	BitProblem,
) {
	(start, length) = { take < 0 } |>
		(True()) { (at + take, -take) }
		& (False()) { (at, take) }
	{ start < 0 || { start + length } * 8 > core.bit_size(from) } |>
		(True()) { Error(Bounds()) }
		& (False()) {
			from |>
				(<<_:bytes(start), part:bytes(length), _:bits>>) { Ok(part) }
				& (_) { Error(Bounds()) }
		}
}

/// `True` when the bit array starts with the bits of `prefix`.
starts_with = (bits : BitArray, prefix : BitArray) -> Bool {
	n = core.bit_size(prefix)
	bits |> (<<start:bits(n), _:bits>>) { start == prefix } & (_) { False() }
}

/// The bit array with zero bits after it, up to a whole number of bytes.
pad_to_bytes = (bits : BitArray) -> BitArray {
	core.bit_size(bits) % 8 |> (0) { bits } & (r) { <<bits:bits, 0:u(8 - r)>> }
}

/// Compares two bit arrays byte by byte, from the start. When one is the
/// start of the other, the shorter one is `Less`. When the whole bytes are
/// the same and a part of a byte is left in both, these parts are compared
/// as unsigned numbers, and then by their number of bits.
///
/// ```i
/// bit_array.compare(<<1, 2>>, <<1, 3>>)  // Less
/// bit_array.compare(<<4:u8>>, <<4:u5>>)  // Greater
/// ```
compare = (a : BitArray, with : BitArray) -> Order {
	(a, with) |>
		((<<x, xs:bits>>, <<y, ys:bits>>)) {
			{ x == y } |>
				(True()) { compare(xs, ys) }
				& (False()) { int_order(x, y) }
		}
		& ((<<>>, <<>>)) { Equal() }
		& ((_, <<>>)) { Greater() }
		& ((<<>>, _)) { Less() }
		& (_) {
			m = core.bit_size(a)
			n = core.bit_size(with)
			(a, with) |>
				((<<x:u(m)>>, <<y:u(n)>>) ? x != y) { int_order(x, y) }
				& (_) { int_order(m, n) }
		}
}

int_order = (a : Int, b : Int) -> Order {
	{ a == b } |>
		(True()) { Equal() }
		& (False()) {
			{ a < b } |> (True()) { Less() } & (False()) { Greater() }
		}
}

hex_digits = "0123456789ABCDEF"

char_at = (alphabet : String, i : Int) -> String {
	core.byte_slice(alphabet, i, 1) |> (Ok(s)) { s } & (Error(_)) { "" }
}

/// The bytes in base 16, with two upper-case hex digits for each byte.
///
/// ```i
/// bit_array.base16_encode(<<255, 1>>)  // "FF01"
/// ```
base16_encode = (bits : BitArray) -> String {
	go = (rest, acc) {
		rest |>
			(<<high:u4, low:u4, more:bits>>) {
				go(
					more,
					[
						char_at(hex_digits, low),
						char_at(hex_digits, high),
						..acc,
					],
				)
			}
			& (_) { core.concat(reverse(acc)) }
	}
	go(pad_to_bytes(bits), [])
}

hex_value = (byte : Int) -> Int {
	{ byte >= 48 && byte <= 57 } |>
		(True()) { byte - 48 }
		& (False()) {
			{ byte >= 65 && byte <= 70 } |>
				(True()) { byte - 55 }
				& (False()) {
					{ byte >= 97 && byte <= 102 } |>
						(True()) { byte - 87 }
						& (False()) { -1 }
				}
		}
}

_base16_decode_result = (input : String) -> Result(BitArray, BitProblem) {
	go = (rest, acc, at) {
		rest |>
			(<<>>) { Ok(concat(reverse(acc))) }
			& (<<a, b, more:bytes>>) {
				x = hex_value(a)
				y = hex_value(b)
				{ x >= 0 && y >= 0 } |>
					(True()) { go(more, [<<{ x * 16 + y }>>, ..acc], at + 2) }
					& (False()) {
						Error(
							BadEncoding(
								offset = { x < 0 } |>
									(True()) { at }
									& (False()) { at + 1 },
							),
						)
					}
			}
			& (<<a>>) {
				{ hex_value(a) >= 0 } |>
					(True()) { Error(BadEncoding(offset = at + 1)) }
					& (False()) { Error(BadEncoding(offset = at)) }
			}
			& (_) { Error(BadEncoding(offset = at)) }
	}
	go(<<input:utf8>>, [], 0)
}

standard = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

url_safe = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

encode64 = (bits : BitArray, alphabet : String, padding : Bool) -> String {
	pad = padding |> (True()) { "=" } & (False()) { "" }
	c = (i) { char_at(alphabet, i) }
	go = (rest, acc) {
		rest |>
			(<<a:u6, b:u6, x:u6, d:u6, more:bits>>) {
				go(more, [c(d), c(x), c(b), c(a), ..acc])
			}
			& (<<a:u6, b:u6, x:u4>>) {
				core.concat(
					reverse([pad, c(x * 4), c(b), c(a), ..acc]),
				)
			}
			& (<<a:u6, b:u2>>) {
				core.concat(
					reverse([pad, pad, c(b * 16), c(a), ..acc]),
				)
			}
			& (_) { core.concat(reverse(acc)) }
	}
	go(pad_to_bytes(bits), [])
}

/// The bytes in base 64 (RFC 4648), with `+` and `/`. With `padding`, `=`
/// is put at the end to make the length a multiple of 4; with no `padding`
/// argument, it is put there.
///
/// ```i
/// bit_array.base64_encode(<<"hi":utf8>>)  // "aGk="
/// bit_array.base64_encode(<<"hi":utf8>>, False())  // "aGk"
/// ```
base64_encode =
	(input : BitArray) -> String { encode64(input, standard, True()) }
	& (input : BitArray, padding : Bool) -> String {
		encode64(input, standard, padding)
	}

/// Like `base64_encode`, with `-` and `_` in the place of `+` and `/`, so
/// that the text may be used in a URL. With no `padding` argument, `=` is
/// put at the end.
///
/// ```i
/// bit_array.base64_url_encode(<<255, 254>>)  // "__4="
/// bit_array.base64_url_encode(<<255, 254>>, False())  // "__4"
/// ```
base64_url_encode =
	(input : BitArray) -> String { encode64(input, url_safe, True()) }
	& (input : BitArray, padding : Bool) -> String {
		encode64(input, url_safe, padding)
	}

// The value of a base 64 character, or -1. `62` and `63` are the characters
// for 62 and 63 in this alphabet.
value64 = (byte : Int, c62 : Int, c63 : Int) -> Int {
	{ byte >= 65 && byte <= 90 } |>
		(True()) { byte - 65 }
		& (False()) {
			{ byte >= 97 && byte <= 122 } |>
				(True()) { byte - 71 }
				& (False()) {
					{ byte >= 48 && byte <= 57 } |>
						(True()) { byte + 4 }
						& (False()) {
							{ byte == c62 } |>
								(True()) { 62 }
								& (False()) {
									{ byte == c63 } |>
										(True()) { 63 }
										& (False()) { -1 }
								}
						}
				}
		}
}

// The first value that is not a base 64 digit, or `at + 3`.
first_invalid = (a : Int, b : Int, c : Int, d : Int, at : Int) -> Int {
	{ a < 0 } |>
		(True()) { at }
		& (False()) {
			{ b < 0 } |>
				(True()) { at + 1 }
				& (False()) {
					{ c < 0 } |> (True()) { at + 2 } & (False()) { at + 3 }
				}
		}
}

decode64 = (input : String, c62 : Int, c63 : Int) -> Result(
	BitArray,
	BitProblem,
) {
	v = (byte) { value64(byte, c62, c63) }
	ok = (a, b) { a >= 0 && b >= 0 }
	go = (rest, acc, at) {
		rest |>
			(<<>>) { Ok(concat(reverse(acc))) }
			& (<<a, b, c, d, more:bytes>> ? c != 61 && d != 61) {
				(w, x, y, z) = (v(a), v(b), v(c), v(d))
				{ ok(w, x) && ok(y, z) } |>
					(True()) {
						go(more, [<<w:u6, x:u6, y:u6, z:u6>>, ..acc], at + 4)
					}
					& (False()) {
						Error(
							BadEncoding(offset = first_invalid(w, x, y, z, at)),
						)
					}
			}
			// The end, with or without `=`: 3 or 2 characters for 2 or 1 bytes.
			& (<<a, b, c>> | <<a, b, c, 61>> ? c != 61) {
				(w, x, y) = (v(a), v(b), v(c))
				{ ok(w, x) && y >= 0 } |>
					(True()) {
						go(<<>>, [<<w:u6, x:u6, { y / 4 }:u4>>, ..acc], at + 3)
					}
					& (False()) {
						Error(
							BadEncoding(offset = first_invalid(w, x, y, 0, at)),
						)
					}
			}
			& (<<a, b>> | <<a, b, 61, 61>>) {
				(w, x) = (v(a), v(b))
				ok(w, x) |>
					(True()) {
						go(<<>>, [<<w:u6, { x / 16 }:u2>>, ..acc], at + 2)
					}
					& (False()) {
						Error(
							BadEncoding(offset = first_invalid(w, x, 0, 0, at)),
						)
					}
			}
			& (<<61, _:bytes>>) { Error(BadEncoding(offset = at)) }
			& (<<_, 61, _:bytes>>) { Error(BadEncoding(offset = at + 1)) }
			& (<<_, _, 61, _:bytes>>) { Error(BadEncoding(offset = at + 2)) }
			& (<<_, _, _, 61, _:bytes>>) { Error(BadEncoding(offset = at + 3)) }
			& (<<a>>) {
				{ v(a) < 0 } |>
					(True()) { Error(BadEncoding(offset = at)) }
					& (False()) { Error(BadEncoding(offset = at)) }
			}
			& (_) { Error(BadEncoding(offset = at)) }
	}
	go(<<input:utf8>>, [], 0)
}

_base64_decode_result = (encoded : String) -> Result(BitArray, BitProblem) {
	decode64(encoded, 43, 47)
}

_base64_url_decode_result = (encoded : String) -> Result(BitArray, BitProblem) {
	decode64(encoded, 45, 95)
}

/// The string, when the bits are whole bytes of correct UTF-8. Bits that
/// are not whole bytes raise `Unaligned`, and bytes that are not correct
/// UTF-8 raise `InvalidUtf8` with the offset of the first wrong sequence.
///
/// ```i
/// fail.catch(() { bit_array.to_string(<<104, 105>>) })  // Ok("hi")
/// fail.catch(() { bit_array.to_string(<<104, 255>>) })  // Error(BitArrayError(input = "<<104, 255>>", operation = "to_string", reason = InvalidUtf8(offset = 1)))
/// ```
to_string = (bits : BitArray) -> String {
	checked("to_string", core.inspect(bits), _to_string_result(bits))
}

/// `take` bytes from byte `position`, counting from 0. A negative `take`
/// takes the bytes before `position`. Bytes that are not all in the bit
/// array raise `Bounds`.
///
/// ```i
/// fail.catch(() { bit_array.slice(<<1, 2, 3, 4>>, 1, 2) })  // Ok(<<2, 3>>)
/// fail.catch(() { bit_array.slice(<<1, 2, 3, 4>>, 3, -2) })  // Ok(<<2, 3>>)
/// ```
slice = (from : BitArray, at : Int, take : Int) -> BitArray {
	checked(
		"slice",
		core.inspect((from, at, take)),
		_slice_result(from, at, take),
	)
}

/// Reads base 16 text: two hex digits, upper or lower case, for each byte.
/// Any other text raises `BadEncoding` with the byte offset.
///
/// ```i
/// fail.catch(() { bit_array.base16_decode("ff01") })  // Ok(<<255, 1>>)
/// fail.catch(() { bit_array.base16_decode("zz") })  // Error(BitArrayError(input = "zz", operation = "base16_decode", reason = BadEncoding(offset = 0)))
/// ```
base16_decode = (input : String) -> BitArray {
	checked("base16_decode", input, _base16_decode_result(input))
}

/// Reads base 64 text (RFC 4648), with `+` and `/`. The `=` padding at the
/// end may be there or not. Any other text raises `BadEncoding` with the
/// byte offset.
///
/// ```i
/// fail.catch(() { bit_array.base64_decode("aGk=") })  // Ok(<<104, 105>>)
/// fail.catch(() { bit_array.base64_decode("aGk") })  // Ok(<<104, 105>>)
/// fail.catch(() { bit_array.base64_decode("!") })  // Error(BitArrayError(input = "!", operation = "base64_decode", reason = BadEncoding(offset = 0)))
/// ```
base64_decode = (encoded : String) -> BitArray {
	checked("base64_decode", encoded, _base64_decode_result(encoded))
}

/// Like `base64_decode`, with `-` and `_` in the place of `+` and `/`.
///
/// ```i
/// fail.catch(() { bit_array.base64_url_decode("__4") })  // Ok(<<255, 254>>)
/// ```
base64_url_decode = (encoded : String) -> BitArray {
	checked("base64_url_decode", encoded, _base64_url_decode_result(encoded))
}
