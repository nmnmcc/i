// SPDX-License-Identifier: GPL-3.0-or-later

// Scheme values, the errors that a Scheme program can make, and conversion between Scheme lists and i lists.

(
	Value,
	Env,
	Error,
	#Integer(..),
	#Real(..),
	#Text(..),
	#Symbol(..),
	#Null(..),
	#Pair(..),
	#Closure(..),
	#Primitive(..),
	#Void(..),
	#Unbound(..),
	#InvalidArguments(..),
	#NotAProcedure(..),
	#InvalidSyntax(..),
	#Arity(..),
	#Unreadable(..),
	of_list,
	to_list,
)

#Integer = (Int)
#Real = (Float)
#Text = (String)
#Symbol = (String)
#Null = ()
#Pair = (Value, Value)
// A name, parameters, a body, and the environment in which the procedure was made.
#Closure = (String, Value, Value, Env)
#Primitive = (String)
// The result of a form that has none, such as 'define'.
#Void = ()

// The booleans of Scheme are those of i.
Value = #Integer | #Real | #Text | #Symbol | #Null | #Pair | #Closure | #Primitive | #Void | Bool

// The local names in a scope, each with its location in the heap.
Env = #Map[String, Int]

#Unbound = (String)
#InvalidArguments = (String, List[Value])
#NotAProcedure = (Value)
#InvalidSyntax = (String, Value)
#Arity = (String, Int, Int)
#Unreadable = (String)
Error = #Unbound | #InvalidArguments | #NotAProcedure | #InvalidSyntax | #Arity | #Unreadable

// The Scheme list of the elements.
of_list = (items : List[Value]) -> Value {
	lists.fold_back(items, #Null(), (tail : Value, head : Value) -> Value { #Pair(head, tail) })
}

// The elements of a Scheme list.
to_list =
	  (#Null()) { #Nil() }
	& (#Pair(head, tail)) { #Cons(head, to_list(tail)) }
	& (value : Value) { raise(#InvalidSyntax("list", value)) }
