// SPDX-License-Identifier: GPL-3.0-or-later

// Functions take and return numbers and Booleans as they are in C. Each part of this program reaches a place where such a
// number becomes a value, or the other way around, or where a number looks like the word that reports a failure.
(
	hypotenuse,
	halved,
	both,
	size,
	lost,
	stored,
)

// hypotenuse takes and returns floating-point numbers.
hypotenuse : (x : Float, y : Float) -> Float = @extern("number_hypotenuse", pure = #True(), plain = #True())
// halved fails for an odd number.
halved : (Int) -> Int = @extern("number_halved", pure = #True(), plain = #True())
// both fails if the two differ.
both : (Bool, Bool) -> Bool = @extern("number_both", pure = #True(), plain = #True())
// size borrows the array.
size : [A](Array[A], unit : Int) -> Int = @extern("number_size", pure = #True(), plain = #True())
// lost returns the number that stands for a failure, without one.
lost : () -> Int = @extern("number_lost", pure = #True(), plain = #True())
// stored returns a value of its own.
stored : (Float) -> (Float, Float) = @extern("number_stored", pure = #True(), plain = #True())

from_bits : (Int) -> Float = @extern("i_n_from_bits", pure = #True(), plain = #True())

recover : [A, N](body : () <- (..N) -> A, failed : (String) -> A) <- (..N) -> A = @extern("i_p_recover", pure = #True())

attempted = (action : () -> Int) -> String { recover(() { show(action()) }, (message) { message }) }

reported = (action : () <- (#Fail[String]) -> String) -> String {
	catch(action) |> (#Ok(text)) { text } & (#Error(message)) { "failed: " <> message }
}

even = (n : Int) -> Bool { @if(n == 0, #True(), odd(n - 1)) }

odd = (n : Int) -> Bool { @if(n == 0, #False(), even(n - 1)) }

// The last call of 'mixed' returns a counted value, so 'mixed' does as well.
mixed = [A](items : Array[A], other : A) -> A { @if(arrays.is_empty(items), other, arrays.at(items, 0)) }

number = (n : Int) -> Int { @if(n > 0, number(n - 1), mixed(arrays.of(), -2147483647)) }

// The argument is only read, and can be a large number that has just been made.
shown = (n : Int | String) -> String { n |> (_ : Int) { "a number" } & (text : String) { text } }

small = (n : 1 | 2) -> Int { n |> (1) { 10 } & (2) { 20 } }

checked = (n : Int) <- (_ : #Fail[String]) -> Int { @if(n > 2, raise("large"), n * 4611686018427387904 / 2) }

main = () {
	print(show((hypotenuse(3.0, 4.0), halved(10), both(#True(), #True()), size(arrays.of("a", "b"), 3), lost(), stored(0.5))))
	print(show((arrays.map(arrays.of(2, 4), halved), arrays.map(arrays.of(1.0, 2.0), (x) { hypotenuse(y = x, x = 0.0) }))))
	print(show((lost() == -2147483647, number(3), -lost(), even(100001), odd(100001))))
	print(show((math.shift_left(1, 63), math.shift_right(-1, 1), math.shift_left(1, 64), math.bit_xor(-1, 5))))
	nan = math.sqrt(-1.0)
	print(show((nan == nan, math.is_nan(nan), math.is_nan(from_bits(-2147483647)), hash(0.0) == hash(-0.0))))
	print(show(arrays.map(arrays.of(1, 9223372036854775807), (n) { shown(n + 0) })))
	print(show((small(2), to_int(2.9), to_float(3), compare("a", "b"), strings.code_at("abc", 1))))
	print(reported(() { show(checked(1)) }))
	print(reported(() { show(checked(3)) }))
	arrays.each(arrays.of(() { halved(3) }, () { to_int(nan) }, () { math.shift_left(1, -1) }, () { arrays.at(arrays.of(1), 1) }, () { strings.code_at("", 0) }), (action) {
		print(attempted(action))
	})
	print(attempted(() { @if(both(#True(), #False()), 1, 2) }))
	print(attempted(() { 9223372036854775807 + size(arrays.of(1), 1) }))
}
