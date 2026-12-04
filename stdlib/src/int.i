//// Functions for `Int`, the type of whole numbers of any size.
////
//// Ints never overflow. `a / b` rounds toward zero, `a % b` has the
//// sign of `a`, and both are `0` when `b` is `0`. The functions `divide`,
//// `remainder`, `modulo`, and `floor_divide` raise `()` for `0`
//// instead.
////
//// `parse` and `parse_base` report a failure with `IntError`, whose `offset`
//// is a UTF-8 byte offset into the text. The other failures keep `()`,
//// because the operation itself names the domain and there is no input
//// position to report.
////
//// Stability: stable. Since: 1.0.0.
(
	i/fail
	i/core
	order = (Order, Less, Equal, Greater) = i/order
)

(
	to_string
	IntError(..)
	parse
	parse_base
	to_base
	to_base2
	to_base8
	to_base16
	to_base36
	to_float
	abs
	negate
	min
	max
	clamp
	compare
	is_even
	is_odd
	power
	square_root
	sum
	product
	digits
	undigits
	divide
	remainder
	modulo
	floor_divide
	add
	subtract
	multiply
	bitwise_and
	bitwise_or
	bitwise_xor
	bitwise_not
	bitwise_shift_left
	bitwise_shift_right
	range
)

/// A failure to read an integer. `offset` is a UTF-8 byte offset into the
/// text: the first byte that cannot be used, or the end of the text when
/// digits are missing. `reason` is one of:
///
/// - `"empty"`: the text is empty.
/// - `"missing digits"`: a sign with no digits after it.
/// - `"invalid digit"`: a byte that is not a digit in the base.
/// - `"digit out of range for base"`: a digit that is valid in some base but
///   is not less than `base`.
/// - `"base out of range"`: `base` is not from 2 to 36; `offset` is `0`.
IntError = (offset = Int, reason = String)

/// The number in decimal digits, with `-` before a negative number.
///
/// ```i
/// int.to_string(-42)  // "-42"
/// ```
to_string = (x : Int) -> String { core.inspect(x) }

_parse_result = (text : String) -> Result(Int, IntError) {
	_parse_base_result(text, 10)
}

_parse_base_result = (text : String, base : Int) -> Result(Int, IntError) {
	{ base >= 2 && base <= 36 } |>
		(False()) { Error(IntError(offset = 0, reason = "base out of range")) }
		& (True()) {
			<<text:utf8>> |>
				(<<45, rest:bytes>>) {
					parse_digits(rest, base, 0, False(), 1) |>
						(Ok(n)) { Ok(-n) }
						& (Error(e)) { Error(e) }
				}
				& (<<43, rest:bytes>>) {
					parse_digits(rest, base, 0, False(), 1)
				}
				& (bytes) { parse_digits(bytes, base, 0, False(), 0) }
		}
}

parse_digits = (
	bytes : BitArray,
	base : Int,
	acc : Int,
	seen : Bool,
	at : Int
) -> Result(Int, IntError) {
	bytes |>
		(<<>>) {
			seen |>
				(True()) { Ok(acc) }
				& (False()) {
					Error(
						IntError(
							offset = at,
							reason = { at == 0 } |>
								(True()) { "empty" }
								& (False()) { "missing digits" },
						),
					)
				}
		}
		& (<<byte, rest:bytes>>) {
			d = digit_value(byte)
			{ d >= 0 && d < base } |>
				(True()) {
					parse_digits(rest, base, acc * base + d, True(), at + 1)
				}
				& (False()) {
					Error(
						IntError(
							offset = at,
							reason = { d >= 0 && { byte < 58 || base > 10 } } |>
								(True()) { "digit out of range for base" }
								& (False()) { "invalid digit" },
						),
					)
				}
		}
		& (_) { Error(IntError(offset = at, reason = "invalid digit")) }
}

// The value of one ASCII digit or letter, or -1.
digit_value = (byte : Int) -> Int {
	{ byte >= 48 && byte <= 57 } |>
		(True()) { byte - 48 }
		& (False()) {
			{ byte >= 97 && byte <= 122 } |>
				(True()) { byte - 87 }
				& (False()) {
					{ byte >= 65 && byte <= 90 } |>
						(True()) { byte - 55 }
						& (False()) { -1 }
				}
		}
}

