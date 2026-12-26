// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Syntax for macros [7.2]. A template writes most of what a macro returns. These functions make and take apart what a
// template cannot write, such as a set whose labels the macro computes. A macro that receives syntax of another form
// stops with a message, which the compiler reports at the call.

(
	std/arrays,
	(show) = std/core,
	std/regex,
)

(
	var,
	fresh,
	text,
	set,
	labeled,
	get,
	at,
	call,
	apply,
	function,
	constructed,
	block,
	fields,
	elements,
	name_of,
	spelling,
	text_of,
	unbraced,
)

// The name of a variable.
var = (name : String) -> #Syntax { #Syntax("Var", name, arrays.of()) }

// A name that no source can write. Every use of it in one expansion is the same name, so a macro can bind a name for
// its own use without capturing one of its caller.
fresh = (name : String) -> #Syntax { #Syntax("Var", name <> "#?", arrays.of()) }

// A string literal.
text = (value : String) -> #Syntax { #Syntax("String", value, arrays.of()) }

// A set with positions: '(a, b)'.
set = (items : Array[#Syntax]) -> #Syntax {
	of_items(arrays.map(items, (item : #Syntax) -> #Syntax { node("Elem", item) }))
}

// A set with labels: '(a = x, b = y)'.
labeled = (items : Array[(String, #Syntax)]) -> #Syntax {
	of_items(arrays.map(items, (item : (String, #Syntax)) -> #Syntax { node("Field", text(item.0), item.1) }))
}

// The member of a set: 'of.label'.
get = (of : #Syntax, label : String) -> #Syntax { node("Get", of, #Syntax("KLab", label, arrays.of())) }

// The member of a set at a position: 'of.0'.
at = (of : #Syntax, position : Int) -> #Syntax { node("Get", of, #Syntax("KPos", "", arrays.of(number(position)))) }

// A call with arguments by position and by name: 'f(a, b = c)'.
apply = (f : #Syntax, positions : Array[#Syntax], labels : Array[(String, #Syntax)]) -> #Syntax {
	first = arrays.map(positions, (item : #Syntax) -> #Syntax { node("Elem", item) })
	then = arrays.map(labels, (item : (String, #Syntax)) -> #Syntax { node("Field", text(item.0), item.1) })
	node("Call", f, of_items(arrays.append(first, then)))
}

// A function with a branch for each pair of patterns and a body: '(a) { x } & (b) { y }'. The patterns of a branch
// match its arguments by position. A pattern is the syntax of a name, or what 'constructed' makes.
function = (branches : Array[(Array[#Syntax], #Syntax)]) -> #Syntax {
	node("Fn", node("List"), node("List", ..arrays.map(branches, (branch : (Array[#Syntax], #Syntax)) -> #Syntax {
		node(
			"Branch",
			set_pattern(arrays.map_indexed(branch.0, (position : Int, pattern : #Syntax) -> (#Syntax, #Syntax) {
				(node("KPos", number(position)), pattern)
			})),
			node("None"),
			node("List"),
			node("None"),
			node("Block", node("List"), branch.1),
		)
	})))
}

// The pattern of a constructed value, such as '#Circle(radius = r)', with a pattern for each label or position.
constructed = (name : String, positions : Array[#Syntax], labels : Array[(String, #Syntax)]) -> #Syntax {
	numbered = arrays.map_indexed(positions, (position : Int, pattern : #Syntax) -> (#Syntax, #Syntax) {
		(node("KPos", number(position)), pattern)
	})
	named = arrays.map(labels, (item : (String, #Syntax)) -> (#Syntax, #Syntax) {
		(#Syntax("KLab", item.0, arrays.of()), item.1)
	})
	node("PCon", text(name), set_pattern(arrays.append(numbered, named)))
}

// A block that binds names and then has a value: '{ a = x; b = y; result }'.
block = (bindings : Array[(#Syntax, #Syntax)], result : #Syntax) -> #Syntax {
	statements = arrays.map(bindings, (binding : (#Syntax, #Syntax)) -> #Syntax { node("Let", binding.0, binding.1) })
	node("Block", node("List", ..statements), result)
}

// A call: 'f(a, b)'.
call = (f : #Syntax, arguments : Array[#Syntax]) -> #Syntax { node("Call", f, set(arguments)) }

// The labels and values of a set with labels, such as '(a = x, b = y)'.
fields = (syntax : #Syntax) -> Array[(String, #Syntax)] {
	arrays.map(items(syntax), (item : #Syntax) -> (String, #Syntax) {
		item
		|> (#Syntax("Field", _, _)) { (child(item, 0).1, child(item, 1)) }
		 & (_) { panic("Expected a set with labels, such as '(name = value)'.") }
	})
}

// The values of a set with positions, such as '(a, b)'.
elements = (syntax : #Syntax) -> Array[#Syntax] {
	arrays.map(items(syntax), (item : #Syntax) -> #Syntax {
		item
		|> (#Syntax("Elem", _, _)) { child(item, 0) }
		 & (_) { panic("Expected a set with positions, such as '(a, b)'.") }
	})
}

// The name that syntax consists of, as it is written.
name_of = (syntax : #Syntax) -> String {
	syntax |> (#Syntax("Var", name, _)) { spelling(name) } & (_) { panic("Expected a name.") }
}

// A name as it is written. In a module, the text of syntax that names a top-level definition also tells which module
// the definition is in, so that the expansion denotes it; this removes that part.
spelling = (name : String) -> String { regex.replace(name, "~[a-zA-Z0-9_/]+", "") }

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

// The items of a set.
items = (syntax : #Syntax) -> Array[#Syntax] {
	body = unbraced(syntax)
	body |> (#Syntax("Set", _, _)) { child(body, 0).2 } & (_) { panic("Expected a set, such as '(name = value)'.") }
}

of_items = (items : Array[#Syntax]) -> #Syntax { node("Set", node("List", ..items)) }

node = (kind : String, ..children : #Syntax) -> #Syntax { #Syntax(kind, "", arrays.of(..children)) }

child = (syntax : #Syntax, index : Int) -> #Syntax { arrays.at(syntax.2, index) }

number = (value : Int) -> #Syntax { #Syntax("Int", show(value), arrays.of()) }

set_pattern = (items : Array[(#Syntax, #Syntax)]) -> #Syntax {
	pairs = arrays.map(items, (item : (#Syntax, #Syntax)) -> #Syntax { node("Tuple", item.0, item.1) })
	no_others = node("Others", #Syntax("Bool", "False", arrays.of()), node("None"), node("None"))
	node("PSet", node("List", ..pairs), no_others)
}
