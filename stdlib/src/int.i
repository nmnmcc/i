//// Functions for `Int`, the type of whole numbers of any size.
////
//// Ints never overflow. `a / b` rounds toward zero, `a % b` has the
//// sign of `a`, and both are `0` when `b` is `0`. The functions `divide`,
//// `remainder`, `modulo`, and `floor_divide` raise `ZeroDivisor` for `0`
//// instead.
////
//// Every failure raises one `IntError` through `Fail(IntError)`: the name of
//// the function, its input, and an `IntProblem` that says what is wrong. A
//// problem with a place in the input text (`BadText`, `BadDigit`) has its
//// offset; the others have no data.
////
//// Stability: stable. Since: 1.0.0.
(
	i/core
	order = (Order, Less, Equal, Greater) = i/order
)

(
	to_string
	IntError(..)
	IntProblem(..)
	parse
	to_base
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
	bit_and
	bit_or
	bit_xor
	bit_not
	shift_left
	shift_right
	range
)

BadText = (offset = Int)
BadDigit = (offset = Int)
BadRadix = ()
BadExponent = ()
ZeroDivisor = ()
NegativeRoot = ()
OutOfRange = ()
/// What is wrong in a failed operation of `i/int`:
///
/// - `BadText(offset)`: `parse` found text that is not a number: empty
///   text, a sign with no digits after it, or a byte that is not a digit (a
///   letter is a digit only in a base above 10). `offset` is the UTF-8 byte
///   offset of that byte, or the end of the text when digits are missing.
/// - `BadDigit(offset)`: `parse` found a digit that is not less than the
///   base. `offset` is its UTF-8 byte offset in the text.
/// - `BadRadix`: a base that the function does not take (`parse` and
///   `to_base` take 2 to 36; `digits` and `undigits` take 2 or more).
/// - `BadExponent`: a negative exponent for `power`.
/// - `ZeroDivisor`: a divisor of `0`.
/// - `NegativeRoot`: the square root of a negative number.
/// - `OutOfRange`: a number outside the range the function takes: a digit
///   of `undigits` that is not from `0` to `base - 1`, or a number too big
///   for a Float for `to_float`.
IntProblem = BadText
	| BadDigit
	| BadRadix
	| BadExponent
	| ZeroDivisor
	| NegativeRoot
	| OutOfRange

/// A failed operation of `i/int`: the name of the function, its input (the
/// text for `parse`, and else the arguments as `core.inspect` writes them),
/// and what is wrong.
IntError = (operation = String, input = String, reason = IntProblem)

// The value of `result`, or its problem raised as an `IntError`.
checked = <A>(
	operation : String,
	input : String,
	result : Result(A, IntProblem)
) <- (error : Fail(IntError)) -> A {
	result |>
		(Ok(value)) { value }
		& (Error(reason)) {
			error.raise(
				IntError(operation = operation, input = input, reason = reason),
			)
		}
}

/// The number in decimal digits, with `-` before a negative number.
///
/// ```i
/// int.to_string(-42)  // "-42"
/// ```
to_string = (x : Int) -> String { core.inspect(x) }

