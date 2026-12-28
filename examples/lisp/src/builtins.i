// SPDX-License-Identifier: GPL-3.0-or-later

// The primitive procedures, which need no environment. The evaluator implements 'apply'.

(
	lisp/printer,
	(#Closure, #Integer, #InvalidArguments, #Null, #Pair, #Primitive, #Real, #Symbol, #Void, Value) = lisp/values,
)

(
	names,
	call,
)

// names are the names of the primitive procedures.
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

// Arithmetic is an operator that works on integers and on reals.
Arithmetic = (Int, Int) -> Int & (Float, Float) -> Float

// Comparison is a comparison of integers and of reals.
Comparison = (Int, Int) -> Bool & (Float, Float) -> Bool

// call applies the primitive procedure 'name' to the arguments. It raises '#InvalidArguments' where it cannot, as it
// always does for 'error'.
call = (name : String, arguments : List[Value]) <- (console : #Console) -> Value {
	(name, arguments)
	|> (("+", _)) { accumulate(name, #Integer(0), arguments, (first, second) { first + second }) }
	 & (("*", _)) { accumulate(name, #Integer(1), arguments, (first, second) { first * second }) }
	 & (("-", #Cons(x, #Nil()))) { arithmetic(name, #Integer(0), x, (first, second) { first - second }) }
	 & (("-", #Cons(x, rest))) { accumulate(name, x, rest, (first, second) { first - second }) }
	 & (("/", #Cons(x, #Cons(y, #Nil())))) { divide(x, y) }
	 & (("=", #Cons(x, #Cons(y, #Nil())))) { compare_numbers(name, x, y, (first, second) { first == second }) }
	 & (("<", #Cons(x, #Cons(y, #Nil())))) { compare_numbers(name, x, y, (first, second) { first < second }) }
	 & ((">", #Cons(x, #Cons(y, #Nil())))) { compare_numbers(name, x, y, (first, second) { first > second }) }
	 & (("<=", #Cons(x, #Cons(y, #Nil())))) { compare_numbers(name, x, y, (first, second) { first <= second }) }
	 & ((">=", #Cons(x, #Cons(y, #Nil())))) { compare_numbers(name, x, y, (first, second) { first >= second }) }
	 & (("quotient", #Cons(#Integer(first), #Cons(#Integer(second), #Nil())))) {
		#Integer(first / nonzero(name, second))
	 }
	 & (("remainder", #Cons(#Integer(first), #Cons(#Integer(second), #Nil())))) {
		#Integer(first % nonzero(name, second))
	 }
	 & (("modulo", #Cons(#Integer(first), #Cons(#Integer(second), #Nil())))) {
		divisor = nonzero(name, second)
		#Integer({ first % divisor + divisor } % divisor)
	 }
	 & (("car", #Cons(#Pair(head, _), #Nil()))) { head }
	 & (("cdr", #Cons(#Pair(_, tail), #Nil()))) { tail }
	 & (("cons", #Cons(head, #Cons(tail, #Nil())))) { #Pair(head, tail) }
	 & (("list", _)) { values.from_list(arguments) }
	 & (("null?", #Cons(x, #Nil()))) { x == #Null() }
	 & (("pair?", #Cons(x, #Nil()))) { x |> (#Pair(..)) { #True() } & (_) { #False() } }
	 & (("symbol?", #Cons(x, #Nil()))) { x |> (#Symbol(_)) { #True() } & (_) { #False() } }
	 & (("number?", #Cons(x, #Nil()))) { x |> (_ : #Integer | #Real) { #True() } & (_) { #False() } }
	 & (("procedure?", #Cons(x, #Nil()))) { x |> (_ : #Closure | #Primitive) { #True() } & (_) { #False() } }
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
	 & (_) { raise(#InvalidArguments(name = name, arguments = arguments)) }
}

// arithmetic returns an integer if both operands are integers, and a real otherwise.
arithmetic = (name : String, first : Value, second : Value, operate : Arithmetic) -> Value {
	(first, second)
	|> ((#Integer(x), #Integer(y))) { #Integer(operate(x, y)) }
	 & (_) { #Real(operate(to_real(name, first), to_real(name, second))) }
}

compare_numbers = (name : String, first : Value, second : Value, test : Comparison) -> Bool {
	(first, second)
	|> ((#Integer(x), #Integer(y))) { test(x, y) }
	 & (_) { test(to_real(name, first), to_real(name, second)) }
}

accumulate = (name : String, first : Value, rest : List[Value], operate : Arithmetic) -> Value {
	lists.fold(rest, first, (total, next) -> Value { arithmetic(name, total, next, operate) })
}

// divide returns an integer if both operands are integers that divide evenly, and a real otherwise.
divide = (first : Value, second : Value) -> Value {
	(first, second)
	|> ((#Integer(x), #Integer(y)) ? x % nonzero("/", y) == 0) { #Integer(x / y) }
	 & (_) { #Real(to_real("/", first) / to_real("/", second)) }
}

to_real = (name : String, value : Value) -> Float {
	value
	|> (#Integer(number)) { to_float(number) }
	 & (#Real(number)) { number }
	 & (_) { raise(#InvalidArguments(name = name, arguments = #Cons(value, #Nil()))) }
}

nonzero = (name : String, divisor : Int) -> Int {
	@if(divisor == 0, raise(#InvalidArguments(name = name, arguments = #Cons(#Integer(0), #Nil()))), divisor)
}
