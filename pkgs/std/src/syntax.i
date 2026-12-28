// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Syntax for macros [7.2]. A template writes most of what a macro returns. These functions make and take apart what a
// template cannot write, such as a set whose labels the macro computes. A macro that receives syntax of another form
// stops with a message, which the compiler reports at the call.

(
	std/collections/arrays,
	maps = (#Map) = std/collections/maps,
	(not, show) = std/core,
	std/data/regex,
	std/data/strings,
	(#None, #Some, Option) = std/options,
)

(
	var,
	fresh,
	text,
	number,
	set,
	labeled,
	get,
	at,
	call,
	apply,
	function,
	constructed,
	block,
	definitions,
	combined,
	expression,
	error,
	replace,
	fields,
	elements,
	name_of,
	spelling,
	text_of,
	unbraced,
	mentions,
	Form,
	#Name(..),
	#Literal(..),
	#Keys(..),
	#Either(..),
	#Part(..),
	#Other(..),
	form_of,
	contents,
	bare,
	type_text,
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

// Definitions, for a call at the top level of a file: 'a = x'. Each has the syntax of a name, or of another pattern.
definitions = (bindings : Array[(#Syntax, #Syntax)]) -> #Syntax {
	node("List", ..arrays.map(bindings, (binding : (#Syntax, #Syntax)) -> #Syntax { node("Let", binding.0, binding.1) }))
}

// Several lists of definitions, and errors among them, as one list.
combined = (parts : Array[#Syntax]) -> #Syntax {
	node("List", ..arrays.flat_map(parts, (part : #Syntax) -> Array[#Syntax] {
		part |> (#Syntax("List", _, items)) { items } & (_) { arrays.of(part) }
	}))
}

// The expression in a text that starts at a line and a column of a region. A text that holds anything else is an error.
expression = (text : String, line : Int, column : Int) <- (compiler : #Compiler) -> #Syntax {
	parsed = compiler.parse(text, line, column).2
	only = arrays.length(parsed) == 1 |> (#True()) { arrays.at(parsed, 0) } & (#False()) { node("None") }
	only
	|> (#Syntax("Do", _, _)) { child(only, 0) }
	 & (#Syntax("Error", _, _)) { only }
	 & (_) { compiler.at(error("One expression belongs here."), line, column) }
}

// An error, for the place of this syntax. A macro can return it instead of what it cannot make, and the compiler goes on, so
// that one call can report several.
error = (message : String) -> #Syntax { #Syntax("Error", message, arrays.of()) }

// Syntax with other syntax in place of a name, wherever an expression mentions it. What does not mention it stays the same
// value, because the compiler knows the place of each value.
replace = (syntax : #Syntax, name : String, by : #Syntax) -> #Syntax {
	syntax
	|> (#Syntax("Var", found, _) ? found == name) { by }
	 & (#Syntax(kind, text, children)) {
		changed = arrays.map(children, (child : #Syntax) -> #Syntax { replace(child, name, by) })
		changed == children |> (#True()) { syntax } & (#False()) { #Syntax(kind, text, changed) }
	 }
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

// Whether an expression uses a name, such as one that 'fresh' makes.
mentions = (syntax : #Syntax, name : #Syntax) -> Bool {
	syntax == name || arrays.exists(syntax.2, (part : #Syntax) -> Bool { mentions(part, name) })
}

// ---- Types ----

// A macro that receives a type, as in '@f[#Book]()', receives '#Syntax("Type", "", arrays.of(type, definitions))': the
// definitions are those of the types that it mentions. The parts of a type that these functions return have them as well.

// What a type is, after the names of other types are replaced by what they stand for.
Form = #Name | #Literal | #Keys | #Either | #Part | #Other

// A type that is known by its name: a nominal type, one of the language or of .NET, or a type parameter.
#Name = (name = String, arguments = Array[#Syntax])

// The type of one value, which is this expression.
#Literal = (#Syntax)

// A set type without '..'.
#Keys = (positions = Array[#Syntax], labels = Array[(String, #Syntax)])

// A union. None of its members is a union.
#Either = (Array[#Syntax])

// An intersection or a difference, which is a part of the first type in it: of 'Int', if it is 'Int - 0'.
#Part = (#Syntax)

// Any other type, such as that of a function.
#Other = ()

form_of = (type : #Syntax) -> Form { form(type, 100) }

// What the constructor of a nominal type takes, if the module that calls the macro can use the constructor.
contents = (type : #Syntax) -> Option[#Syntax] {
	form_of(type)
	|> (#Name(name, arguments) ? is_nominal(name)) {
		options.map(definition(type, name), (found : #Syntax) -> #Syntax {
			part_of(type, applied(found, arrays.map(arguments, bare)))
		})
	}
	 & (_) { #None() }
}

// The type alone, without the definitions, so that two types can be compared.
bare = (type : #Syntax) -> #Syntax { type |> (#Syntax("Type", _, _)) { child(type, 0) } & (_) { type } }

// A type as it is written, for a message.
type_text = (type : #Syntax) -> String {
	of = bare(type)
	texts = (types : Array[#Syntax], between : String) -> String { arrays.map(types, type_text) |> strings.join(between) }
	form_of(of)
	|> (#Name(name, arguments)) {
		given = arrays.is_empty(arguments) |> (#True()) { "" } & (#False()) { "[" <> texts(arguments, ", ") <> "]" }
		spelling(name) <> given
	}
	 & (#Literal(#Syntax("String", text, _))) { show(text) }
	 & (#Literal(value)) { value.1 }
	 & (#Keys(positions, labels)) {
		labeled = arrays.map(labels, (member : (String, #Syntax)) -> String { member.0 <> " = " <> type_text(member.1) })
		"(" <> strings.join(arrays.append(arrays.map(positions, type_text), labeled), ", ") <> ")"
	 }
	 & (#Either(members)) { texts(members, " | ") }
	 & (#Part(_)) { texts(of.2, { of.0 == "TBoth" |> (#True()) { " & " } & (#False()) { " - " } }) }
	 & (#Other()) { "(...) -> ..." }
}

// 'names' is how many names can be replaced. The compiler reports two types that stand for each other only later.
form = (type : #Syntax, names : Int) -> Form {
	of = bare(type)
	part = (of : #Syntax) -> #Syntax { part_of(type, of) }
	of
	|> (#Syntax("TName", _, _)) {
		name = child(of, 0).1
		arguments = child(of, 1).2
		definition(type, name)
		|> (#Some(found) ? names > 0 && not(is_nominal(name))) { form(part(applied(found, arguments)), names - 1) }
		 & (_) { #Name(name = name, arguments = arrays.map(arguments, part)) }
	}
	 & (#Syntax("TForeign", name, _)) { #Name(name = name, arguments = arrays.of()) }
	 & (#Syntax("TLiteral", _, _)) { #Literal(child(of, 0)) }
	 & (#Syntax("TGroup", _, _)) { form(part(child(of, 0)), names) }
	 & (#Syntax("TApply", _, _)) {
		generic = ungrouped(child(of, 0))
		generic
		|> (#Syntax("TGeneric", _, _) ? names > 0) {
			form(part(replaced(child(generic, 1), named(child(generic, 0).2, child(of, 1).2))), names - 1)
		}
		 & (_) { #Other() }
	 }
	 & (#Syntax("TSet", _, _) ? arrays.at(of.2, 1) == no_others) {
		members = child(of, 0).2
		#Keys(
			positions = arrays.choose(members, (member : #Syntax) -> Option[#Syntax] {
				child(member, 0) |> (#Syntax("KPos", _, _)) { #Some(part(child(member, 1))) } & (_) { #None() }
			}),
			labels = arrays.choose(members, (member : #Syntax) -> Option[(String, #Syntax)] {
				child(member, 0) |> (#Syntax("KLab", label, _)) { #Some((label, part(child(member, 1)))) } & (_) { #None() }
			}),
		)
	 }
	 & (#Syntax("TOr", _, _)) {
		#Either(arrays.flat_map(child(of, 0).2, (member : #Syntax) -> Array[#Syntax] {
			form(part(member), names) |> (#Either(members)) { members } & (_) { arrays.of(part(member)) }
		}))
	 }
	 & (#Syntax("TBoth", _, _)) { #Part(part(child(of, 0))) }
	 & (#Syntax("TWithout", _, _)) { #Part(part(child(of, 0))) }
	 & (_) { #Other() }
}

ungrouped = (type : #Syntax) -> #Syntax {
	type |> (#Syntax("TGroup", _, _)) { ungrouped(child(type, 0)) } & (_) { type }
}

is_nominal = (name : String) -> Bool { strings.starts_with(name, "#") }

// A type with the definitions of the type that it is a part of.
part_of = (type : #Syntax, part : #Syntax) -> #Syntax {
	type |> (#Syntax("Type", _, _)) { node("Type", part, child(type, 1)) } & (_) { part }
}

// The definition of a type that a type mentions: its name, its parameters, and what it stands for.
definition = (type : #Syntax, name : String) -> Option[#Syntax] {
	type
	|> (#Syntax("Type", _, _)) { arrays.find(child(type, 1).2, (found : #Syntax) -> Bool { child(found, 0).1 == name }) }
	 & (_) { #None() }
}

// What a definition says for these type arguments.
applied = (definition : #Syntax, arguments : Array[#Syntax]) -> #Syntax {
	replaced(child(definition, 2), named(child(definition, 1).2, arguments))
}

named = (parameters : Array[#Syntax], arguments : Array[#Syntax]) -> #Map[String, #Syntax] {
	maps.from_array(arrays.zip(arrays.map(parameters, (parameter : #Syntax) -> String { parameter.1 }), arguments))
}

// A type with other types in place of these names.
replaced = (type : #Syntax, names : #Map[String, #Syntax]) -> #Syntax {
	with_names = (names : #Map[String, #Syntax]) -> #Syntax {
		#Syntax(type.0, type.1, arrays.map(type.2, (part : #Syntax) -> #Syntax { replaced(part, names) }))
	}
	type
	|> (#Syntax("TName", _, _)) {
		maps.get(names, child(type, 0).1) |> (#Some(found)) { found } & (#None()) { with_names(names) }
	}
	 & (#Syntax("TGeneric", _, _)) {
		with_names(arrays.fold(child(type, 0).2, names, (names : #Map[String, #Syntax], parameter : #Syntax) -> #Map[String, #Syntax] {
			maps.remove(names, parameter.1)
		}))
	 }
	 & (_) { with_names(names) }
}

// ---- Nodes ----

// The items of a set.
items = (syntax : #Syntax) -> Array[#Syntax] {
	body = unbraced(syntax)
	body |> (#Syntax("Set", _, _)) { child(body, 0).2 } & (_) { panic("Expected a set, such as '(name = value)'.") }
}

of_items = (items : Array[#Syntax]) -> #Syntax { node("Set", node("List", ..items)) }

node = (kind : String, ..children : #Syntax) -> #Syntax { #Syntax(kind, "", arrays.of(..children)) }

child = (syntax : #Syntax, index : Int) -> #Syntax { arrays.at(syntax.2, index) }

// The syntax of an integer.
number = (value : Int) -> #Syntax { #Syntax("Int", show(value), arrays.of()) }

set_pattern = (items : Array[(#Syntax, #Syntax)]) -> #Syntax {
	pairs = arrays.map(items, (item : (#Syntax, #Syntax)) -> #Syntax { node("Tuple", item.0, item.1) })
	node("PSet", node("List", ..pairs), no_others)
}

no_others = node("Others", #Syntax("Bool", "False", arrays.of()), node("None"), node("None"))
