// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Syntax for macros [7.2]. A template writes most of what a macro returns. These functions make and take apart what a
// template cannot write, such as a set whose labels the macro computes. A macro that receives syntax of another form
// stops with a message, which the compiler reports at the call.
//
//     // '@shorthand(port)' is the set '(port = port)', whose label the macro takes from the name.
//     shorthand = (value : #Syntax) -> #Syntax { syntax.labeled(arrays.of((syntax.name_of(value), value))) }

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if, not, show) = std/core,
	std/data/regex,
	std/data/strings,
	(#None, #Some, Option) = std/options,
)

(
	Form,
	#Name(..),
	#Literal(..),
	#Keys(..),
	#Either(..),
	#Part(..),
	#Other(..),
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
	combine,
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
	form_of,
	contents,
	bare,
	type_text,
)

// var returns the name of a variable.
var = (name : String) -> #Syntax { #Syntax("Var", name, arrays.of()) }

// fresh returns a name that no source can write. Every use of it in one expansion is the same name, so a macro can bind
// a name for its own use without capturing one of its caller.
fresh = (name : String) -> #Syntax { #Syntax("Var", name <> "#?", arrays.of()) }

// text returns a string literal.
text = (value : String) -> #Syntax { #Syntax("String", value, arrays.of()) }

// number returns an integer literal.
number = (value : Int) -> #Syntax { #Syntax("Int", show(value), arrays.of()) }

