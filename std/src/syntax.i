// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Syntax for macros [7.2]. A template writes most of what a macro returns. These functions make and take apart what a
// template cannot write, such as data whose labels the macro computes. A macro that receives syntax of another form
// stops with a message, which the compiler reports at the call.

(
	(show) = std/core,
	std/arrays,
)
(var, fresh, text, data, record, array, get, call, fields, elements, name_of, text_of, unbraced)

// The name of a variable.
var = (name : String) -> #Syntax { #Syntax("Var", name, []) }

// A name that no source can write. Every use of it in one expansion is the same name, so a macro can bind a name for
// its own use without capturing one of its caller.
fresh = (name : String) -> #Syntax { #Syntax("Var", name <> "#?", []) }

// A string literal.
text = (value : String) -> #Syntax { #Syntax("String", value, []) }

// Data with positions: '(a, b)'.
data = (items : Array(#Syntax)) -> #Syntax {
	node("Data", [list(arrays.map(items, (item : #Syntax) -> #Syntax { node("Elem", [item]) }))])
}

// Data with labels: '(a = x, b = y)'.
record = (items : Array((String, #Syntax))) -> #Syntax {
	node("Data", [list(arrays.map(items, (item : (String, #Syntax)) -> #Syntax { node("Field", [text(item.0), item.1]) }))])
}

// An array: '[a, b]'.
array = (items : Array(#Syntax)) -> #Syntax { node("Arr", [list(items)]) }

// The field of data: 'of.label'.
get = (of : #Syntax, label : String) -> #Syntax { node("Get", [of, #Syntax("KLab", label, [])]) }

// A call: 'f(a, b)'.
call = (f : #Syntax, arguments : Array(#Syntax)) -> #Syntax { node("Call", [f, data(arguments)]) }

// The labels and values of data with labels, such as '(a = x, b = y)'.
fields = (syntax : #Syntax) -> Array((String, #Syntax)) {
	arrays.map(items(syntax), (item : #Syntax) -> (String, #Syntax) {
		item |> (#Syntax("Field", _, _)) { (child(item, 0).1, child(item, 1)) }
		& (_) { panic("Expected data with labels, such as '(name = value)'.") }
	})
}

// The items of an array or of data with positions, such as '[a, b]' or '(a, b)'.
elements = (syntax : #Syntax) -> Array(#Syntax) {
	body = unbraced(syntax)
	body |> (#Syntax("Arr", _, _)) { child(body, 0).2 }
	& (_) { arrays.map(items(body), (item : #Syntax) -> #Syntax { child(item, 0) }) }
}

// The name that syntax consists of.
name_of = (syntax : #Syntax) -> String {
	syntax |> (#Syntax("Var", name, _)) { name } & (_) { panic("Expected a name.") }
}

// The value of a string literal.
text_of = (syntax : #Syntax) -> String {
	syntax |> (#Syntax("String", value, _)) { value } & (_) { panic("Expected a string.") }
}

// The expression in braces, as a template writes it, and otherwise the syntax itself.
unbraced = (syntax : #Syntax) -> #Syntax {
	syntax |> (#Syntax("Block", _, _)) {
		arrays.length(child(syntax, 0).2) == 0
		|> (#True()) { unbraced(child(syntax, 1)) } & (#False()) { syntax }
	} & (_) { syntax }
}

items = (syntax : #Syntax) -> Array(#Syntax) {
	body = unbraced(syntax)
	body |> (#Syntax("Data", _, _)) { child(body, 0).2 } & (_) { panic("Expected data, such as '(name = value)'.") }
}

node = (kind : String, children : Array(#Syntax)) -> #Syntax { #Syntax(kind, "", children) }

list = (children : Array(#Syntax)) -> #Syntax { node("List", children) }

child = (syntax : #Syntax, index : Int) -> #Syntax { arrays.at(syntax.2, index) }
