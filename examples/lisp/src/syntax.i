// SPDX-License-Identifier: GPL-3.0-or-later

// The shapes of forms that can be taken apart without evaluating anything.

(
	(#InvalidSyntax, #Null, #Pair, #Symbol, Value) = lisp/values,
)

(
	is_special,
	definition,
	unzip,
)

special_forms = arrays.of("quote", "if", "cond", "lambda", "let", "begin", "and", "or", "set!", "define")

// is_special reports whether 'name' is the keyword of a special form.
is_special = (name : String) -> Bool { arrays.contains(special_forms, name) }

// definition returns the name and the expression of a 'define', which has two shapes, if 'form' is one.
definition : (Value) -> Option[(String, Value)] =
	  (#Pair(#Symbol("define"), #Pair(#Symbol(name), #Pair(expression, #Null())))) { #Some((name, expression)) }
	& (#Pair(#Symbol("define"), #Pair(#Pair(#Symbol(name), parameters), forms))) {
		#Some((name, #Pair(#Symbol("lambda"), #Pair(parameters, forms))))
	}
	& (_) { #None() }

// unzip splits the bindings of a 'let' into a list of names and a list of expressions. It raises '#InvalidSyntax' if
// they are not pairs of a name and an expression.
unzip = (bindings : Value) -> (Value, Value) { split(bindings, #Nil(), #Nil()) }

// split is 'unzip' with the names and expressions so far, the last one first.
split = (bindings : Value, names : List[Value], expressions : List[Value]) -> (Value, Value) {
	bindings
	|> (#Null()) { (values.from_list(lists.reverse(names)), values.from_list(lists.reverse(expressions))) }
	 & (#Pair(#Pair(name, #Pair(expression, #Null())), others)) {
		split(others, #Cons(name, names), #Cons(expression, expressions))
	 }
	 & (_) { raise(#InvalidSyntax(name = "let", form = bindings)) }
}