_to_base_result = (x : Int, base : Int) -> Result(String, ()) {
	{ base >= 2 && base <= 36 } |>
		(False()) { Error(()) }
		& (True()) { Ok(base_string(x, base)) }
}

base_string = (x : Int, base : Int) -> String {
	x |>
		(0) { "0" }
		& (_) {
			go = (n, acc) {
				n |>
					(0) { acc }
					& (_) { go(n / base, [digit_char(n % base), ..acc]) }
			}
			{ x < 0 } |>
				(True()) { core.concat(["-", ..go(-x, [])]) }
				& (False()) { core.concat(go(x, [])) }
		}
}

digit_char = (d : Int) -> String {
	core.byte_slice("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ", d, 1) |>
		(Ok(s)) { s }
		& (Error(_)) { "?" }
}

/// The number in base 2.
to_base2 = (x : Int) -> String { base_string(x, 2) }

/// The number in base 8.
to_base8 = (x : Int) -> String { base_string(x, 8) }

/// The number in base 16, with upper-case letters.
to_base16 = (x : Int) -> String { base_string(x, 16) }

/// The number in base 36, with upper-case letters.
to_base36 = (x : Int) -> String { base_string(x, 36) }

/// The nearest Float. A number too big for a Float stops the program.
to_float = (x : Int) -> Float { core.to_float(x) }

/// The number without its sign.
abs = (x : Int) -> Int { { x < 0 } |> (True()) { -x } & (False()) { x } }

/// The number with the other sign.
negate = (x : Int) -> Int { -x }

/// The smaller of two numbers.
min = (a : Int, b : Int) -> Int {
	{ a < b } |> (True()) { a } & (False()) { b }
}

/// The greater of two numbers.
max = (a : Int, b : Int) -> Int {
	{ a > b } |> (True()) { a } & (False()) { b }
}

/// The number, but not less than `min` and not greater than `max`. When
/// `min` is greater than `max`, the two bounds are swapped.
///
/// ```i
/// int.clamp(40, 50, 60)  // 50
/// ```
clamp = (x : Int, min : Int, max : Int) -> Int {
	(low, high) = { min <= max } |>
		(True()) { (min, max) }
		& (False()) { (max, min) }
	{ x < low } |>
		(True()) { low }
		& (False()) { { x > high } |> (True()) { high } & (False()) { x } }
}

/// Compares two numbers.
///
/// ```i
/// int.compare(1, 2)  // Less
/// ```
compare = (a : Int, with : Int) -> Order {
	{ a == with } |>
		(True()) { Equal() }
		& (False()) {
			{ a < with } |> (True()) { Less() } & (False()) { Greater() }
		}
}

/// `True` when the number is a multiple of 2.
is_even = (x : Int) -> Bool { x % 2 == 0 }

/// `True` when the number is not a multiple of 2.
is_odd = (x : Int) -> Bool { x % 2 != 0 }

_power_result = (base : Int, of : Int) -> Result(Int, ()) {
	{ of < 0 } |>
		(True()) { Error(()) }
		& (False()) { Ok(int_power(base, of, 1)) }
}

int_power = (base : Int, exponent : Int, acc : Int) -> Int {
	exponent |>
		(0) { acc }
		& (_) {
			next = exponent % 2 |> (0) { acc } & (_) { acc * base }
			int_power(base * base, exponent / 2, next)
		}
}

_square_root_result = (x : Int) -> Result(Float, ()) {
	{ x < 0 } |>
		(True()) { Error(()) }
		& (False()) { Ok(core.sqrt(core.to_float(x))) }
}

/// The sum of the numbers. The sum of no numbers is `0`.
sum = (numbers : List(Int)) -> Int {
	go = (rest, acc) { rest |> ([]) { acc } & ([x, ..xs]) { go(xs, acc + x) } }
	go(numbers, 0)
}

/// The product of the numbers. The product of no numbers is `1`.
product = (numbers : List(Int)) -> Int {
	go = (rest, acc) { rest |> ([]) { acc } & ([x, ..xs]) { go(xs, acc * x) } }
	go(numbers, 1)
}

_digits_result = (x : Int, base : Int) -> Result(List(Int), ()) {
	{ base < 2 } |>
		(True()) { Error(()) }
		& (False()) {
			go = (n, acc) {
				{ n < base } |>
					(True()) { [n, ..acc] }
					& (False()) { go(n / base, [n % base, ..acc]) }
			}
			Ok(go(abs(x), []))
		}
}

