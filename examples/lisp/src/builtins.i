// SPDX-License-Identifier: GPL-3.0-or-later

// The primitive procedures, which need no environment. The evaluator implements 'apply'.

(
	lisp/printer,
	(#BadArguments, #Closure, #Integer, #Null, #Pair, #Primitive, #Real, #Symbol, #Void, Value) = lisp/values,
)

(
	names,
	call,
)

names = arrays.of(
	"+",
	"-",
	"*",
	"/",
	"=",
	"<",
	">",
	"<=",
	">=",
	"quotient",
	"remainder",
	"modulo",
	"car",
	"cdr",
	"cons",
	"list",
	"null?",
	"pair?",
	"symbol?",
	"number?",
	"procedure?",
	"eq?",
	"equal?",
	"not",
	"display",
	"write",
	"newline",
	"apply",
	"error",
)

// Operators that work on integers and on reals.
Arithmetic = (Int, Int) -> Int & (Float, Float) -> Float
Comparison = (Int, Int) -> Bool & (Float, Float) -> Bool

call = (name : String, arguments : List[Value]) <- (console : #Console) -> Value {
	(name, arguments)
	|> (("+", _)) { accumulate(name, #Integer(0), arguments, (a, b) { a + b }) }
	 & (("*", _)) { accumulate(name, #Integer(1), arguments, (a, b) { a * b }) }
	 & (("-", #Cons(x, #Nil()))) { arithmetic(name, #Integer(0), x, (a, b) { a - b }) }
	 & (("-", #Cons(x, rest))) { accumulate(name, x, rest, (a, b) { a - b }) }
	 & (("/", #Cons(x, #Cons(y, #Nil())))) { divide(x, y) }
	 & (("=", #Cons(x, #Cons(y, #Nil())))) { compare_numbers(name, x, y, (a, b) { a == b }) }
	 & (("<", #Cons(x, #Cons(y, #Nil())))) { compare_numbers(name, x, y, (a, b) { a < b }) }
	 & ((">", #Cons(x, #Cons(y, #Nil())))) { compare_numbers(name, x, y, (a, b) { a > b }) }
	 & (("<=", #Cons(x, #Cons(y, #Nil())))) { compare_numbers(name, x, y, (a, b) { a <= b }) }
	 & ((">=", #Cons(x, #Cons(y, #Nil())))) { compare_numbers(name, x, y, (a, b) { a >= b }) }
	 & (("quotient", #Cons(#Integer(a), #Cons(#Integer(b), #Nil())))) { #Integer(a / nonzero(name, b)) }
	 & (("remainder", #Cons(#Integer(a), #Cons(#Integer(b), #Nil())))) { #Integer(a % nonzero(name, b)) }
	 & (("modulo", #Cons(#Integer(a), #Cons(#Integer(b), #Nil())))) {
		divisor = nonzero(name, b)
		#Integer({ a % divisor + divisor } % divisor)
	 }
	 & (("car", #Cons(#Pair(head, _), #Nil()))) { head }
	 & (("cdr", #Cons(#Pair(_, tail), #Nil()))) { tail }
	 & (("cons", #Cons(head, #Cons(tail, #Nil())))) { #Pair(head, tail) }
	 & (("list", _)) { values.of_list(arguments) }
	 & (("null?", #Cons(x, #Nil()))) { x == #Null() }
	 & (("pair?", #Cons(x, #Nil()))) { x |> (#Pair(..)) { #True() } & (_) { #False() } }
	 & (("symbol?", #Cons(x, #Nil()))) { x |> (#Symbol(_)) { #True() } & (_) { #False() } }
	 & (("number?", #Cons(x, #Nil()))) { x |> (#Integer(_)) { #True() } & (#Real(_)) { #True() } & (_) { #False() } }
	 & (("procedure?", #Cons(x, #Nil()))) {
		x |> (#Closure(..)) { #True() } & (#Primitive(_)) { #True() } & (_) { #False() }
	 }
	 & (("eq?", #Cons(x, #Cons(y, #Nil())))) { x == y }
	 & (("equal?", #Cons(x, #Cons(y, #Nil())))) { x == y }
	 & (("not", #Cons(x, #Nil()))) { x == #False() }
	 & (("display", #Cons(x, #Nil()))) {
		console.write(printer.display(x))
		#Void()
	 }
	 & (("write", #Cons(x, #Nil()))) {
		console.write(printer.write(x))
		#Void()
	 }
	 & (("newline", #Nil())) {
		print("")
		#Void()
	 }
	 // This also implements 'error', whose only effect is to fail with its arguments.
	 & (_) { raise(#BadArguments(name, arguments)) }
}

// The result is an integer if both operands are integers, and a real otherwise.
arithmetic = (name : String, a : Value, b : Value, operate : Arithmetic) -> Value {
	(a, b)
	|> ((#Integer(x), #Integer(y))) { #Integer(operate(x, y)) }
	 & (_) { #Real(operate(to_real(name, a), to_real(name, b))) }
}

compare_numbers = (name : String, a : Value, b : Value, test : Comparison) -> Bool {
	(a, b)
	|> ((#Integer(x), #Integer(y))) { test(x, y) }
	 & (_) { test(to_real(name, a), to_real(name, b)) }
}

accumulate = (name : String, first : Value, rest : List[Value], operate : Arithmetic) -> Value {
	lists.fold(rest, first, (total : Value, next : Value) -> Value { arithmetic(name, total, next, operate) })
}

// Integers that do not divide evenly give a real.
divide = (a : Value, b : Value) -> Value {
	(a, b)
	|> ((#Integer(x), #Integer(y)) ? x % nonzero("/", y) == 0) { #Integer(x / y) }
	 & (_) { #Real(to_real("/", a) / to_real("/", b)) }
}

to_real = (name : String, value : Value) -> Float {
	value
	|> (#Integer(n)) { to_float(n) }
	 & (#Real(x)) { x }
	 & (_) { raise(#BadArguments(name, #Cons(value, #Nil()))) }
}

nonzero = (name : String, divisor : Int) -> Int {
	@if(divisor == 0, raise(#BadArguments(name, #Cons(#Integer(0), #Nil()))), divisor)
}
