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

is_special = (name : String) { arrays.contains(special_forms, name) }

// The name and the expression of a 'define', which has two shapes.
definition =
	  (#Pair(#Symbol("define"), #Pair(#Symbol(name), #Pair(expression, #Null())))) { #Some((name, expression)) }
	& (#Pair(#Symbol("define"), #Pair(#Pair(#Symbol(name), parameters), forms))) {
		#Some((name, #Pair(#Symbol("lambda"), #Pair(parameters, forms))))
	}
	& (_ : Value) { #None() }

// Splits the bindings of a 'let' into a list of names and a list of expressions.
unzip =
	  (#Null()) { (#Null(), #Null()) }
	& (#Pair(#Pair(name, #Pair(expression, #Null())), others)) {
		(names, expressions) = unzip(others)
		(#Pair(name, names), #Pair(expression, expressions))
	}
	& (bindings : Value) { raise(#InvalidSyntax("let", bindings)) }