_undigits_result = (numbers : List(Int), base : Int) -> Result(Int, ()) {
	{ base < 2 } |>
		(True()) { Error(()) }
		& (False()) {
			go = (rest, acc) {
				rest |>
					([]) { Ok(acc) }
					& ([d, ..ds]) {
						{ d >= 0 && d < base } |>
							(True()) { go(ds, acc * base + d) }
							& (False()) { Error(()) }
					}
			}
			go(numbers, 0)
		}
}

_divide_result = (a : Int, by : Int) -> Result(Int, ()) {
	by |> (0) { Error(()) } & (_) { Ok(a / by) }
}

_remainder_result = (a : Int, by : Int) -> Result(Int, ()) {
	by |> (0) { Error(()) } & (_) { Ok(a % by) }
}

_modulo_result = (a : Int, by : Int) -> Result(Int, ()) {
	by |>
		(0) { Error(()) }
		& (_) {
			r = a % by
			{ r != 0 && { r < 0 } != { by < 0 } } |>
				(True()) { Ok(r + by) }
				& (False()) { Ok(r) }
		}
}

_floor_divide_result = (a : Int, by : Int) -> Result(Int, ()) {
	by |>
		(0) { Error(()) }
		& (_) {
			q = a / by
			{ a % by != 0 && { a < 0 } != { by < 0 } } |>
				(True()) { Ok(q - 1) }
				& (False()) { Ok(q) }
		}
}

/// `a + b`, as a function.
add = (a : Int, b : Int) -> Int { a + b }

/// `a - b`, as a function.
subtract = (a : Int, b : Int) -> Int { a - b }

/// `a * b`, as a function.
multiply = (a : Int, b : Int) -> Int { a * b }

/// The bits that are set in both numbers (two's complement).
bitwise_and = (x : Int, y : Int) -> Int { core.bit_and(x, y) }

/// The bits that are set in one or both numbers (two's complement).
bitwise_or = (x : Int, y : Int) -> Int { core.bit_or(x, y) }

/// The bits that are set in exactly one of the numbers (two's complement).
bitwise_xor = (x : Int, y : Int) -> Int { core.bit_xor(x, y) }

/// Every bit changed: `-x - 1`.
bitwise_not = (x : Int) -> Int { core.bit_not(x) }

/// `x` × 2^`y`.
bitwise_shift_left = (x : Int, y : Int) -> Int { core.shift_left(x, y) }

/// `x` ÷ 2^`y`, rounded down.
bitwise_shift_right = (x : Int, y : Int) -> Int { core.shift_right(x, y) }

/// Folds over the numbers from `from` to `to`, with `from` but without
/// `to`. It counts up or down, as needed.
///
/// ```i
/// int.range(0, 3, [], (acc, i) { [i, ..acc] })  // [2, 1, 0]
/// ```
range = <Acc, N>(
	from : Int,
	to : Int,
	with : Acc,
	run : (Acc, Int) <- N -> Acc
) -> Acc {
	step = { from <= to } |> (True()) { 1 } & (False()) { -1 }
	go = (i, acc) {
		{ i == to } |>
			(True()) { acc }
			& (False()) { go(i + step, run(acc, i)) }
	}
	go(from, with)
}

/// Reads a decimal number: an optional `-` or `+`, then one or more digits
/// `0` to `9`. Any other text raises `IntError`, which gives the offset and
/// the reason. Ints never overflow, so `"overflow"` is not a reason.
///
/// ```i
/// fail.catch(() { int.parse("-42") })  // Ok(-42)
/// fail.catch(() { int.parse("4.2") })  // Error(IntError(offset = 1, reason = "invalid digit"))
/// ```
///
/// Reports failure through `Fail(IntError)`.
parse = (text : String) -> Int { fail.from_result(_parse_result(text)) }