_parse_result = (text : String, base : Int) -> Result(Int, IntProblem) {
	{ base >= 2 && base <= 36 } |>
		(False()) { Error(BadRadix()) }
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
) -> Result(Int, IntProblem) {
	bytes |>
		(<<>>) {
			seen |>
				(True()) { Ok(acc) }
				& (False()) { Error(BadText(offset = at)) }
		}
		& (<<byte, rest:bytes>>) {
			d = digit_value(byte)
			{ d >= 0 && d < base } |>
				(True()) {
					parse_digits(rest, base, acc * base + d, True(), at + 1)
				}
				& (False()) {
					// A letter is a digit only in a base above 10.
					{ d >= 0 && { byte < 58 || base > 10 } } |>
						(True()) { Error(BadDigit(offset = at)) }
						& (False()) { Error(BadText(offset = at)) }
				}
		}
		& (_) { Error(BadText(offset = at)) }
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

_to_base_result = (x : Int, base : Int) -> Result(String, IntProblem) {
	{ base >= 2 && base <= 36 } |>
		(False()) { Error(BadRadix()) }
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

// The least Int whose nearest Float is not finite: halfway between the
// greatest finite Float, (2^53 - 1) × 2^971, and 2^1024.
float_limit = 179769313486231580793728971405303415079934132710037826936173778980444968292764750946649017977587207096330286416692887910946555547851940402630657488671505820681908902000708383676273854845817711531764475730270069855571366959622842914819860834936475292719074168444365510704342711559699508093042880177904174497792

/// The nearest Float. A number too big for a Float raises `OutOfRange`.
///
/// ```i
/// fail.catch(() { int.to_float(3) })  // Ok(3.0)
/// ```
to_float = (x : Int) -> Float {
	checked(
		"to_float",
		core.inspect(x),
		{
			{ abs(x) < float_limit } |>
				(True()) { Ok(core.to_float(x)) }
				& (False()) { Error(OutOfRange()) }
		},
	)
}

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

_power_result = (base : Int, of : Int) -> Result(Int, IntProblem) {
	{ of < 0 } |>
		(True()) { Error(BadExponent()) }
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

_square_root_result = (x : Int) -> Result(Float, IntProblem) {
	{ x < 0 } |>
		(True()) { Error(NegativeRoot()) }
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

_digits_result = (x : Int, base : Int) -> Result(List(Int), IntProblem) {
	{ base < 2 } |>
		(True()) { Error(BadRadix()) }
		& (False()) {
			go = (n, acc) {
				{ n < base } |>
					(True()) { [n, ..acc] }
					& (False()) { go(n / base, [n % base, ..acc]) }
			}
			Ok(go(abs(x), []))
		}
}

_undigits_result = (numbers : List(Int), base : Int) -> Result(
	Int,
	IntProblem,
) {
	{ base < 2 } |>
		(True()) { Error(BadRadix()) }
		& (False()) {
			go = (rest, acc) {
				rest |>
					([]) { Ok(acc) }
					& ([d, ..ds]) {
						{ d >= 0 && d < base } |>
							(True()) { go(ds, acc * base + d) }
							& (False()) { Error(OutOfRange()) }
					}
			}
			go(numbers, 0)
		}
}

_divide_result = (a : Int, by : Int) -> Result(Int, IntProblem) {
	by |> (0) { Error(ZeroDivisor()) } & (_) { Ok(a / by) }
}

_remainder_result = (a : Int, by : Int) -> Result(Int, IntProblem) {
	by |> (0) { Error(ZeroDivisor()) } & (_) { Ok(a % by) }
}

_modulo_result = (a : Int, by : Int) -> Result(Int, IntProblem) {
	by |>
		(0) { Error(ZeroDivisor()) }
		& (_) {
			r = a % by
			{ r != 0 && { r < 0 } != { by < 0 } } |>
				(True()) { Ok(r + by) }
				& (False()) { Ok(r) }
		}
}

_floor_divide_result = (a : Int, by : Int) -> Result(Int, IntProblem) {
	by |>
		(0) { Error(ZeroDivisor()) }
		& (_) {
			q = a / by
			{ a % by != 0 && { a < 0 } != { by < 0 } } |>
				(True()) { Ok(q - 1) }
				& (False()) { Ok(q) }
		}
}

/// The bits that are set in both numbers (two's complement).
///
/// ```i
/// int.bit_and(12, 10)  // 8
/// ```
bit_and = (x : Int, y : Int) -> Int { core.bit_and(x, y) }

/// The bits that are set in one or both numbers (two's complement).
///
/// ```i
/// int.bit_or(12, 10)  // 14
/// ```
bit_or = (x : Int, y : Int) -> Int { core.bit_or(x, y) }

/// The bits that are set in exactly one of the numbers (two's complement).
///
/// ```i
/// int.bit_xor(12, 10)  // 6
/// ```
bit_xor = (x : Int, y : Int) -> Int { core.bit_xor(x, y) }

/// Every bit changed: `-x - 1`.
///
/// ```i
/// int.bit_not(5)  // -6
/// ```
bit_not = (x : Int) -> Int { core.bit_not(x) }

/// `x` × 2^`y`.
///
/// ```i
/// int.shift_left(3, 2)  // 12
/// ```
shift_left = (x : Int, y : Int) -> Int { core.shift_left(x, y) }

/// `x` ÷ 2^`y`, rounded down.
///
/// ```i
/// int.shift_right(-7, 1)  // -4
/// ```
shift_right = (x : Int, y : Int) -> Int { core.shift_right(x, y) }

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

/// Reads a number. `parse(text)` reads decimal digits; `parse(text, base)`
/// reads digits in a base from 2 to 36, where the digits after `9` are the
/// letters `a` to `z`, in lower or upper case. The text is an optional `-`
/// or `+`, then one or more digits. Ints never overflow, so a number is never
/// too big. Other text raises `BadText` or `BadDigit` with the byte offset,
/// and a base outside 2 to 36 raises `BadRadix`.
///
/// ```i
/// fail.catch(() { int.parse("-42") })  // Ok(-42)
/// fail.catch(() { int.parse("ff", 16) })  // Ok(255)
/// fail.catch(() { int.parse("4.2") })  // Error(IntError(input = "4.2", operation = "parse", reason = BadText(offset = 1)))
/// fail.catch(() { int.parse("2", 2) })  // Error(IntError(input = "2", operation = "parse", reason = BadDigit(offset = 0)))
/// ```
parse =
	(text : String) -> Int { checked("parse", text, _parse_result(text, 10)) }
	& (text : String, base : Int) -> Int {
		checked("parse", text, _parse_result(text, base))
	}

/// The number in the given base, from 2 to 36, with upper-case letters for
/// the digits after `9`. A base outside 2 to 36 raises `BadRadix`. For
/// decimal digits, `to_string` needs no `Fail`.
///
/// ```i
/// fail.catch(() { int.to_base(255, 16) })  // Ok("FF")
/// fail.catch(() { int.to_base(-5, 2) })  // Ok("-101")
/// ```
to_base = (x : Int, base : Int) -> String {
	checked("to_base", core.inspect((x, base)), _to_base_result(x, base))
}

/// `base` multiplied by itself `of` times. A negative exponent raises
/// `BadExponent`, because the result would not be a whole number.
///
/// ```i
/// fail.catch(() { int.power(2, 10) })  // Ok(1024)
/// ```
power = (base : Int, of : Int) -> Int {
	checked("power", core.inspect((base, of)), _power_result(base, of))
}

/// The square root as a Float. A negative number raises `NegativeRoot`.
///
/// ```i
/// fail.catch(() { int.square_root(16) })  // Ok(4.0)
/// ```
square_root = (x : Int) -> Float {
	checked("square_root", core.inspect(x), _square_root_result(x))
}

/// The digits of a number in a base of 2 or more, highest first. The sign
/// is not kept. A base less than 2 raises `BadRadix`.
///
/// ```i
/// fail.catch(() { int.digits(234, 10) })  // Ok([2, 3, 4])
/// ```
digits = (x : Int, base : Int) -> List(Int) {
	checked("digits", core.inspect((x, base)), _digits_result(x, base))
}

/// The number made from digits in a base of 2 or more, highest first. A
/// base less than 2 raises `BadRadix`, and a digit that is not from `0` to
/// `base - 1` raises `OutOfRange`.
///
/// ```i
/// fail.catch(() { int.undigits([2, 3, 4], 10) })  // Ok(234)
/// ```
undigits = (numbers : List(Int), base : Int) -> Int {
	checked(
		"undigits",
		core.inspect((numbers, base)),
		_undigits_result(numbers, base),
	)
}

/// `a / by`, rounded toward zero. A divisor of `0` raises `ZeroDivisor`.
///
/// ```i
/// fail.catch(() { int.divide(7, 2) })  // Ok(3)
/// ```
divide = (a : Int, by : Int) -> Int {
	checked("divide", core.inspect((a, by)), _divide_result(a, by))
}

/// The remainder of `a / by`, with the sign of `a`. A divisor of `0`
/// raises `ZeroDivisor`.
///
/// ```i
/// fail.catch(() { int.remainder(-13, 3) })  // Ok(-1)
/// ```
remainder = (a : Int, by : Int) -> Int {
	checked("remainder", core.inspect((a, by)), _remainder_result(a, by))
}

/// The remainder of `a` divided by `by`, rounded down, with the sign of
/// `by`. A divisor of `0` raises `ZeroDivisor`.
///
/// ```i
/// fail.catch(() { int.modulo(-13, 3) })  // Ok(2)
/// ```
modulo = (a : Int, by : Int) -> Int {
	checked("modulo", core.inspect((a, by)), _modulo_result(a, by))
}

/// `a / by`, rounded down. A divisor of `0` raises `ZeroDivisor`.
///
/// ```i
/// fail.catch(() { int.floor_divide(-7, 2) })  // Ok(-4)
/// ```
floor_divide = (a : Int, by : Int) -> Int {
	checked("floor_divide", core.inspect((a, by)), _floor_divide_result(a, by))
}
