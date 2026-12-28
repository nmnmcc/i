// SPDX-License-Identifier: GPL-3.0-or-later

// Scheme values, the errors that a Scheme program can make, and conversion between Scheme lists and i lists.

(
	#Integer(..),
	#Real(..),
	#Text(..),
	#Symbol(..),
	#Null(..),
	#Pair(..),
	#Closure(..),
	#Primitive(..),
	#Void(..),
	Value,
	Env,
	#Unbound(..),
	#InvalidArguments(..),
	#NotAProcedure(..),
	#InvalidSyntax(..),
	#InvalidArity(..),
	#UnterminatedString(..),
	#UnexpectedEnd(..),
	#UnopenedList(..),
	ReadError,
	SchemeError,
	from_list,
	to_list,
)

#Integer = (Int)
#Real = (Float)
#Text = (String)
#Symbol = (String)

// #Null is the empty list.
#Null = ()

// #Pair is a pair: the first element of a list, and the rest of the list.
#Pair = (Value, Value)

// A #Closure is a procedure that a program makes: its name, its parameters and body as Scheme data, and the names that
// were in scope where it was made.
#Closure = (name = String, parameters = Value, forms = Value, env = Env)

// A #Primitive is a procedure of the interpreter, by its name.
#Primitive = (String)

// #Void is the result of a form that has none, such as 'define'.
#Void = ()

// Value is a value of Scheme: a number, a text, a symbol, a list, or a procedure. The booleans of Scheme are those of
// i.
Value = #Integer | #Real | #Text | #Symbol | #Null | #Pair | #Closure | #Primitive | #Void | Bool

// Env is the local names of a scope, each with its location in the heap.
Env = #Map[String, Int]

// #Unbound says that a variable has no value.
#Unbound = (name = String)

// #InvalidArguments says that a procedure cannot take its arguments.
#InvalidArguments = (name = String, arguments = List[Value])

// #NotAProcedure says that a program applies a value that is not a procedure.
#NotAProcedure = (value = Value)

// #InvalidSyntax says that a form, such as a 'let', is not written as it has to be.
#InvalidSyntax = (name = String, form = Value)

// #InvalidArity says that a procedure got another number of arguments than it takes.
#InvalidArity = (name = String, expected = Int, count = Int)

// #UnterminatedString says that a string has no closing quote.
#UnterminatedString = ()

// #UnexpectedEnd says that a source text ends inside a datum, such as a list without its ')'.
#UnexpectedEnd = ()

// #UnopenedList says that a ')' closes no list.
#UnopenedList = ()

// ReadError is why a source text is not Scheme.
ReadError = #UnterminatedString | #UnexpectedEnd | #UnopenedList

// SchemeError is a mistake of a Scheme program.
SchemeError = #Unbound | #InvalidArguments | #NotAProcedure | #InvalidSyntax | #InvalidArity | ReadError

// from_list returns the Scheme list of the items.
from_list = (items : List[Value]) -> Value { lists.fold_back(items, #Null(), (tail, head) { #Pair(head, tail) }) }

// to_list returns the elements of a Scheme list. It raises '#InvalidSyntax' if 'value' does not end as a list does.
to_list = (value : Value) -> List[Value] { collect(value, #Nil()) }

// collect returns the items, which are held the last one first, followed by the elements of the list 'value'.
collect = (value : Value, items : List[Value]) -> List[Value] {
	value
	|> (#Null()) { lists.reverse(items) }
	 & (#Pair(head, tail)) { collect(tail, #Cons(head, items)) }
	 & (_) { raise(#InvalidSyntax(name = "list", form = value)) }
}