/// Reads a number in the given base, from 2 to 36: an optional `-` or `+`,
/// then one or more digits. Digits after `9` are the letters `a` to `z`, in
/// lower or upper case. A base outside 2 to 36, or any other text, raises
/// `IntError`, which gives the offset and the reason.
///
/// ```i
/// fail.catch(() { int.parse_base("ff", 16) })  // Ok(255)
/// fail.catch(() { int.parse_base("2", 2) })    // Error(IntError(offset = 0, reason = "digit out of range for base"))
/// ```
///
/// Reports failure through `Fail(IntError)`.
parse_base = (text : String, base : Int) -> Int {
	fail.from_result(_parse_base_result(text, base))
}

/// The number in the given base, from 2 to 36, with upper-case letters for
/// the digits after `9`. A base outside 2 to 36 raises `()`, because the
/// base is the whole failure and there is no text position to report.
///
/// ```i
/// fail.catch(() { int.to_base(255, 16) })  // Ok("FF")
/// fail.catch(() { int.to_base(-5, 2) })    // Ok("-101")
/// ```
///
/// Reports failure through `Fail(())`.
to_base = (x : Int, base : Int) -> String {
	fail.from_result(_to_base_result(x, base))
}

/// `base` multiplied by itself `of` times. A negative exponent raises
/// `()`, because the result would not be a whole number; the exponent is the
/// whole failure and there is no input position to report.
///
/// ```i
/// fail.catch(() { int.power(2, 10) })  // Ok(1024)
/// ```
///
/// Reports failure through `Fail(())`.
power = (base : Int, of : Int) -> Int {
	fail.from_result(_power_result(base, of))
}

/// The square root as a Float. A negative number raises `()`, because the
/// operation itself names the domain and there is no input position to
/// report.
///
/// ```i
/// fail.catch(() { int.square_root(16) })  // Ok(4.0)
/// ```
///
/// Reports failure through `Fail(())`.
square_root = (x : Int) -> Float { fail.from_result(_square_root_result(x)) }

/// The digits of a number in a base of 2 or more, highest first. The sign
/// is not kept. A base less than 2 raises `()`, because the base is the
/// whole failure and there is no input position to report.
///
/// ```i
/// fail.catch(() { int.digits(234, 10) })  // Ok([2, 3, 4])
/// ```
///
/// Reports failure through `Fail(())`.
digits = (x : Int, base : Int) -> List(Int) {
	fail.from_result(_digits_result(x, base))
}

/// The number made from digits in a base of 2 or more, highest first. A
/// base less than 2, or a digit that is not from `0` to `base - 1`, raises
/// `()`, because the digit list is the whole failure and there is no text
/// position to report.
///
/// ```i
/// fail.catch(() { int.undigits([2, 3, 4], 10) })  // Ok(234)
/// ```
///
/// Reports failure through `Fail(())`.
undigits = (numbers : List(Int), base : Int) -> Int {
	fail.from_result(_undigits_result(numbers, base))
}

/// `a / by`, rounded toward zero, raising `()` when `by` is `0`. A zero
/// divisor is the whole domain failure, so there is no input position to
/// report.
///
/// Reports failure through `Fail(())`.
divide = (a : Int, by : Int) -> Int { fail.from_result(_divide_result(a, by)) }

/// The remainder of `a / by`, with the sign of `a`, raising `()` when
/// `by` is `0`. A zero divisor is the whole domain failure, so there is no
/// input position to report.
///
/// ```i
/// fail.catch(() { int.remainder(-13, 3) })  // Ok(-1)
/// ```
///
/// Reports failure through `Fail(())`.
remainder = (a : Int, by : Int) -> Int {
	fail.from_result(_remainder_result(a, by))
}

/// The remainder of `a` divided by `by`, rounded down, with the sign of
/// `by`, raising `()` when `by` is `0`. A zero divisor is the whole domain
/// failure, so there is no input position to report.
///
/// ```i
/// fail.catch(() { int.modulo(-13, 3) })  // Ok(2)
/// ```
///
/// Reports failure through `Fail(())`.
modulo = (a : Int, by : Int) -> Int { fail.from_result(_modulo_result(a, by)) }

/// `a / by`, rounded down, raising `()` when `by` is `0`. A zero divisor is
/// the whole domain failure, so there is no input position to report.
///
/// ```i
/// fail.catch(() { int.floor_divide(-7, 2) })  // Ok(-4)
/// ```
///
/// Reports failure through `Fail(())`.
floor_divide = (a : Int, by : Int) -> Int {
	fail.from_result(_floor_divide_result(a, by))
}