// set returns a set with positions, '(a, b)'.
set = (items : Array[#Syntax]) -> #Syntax {
	from_elements(arrays.map(items, (item) -> #Syntax { node("Elem", item) }))
}

// labeled returns a set with labels, '(a = x, b = y)'.
labeled = (items : Array[(String, #Syntax)]) -> #Syntax {
	from_elements(arrays.map(items, ((label, value)) -> #Syntax { node("Field", text(label), value) }))
}

// get returns the member of a set, 'set.label'.
get = (set : #Syntax, label : String) -> #Syntax { node("Get", set, #Syntax("KLab", label, arrays.of())) }

// at returns the member of a set at a position, such as 'set.0'.
at = (set : #Syntax, index : Int) -> #Syntax { node("Get", set, #Syntax("KPos", "", arrays.of(number(index)))) }

// call returns a call with arguments by position, 'function(a, b)'.
call = (function : #Syntax, arguments : Array[#Syntax]) -> #Syntax { node("Call", function, set(arguments)) }

// apply returns a call with arguments by position and by name, 'function(a, b = c)'.
apply = (function : #Syntax, positions : Array[#Syntax], labels : Array[(String, #Syntax)]) -> #Syntax {
	numbered = arrays.map(positions, (item) -> #Syntax { node("Elem", item) })
	named = arrays.map(labels, ((label, value)) -> #Syntax { node("Field", text(label), value) })
	node("Call", function, from_elements(arrays.append(numbered, named)))
}

// function returns a function with a branch for each pair of patterns and a body, '(a) { x } & (b) { y }'. The patterns
// of a branch match its arguments by position. A pattern is the syntax of a name, or what 'constructed' returns.
function = (branches : Array[(Array[#Syntax], #Syntax)]) -> #Syntax {
	node("Fn", node("List"), node("List", ..arrays.map(branches, ((patterns, body)) -> #Syntax {
		node(
			"Branch",
			set_pattern(arrays.map_indexed(patterns, (position, pattern) -> (#Syntax, #Syntax) {
				(node("KPos", number(position)), pattern)
			})),
			node("None"),
			node("List"),
			node("None"),
			node("Block", node("List"), body),
		)
	})))
}

// constructed returns the pattern of a constructed value, such as '#Circle(radius = r)', with a pattern for each
// position and label.
constructed = (name : String, positions : Array[#Syntax], labels : Array[(String, #Syntax)]) -> #Syntax {
	numbered = arrays.map_indexed(positions, (position, pattern) -> (#Syntax, #Syntax) {
		(node("KPos", number(position)), pattern)
	})
	named = arrays.map(labels, ((label, pattern)) -> (#Syntax, #Syntax) {
		(#Syntax("KLab", label, arrays.of()), pattern)
	})
	node("PCon", text(name), set_pattern(arrays.append(numbered, named)))
}

// block returns a block that binds names and then has a value, '{ a = x; b = y; result }'.
block = (bindings : Array[(#Syntax, #Syntax)], result : #Syntax) -> #Syntax {
	statements = arrays.map(bindings, ((pattern, value)) -> #Syntax { node("Let", pattern, value) })
	node("Block", node("List", ..statements), result)
}

// definitions returns definitions, 'a = x', for a call at the top level of a file. Each binds the syntax of a name, or
// of another pattern.
definitions = (bindings : Array[(#Syntax, #Syntax)]) -> #Syntax {
	node("List", ..arrays.map(bindings, ((pattern, value)) -> #Syntax { node("Let", pattern, value) }))
}

// combine returns several lists of definitions, and errors among them, as one list.
combine = (parts : Array[#Syntax]) -> #Syntax {
	node("List", ..arrays.flat_map(parts, (part) -> Array[#Syntax] {
		part |> (#Syntax("List", _, items)) { items } & (_) { arrays.of(part) }
	}))
}

// expression returns the expression in 'text', which starts at 'line' and 'column' of a region. It returns an error for
// a text that holds anything else.
expression = (text : String, line : Int, column : Int) <- (compiler : #Compiler) -> #Syntax {
	parsed = compiler.parse(text, line, column).2
	only = @if(arrays.length(parsed) == 1, arrays.at(parsed, 0), node("None"))
	only
	|> (#Syntax("Do", _, _)) { child(only, 0) }
	 & (#Syntax("Error", _, _)) { only }
	 & (_) { compiler.at(error("One expression belongs here."), line, column) }
}

// error returns an error for the place of this syntax. A macro can return it instead of what it cannot make, and the
// compiler goes on, so that one call can report several.
error = (message : String) -> #Syntax { #Syntax("Error", message, arrays.of()) }

// replace returns 'syntax' with 'by' in place of the name, wherever an expression mentions it. What does not mention it
// stays the same value, because the compiler knows the place of each value.
replace = (syntax : #Syntax, name : String, by : #Syntax) -> #Syntax {
	syntax
	|> (#Syntax("Var", variable, _) ? variable == name) { by }
	 & (#Syntax(kind, content, children)) {
		changed = arrays.map(children, (part) -> #Syntax { replace(part, name, by) })
		@if(changed == children, syntax, #Syntax(kind, content, changed))
	 }
}

// fields returns the labels and values of a set with labels, such as '(a = x, b = y)'. Other syntax stops the program.
fields = (syntax : #Syntax) -> Array[(String, #Syntax)] {
	arrays.map(items(syntax, "syntax.fields: expected a set, such as '(name = value)'."), (item) {
		item
		|> (#Syntax("Field", _, _)) { (child(item, 0).1, child(item, 1)) }
		 & (_) { panic("syntax.fields: expected a set with labels, such as '(name = value)'.") }
	})
}

// elements returns the values of a set with positions, such as '(a, b)'. Other syntax stops the program.
elements = (syntax : #Syntax) -> Array[#Syntax] {
	arrays.map(items(syntax, "syntax.elements: expected a set, such as '(a, b)'."), (item) {
		item
		|> (#Syntax("Elem", _, _)) { child(item, 0) }
		 & (_) { panic("syntax.elements: expected a set with positions, such as '(a, b)'.") }
	})
}

// name_of returns the name that syntax consists of, as it is written. Other syntax stops the program.
name_of : (syntax : #Syntax) -> String =
	  (#Syntax("Var", name, _)) { spelling(name) }
	& (_syntax) { panic("syntax.name_of: expected a name.") }

// spelling returns a name as it is written. In a module, the text of syntax that names a top-level definition also
// tells which module the definition is in, so that the expansion denotes it; 'spelling' removes that part.
spelling = (name : String) -> String { regex.replace(name, "~[a-zA-Z0-9_/]+", "") }

// text_of returns the value of a string literal. Other syntax stops the program.
text_of : (syntax : #Syntax) -> String =
	  (#Syntax("String", value, _)) { value }
	& (_syntax) { panic("syntax.text_of: expected a string.") }

// unbraced returns the expression in braces, as a template writes it, and otherwise 'syntax' itself.
unbraced = (syntax : #Syntax) -> #Syntax {
	syntax
	|> (#Syntax("Block", _, _) ? arrays.is_empty(child(syntax, 0).2)) { unbraced(child(syntax, 1)) }
	 & (_) { syntax }
}

// mentions reports whether an expression uses a name, such as one that 'fresh' returns.
mentions = (syntax : #Syntax, name : #Syntax) -> Bool {
	syntax == name || arrays.exists(syntax.2, (part) { mentions(part, name) })
}

// ---- Types ----

// A macro that receives a type, as in '@f[#Book]()', receives '#Syntax("Type", "", arrays.of(type, definitions))': the
// definitions are those of the types that it mentions. The parts of a type that these functions return have them as
// well.

// Form is what a type is, after the names of other types are replaced by what they stand for.
Form = #Name | #Literal | #Keys | #Either | #Part | #Other

// A #Name is a type that is known by its name: a nominal type, one of the language or of .NET, or a type parameter.
#Name = (name = String, arguments = Array[#Syntax])

// A #Literal is the type of one value, which is this expression.
#Literal = (#Syntax)

// #Keys is a set type without '..'.
#Keys = (positions = Array[#Syntax], labels = Array[(String, #Syntax)])

// #Either is a union. None of its members is a union.
#Either = (Array[#Syntax])

// A #Part is an intersection or a difference, which is a part of the first type in it: of 'Int', if it is 'Int - 0'.
#Part = (#Syntax)

// #Other is any other type, such as that of a function.
#Other = ()

// form_of returns what a type is.
form_of = (type : #Syntax) -> Form { form(type, replacements = 100) }

// contents returns what the constructor of a nominal type takes, if the module that calls the macro can use the
// constructor.
contents = (type : #Syntax) -> Option[#Syntax] {
	form_of(type)
	|> (#Name(name, arguments) ? is_nominal(name)) {
		options.map(definition(type, name), (declared) -> #Syntax {
			part_of(type, instance(declared, arrays.map(arguments, bare)))
		})
	}
	 & (_) { #None() }
}

// bare returns the type alone, without the definitions, so that two types can be compared.
bare = (type : #Syntax) -> #Syntax { type |> (#Syntax("Type", _, _)) { child(type, 0) } & (_) { type } }

// type_text returns a type as it is written, for a message.
type_text = (type : #Syntax) -> String {
	alone = bare(type)
	texts = (types : Array[#Syntax], between : String) -> String { arrays.map(types, type_text) |> strings.join(between) }
	form_of(alone)
	|> (#Name(name, arguments)) {
		suffix = @if(arrays.is_empty(arguments), "", "[" <> texts(arguments, ", ") <> "]")
		spelling(name) <> suffix
	}
	 & (#Literal(#Syntax("String", value, _))) { show(value) }
	 & (#Literal(literal)) { literal.1 }
	 & (#Keys(positions, labels)) {
		members = arrays.map(labels, ((label, member)) -> String { label <> " = " <> type_text(member) })
		"(" <> strings.join(arrays.append(arrays.map(positions, type_text), members), ", ") <> ")"
	 }
	 & (#Either(members)) { texts(members, " | ") }
	 & (#Part(_)) { texts(alone.2, @if(alone.0 == "TBoth", " & ", " - ")) }
	 & (#Other()) { "(...) -> ..." }
}

// 'replacements' is how many names can still be replaced. The compiler reports two types that stand for each other only
// later.
form = (type : #Syntax, replacements : Int) -> Form {
	alone = bare(type)
	part = (inner : #Syntax) -> #Syntax { part_of(type, inner) }
	alone
	|> (#Syntax("TName", _, _)) {
		name = child(alone, 0).1
		arguments = child(alone, 1).2
		definition(type, name)
		|> (#Some(declared) ? replacements > 0 && not(is_nominal(name))) {
			form(part(instance(declared, arguments)), replacements - 1)
		}
		 & (_) { #Name(name = name, arguments = arrays.map(arguments, part)) }
	}
	 & (#Syntax("TForeign", name, _)) { #Name(name = name, arguments = arrays.of()) }
	 & (#Syntax("TLiteral", _, _)) { #Literal(child(alone, 0)) }
	 & (#Syntax("TGroup", _, _)) { form(part(child(alone, 0)), replacements) }
	 & (#Syntax("TApply", _, _)) {
		generic = ungroup(child(alone, 0))
		generic
		|> (#Syntax("TGeneric", _, _) ? replacements > 0) {
			names = substitutions(child(generic, 0).2, child(alone, 1).2)
			form(part(substitute(child(generic, 1), names)), replacements - 1)
		}
		 & (_) { #Other() }
	 }
	 & (#Syntax("TSet", _, _) ? arrays.at(alone.2, 1) == no_others) {
		members = child(alone, 0).2
		#Keys(
			positions = arrays.choose(members, (member) -> Option[#Syntax] {
				child(member, 0) |> (#Syntax("KPos", _, _)) { #Some(part(child(member, 1))) } & (_) { #None() }
			}),
			labels = arrays.choose(members, (member) -> Option[(String, #Syntax)] {
				child(member, 0) |> (#Syntax("KLab", label, _)) { #Some((label, part(child(member, 1)))) } & (_) { #None() }
			}),
		)
	 }
	 & (#Syntax("TOr", _, _)) {
		#Either(arrays.flat_map(child(alone, 0).2, (member) -> Array[#Syntax] {
			form(part(member), replacements) |> (#Either(members)) { members } & (_) { arrays.of(part(member)) }
		}))
	 }
	 & (#Syntax("TBoth", _, _)) { #Part(part(child(alone, 0))) }
	 & (#Syntax("TWithout", _, _)) { #Part(part(child(alone, 0))) }
	 & (_) { #Other() }
}

ungroup = (type : #Syntax) -> #Syntax {
	type |> (#Syntax("TGroup", _, _)) { ungroup(child(type, 0)) } & (_) { type }
}

is_nominal = (name : String) -> Bool { strings.starts_with(name, "#") }

// A type with the definitions of the type that it is a part of.
part_of = (type : #Syntax, part : #Syntax) -> #Syntax {
	type |> (#Syntax("Type", _, _)) { node("Type", part, child(type, 1)) } & (_) { part }
}

// The definition of a type that a type mentions: its name, its parameters, and what it stands for.
definition = (type : #Syntax, name : String) -> Option[#Syntax] {
	type
	|> (#Syntax("Type", _, _)) { arrays.find(child(type, 1).2, (declared) { child(declared, 0).1 == name }) }
	 & (_) { #None() }
}

// What a definition says for these type arguments.
instance = (definition : #Syntax, arguments : Array[#Syntax]) -> #Syntax {
	substitute(child(definition, 2), substitutions(child(definition, 1).2, arguments))
}

// The argument for the name of each parameter.
substitutions = (parameters : Array[#Syntax], arguments : Array[#Syntax]) -> #Map[String, #Syntax] {
	maps.from_array(arrays.zip(arrays.map(parameters, (parameter) { parameter.1 }), arguments))
}

// A type with other types in place of these names.
substitute = (type : #Syntax, names : #Map[String, #Syntax]) -> #Syntax {
	with_names = (names : #Map[String, #Syntax]) -> #Syntax {
		#Syntax(type.0, type.1, arrays.map(type.2, (part) -> #Syntax { substitute(part, names) }))
	}
	type
	|> (#Syntax("TName", _, _)) {
		options.default_with(maps.get(names, child(type, 0).1), () { with_names(names) })
	}
	 & (#Syntax("TGeneric", _, _)) {
		with_names(arrays.fold(child(type, 0).2, names, (names, parameter) { maps.remove(names, parameter.1) }))
	 }
	 & (_) { with_names(names) }
}

// ---- Nodes ----

// The items of a set. Syntax of another form stops the program with 'message'.
items = (syntax : #Syntax, message : String) -> Array[#Syntax] {
	body = unbraced(syntax)
	body |> (#Syntax("Set", _, _)) { child(body, 0).2 } & (_) { panic(message) }
}

from_elements = (members : Array[#Syntax]) -> #Syntax { node("Set", node("List", ..members)) }

node = (kind : String, ..children : #Syntax) -> #Syntax { #Syntax(kind, "", arrays.of(..children)) }

child = (syntax : #Syntax, index : Int) -> #Syntax { arrays.at(syntax.2, index) }

set_pattern = (entries : Array[(#Syntax, #Syntax)]) -> #Syntax {
	pairs = arrays.map(entries, ((key, pattern)) -> #Syntax { node("Tuple", key, pattern) })
	node("PSet", node("List", ..pairs), no_others)
}

no_others = node("Others", #Syntax("Bool", "False", arrays.of()), node("None"), node("None"))
