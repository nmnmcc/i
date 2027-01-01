// SPDX-License-Identifier: GPL-3.0-or-later

// The tree seen by a macro [7.2]. A template carries source positions until conversion
// to #Syntax. An insertion carries the expression that supplies a subtree at evaluation.

(
	(#Place) = compiler/core,
	(#Fault, fail) = compiler/faults,
	compiler/literals,
	(#Node, part) = compiler/syntax,
	(#Token) = compiler/tokens,
)

(
	#Tree(..),
	#Writing(..),
	plain,
	tree,
	text,
	list,
	names,
	statement,
	statements,
	expression,
	type,
)

// A #Tree is a syntax value with an optional source position or insertion.
// Keep the original token of a string literal, including its escape sequences.
#Tree = (kind = String, text = String, children = Array[#Tree], at = Option[#Place], insert = Option[#Node], literal = Option[#Token])

// A #Writing says which names refer to a local binder in the template. The caller
// knows the definitions in the surrounding program and can qualify other names.
#Writing = (
	hygienic  = Bool,
	locals    = #Set[String],
	qualify   = ((String, #Place)) -> Option[String],
	type_name = (#Node) -> Option[String],
)

// plain leaves names as written, as in a fragment read by the compiler service.
plain = () -> #Writing {
	#Writing(hygienic = #False(), locals = sets.empty(), qualify = (_ : (String, #Place)) { #None() }, type_name = (_ : #Node) { #None() })
}

leaf = (kind : String, value : String = "") -> #Tree {
	#Tree(kind = kind, text = value, children = arrays.of(), at = #None(), insert = #None(), literal = #None())
}

// tree builds a syntax node that contains other nodes.
tree = (kind : String, ..children : #Tree) -> #Tree {
	#Tree(..leaf(kind), children = arrays.of(..children))
}

// text represents a string in a syntax tree.
text = (value : String) -> #Tree { leaf("String", value) }

// list represents a sequence, including an empty one.
list = (children : Array[#Tree]) -> #Tree { #Tree(..leaf("List"), children = children) }

// names represents type parameter names in declaration order.
names = (items : Array[String]) -> #Tree { list(arrays.map(items, text)) }

boolean = (value : Bool) -> #Tree { leaf("Bool", @if(value, "True", "False")) }

option = (value : Option[#Tree]) -> #Tree {
	value |> (#Some(item)) { tree("Some", item) } & (#None()) { leaf("None") }
}

literal = (x : #Node) <- (_ : #Fail[#Fault]) -> #Tree {
	x.token.kind
	|> ("int") { leaf("Int", x.name) }
	 & ("float") { leaf("Float", x.name) }
	 & (_) { #Tree(..text(literals.unescape(x.token.text, x.token.at)), literal = #Some(x.token)) }
}

insert = (x : #Node) -> #Tree { #Tree(..leaf(""), insert = #Some(part(x, 0))) }

at = (value : #Tree, x : #Node) -> #Tree { #Tree(..value, at = #Some(x.token.at)) }

spelling = (w : #Writing, x : #Node) -> String {
	@if(sets.contains(w.locals, x.name), @if(w.hygienic, x.name <> "#?", x.name), {
		options.default_value(w.qualify((x.name, x.token.at)), x.name)
	})
}

type_name = (w : #Writing, x : #Node) -> String {
	w.type_name(x) |> (#Some(name)) { name } & (#None()) { spelling(w, x) }
}

bind = (w : #Writing, x : #Node) -> #Writing {
	x.form
	|> (_ : "var" | "define" ? not(strings.starts_with(x.name, "_"))) { #Writing(..w, locals = sets.add(w.locals, x.name)) }
	 & ("keys") { arrays.fold(x.parts, w, bind) }
	 & (_) { w }
}

arguments = (w : #Writing, x : #Node) <- (_ : #Fail[#Fault]) -> #Tree {
	list(arrays.map(x.arguments, (arg) { type(w, arg, #True()) }))
}

position = (name : String) -> #Tree { tree("KPos", leaf("Int", name)) }

#Members = (keys = List[#Tree], next = Int, open = Bool, positions = Option[#Tree], labels = Option[#Tree])

members = (w : #Writing, x : #Node, types : Bool) <- (_ : #Fail[#Fault]) -> #Tree {
	parameters = types && arrays.exists(x.parts, (item) { item.parameter != "" || options.is_some(item.fallback) })
	empty = #Members(keys = #Nil(), next = 0, open = #False(), positions = #None(), labels = #None())
	all = arrays.fold(x.parts, empty, (before, item) {
		@if(item.rest == "others", #Members(..before, open = #True()), {
			value = @if(types, type(w, item, #True()), pattern(w, item))
			item.rest
			|> ("positions") { #Members(..before, positions = #Some(value)) }
			 & ("labels") { #Members(..before, labels = #Some(value)) }
			 & (_) {
				numbered = item.label == ""
				key = @if(numbered, position(show(before.next)), leaf("KLab", item.label))
				entry = @if(parameters, {
					name = @if(item.parameter == "", #None(), #Some(text(item.parameter)))
					tree("Tuple", key, option(name), boolean(options.is_some(item.fallback)), value)
				}, tree("Tuple", key, value))
				#Members(..before, keys = #Cons(entry, before.keys), next = before.next + @if(numbered, 1, 0))
			 }
		})
	})
	kind = @if(types, @if(parameters, "TParameters", "TSet"), "PSet")
	rest = tree("Others", boolean(all.open), option(all.positions), option(all.labels))
	tree(kind, list(lists.to_array(lists.reverse(all.keys))), rest)
}

alternatives = (w : #Writing, x : #Node, emit : (#Tree) -> ()) <- (_ : #Fail[#Fault]) -> () {
	@if(x.form == "choice", arrays.each(x.parts, (item) { alternatives(w, item, emit) }), emit(type(w, x, #True())))
}

// type quotes a type expression. A type definition already supplies the parameters of its body.
type = (w : #Writing, x : #Node, generic : Bool) <- (_ : #Fail[#Fault]) -> #Tree {
	x.form
	|> ("hole") { leaf("THole") }
	 & (_ ? generic && not(arrays.is_empty(x.parameters))) { tree("TGeneric", names(x.parameters), type(w, x, #False())) }
	 & ("insert") { insert(x) }
	 & (_) {
		value = x.form
			|> ("literal") { tree("TLiteral", literal(x)) }
			 & ("named") { tree("TName", text(type_name(w, x)), arguments(w, x)) }
			 & ("keys") { members(w, x, #True()) }
			 & ("choice") {
				items = coroutines.collect((emit : (#Tree) -> ()) { alternatives(w, x, emit) })
				tree("TOr", list(items))
			 }
			 & (_ : "both" | "except") {
				kind = @if(x.form == "both", "TBoth", "TWithout")
				tree(kind, type(w, part(x, 0), #True()), type(w, part(x, 1), #True()))
			 }
			 & ("arrow") {
				(services, variables) = arrays.partition(x.needs, (need) { need.rest == "single" })
				needs = list(arrays.map(services, (need) { type(w, need, #True()) }))
				vars = names(arrays.map(variables, (need) { need.name }))
				arrow = tree("Arrow", type(w, part(x, 0), #True()), needs, vars, type(w, part(x, 1), #True()))
				tree("TFn", tree("List", arrow))
			 }
			 & (_) { fail("7.2", x.token.at, "Expected the syntax of a type.") }
		at(value, x)
	 }
}

pattern = (w : #Writing, x : #Node) <- (_ : #Fail[#Fault]) -> #Tree {
	@if(x.form == "insert", insert(x), {
		value = x.form
			|> ("var") {
				x.annotation
				|> (#Some(t)) {
					name = @if(x.name == "_", #None(), #Some(text(spelling(w, x))))
					tree("PAnn", option(name), type(w, t, #True()))
				}
				 & (#None()) { @if(x.name == "_", leaf("PWild"), leaf("PName", spelling(w, x))) }
			}
			 & ("literal") { tree("PLit", literal(x)) }
			 & ("keys") {
				children = members(w, x, #False())
				@if(x.name == "", children, tree("PCon", text(spelling(w, x)), children))
			 }
			 & (_) { fail("7.2", x.token.at, "Expected a pattern.") }
		x.fallback |> (#Some(def)) { at(tree("PDefault", value, expression(w, def)), x) } & (#None()) { at(value, x) }
	})
}

items = (w : #Writing, x : #Node) <- (_ : #Fail[#Fault]) -> #Tree {
	list(arrays.map(x.parts, (item) {
		value = expression(w, item)
		item.label
		|> ("" ? item.rest == "single") { tree("Elem", value) }
		 & ("") { tree("Spread", value) }
		 & (name) { tree("Field", text(name), value) }
	}))
}

branch = (w : #Writing, x : #Node) <- (_ : #Fail[#Fault]) -> #Tree {
	args = part(x, 0)
	(inner, reversed) = arrays.fold(x.needs, (bind(w, args), #Nil()), ((before : #Writing, services : List[#Tree]), need) {
		after = bind(before, need)
		t = type(after, options.or_panic(need.annotation), #True())
		service = tree("Tuple", text(spelling(after, need)), t)
		(after, #Cons(service, services))
	})
	services = list(lists.to_array(lists.reverse(reversed)))
	guard = options.map(args.guard, (test) { expression(inner, test) })
	result = options.map(x.annotation, (t) { type(inner, t, #True()) })
	tree("Branch", pattern(inner, args), option(guard), services, option(result), expression(inner, part(x, 1)))
}

block = (w : #Writing, x : #Node) <- (_ : #Fail[#Fault]) -> #Tree {
	last = arrays.length(x.parts) - 1
	statements = arrays.take(x.parts, last)
	inner = arrays.fold(statements, w, (before, s) {
		s.form |> ("bind") { bind(before, part(s, 0)) } & ("define") { bind(before, s) } & (_) { before }
	})
	body = list(arrays.map(statements, (s) { statement(inner, s) }))
	tree("Block", body, expression(inner, part(x, last)))
}

get = (w : #Writing, x : #Node) <- (_ : #Fail[#Fault]) -> #Tree {
	receiver = part(x, 0)
	name = @if(receiver.form == "var" && not(sets.contains(w.locals, receiver.name)), {
		w.qualify((receiver.name <> "." <> x.name, x.token.at))
	}, #None())
	name
	|> (#Some(value)) { leaf("Var", value) }
	 & (#None()) {
		key = @if(x.token.kind == "int", position(x.name), leaf("KLab", x.name))
		tree("Get", expression(w, receiver), key)
	 }
}

// expression quotes an expression, spelling an operator as a call.
expression = (w : #Writing, x : #Node) <- (_ : #Fail[#Fault]) -> #Tree {
	@if(x.form == "insert", insert(x), {
		s = x.form
			|> ("literal") { literal(x) }
			 & ("var") { leaf("Var", spelling(w, x)) }
			 & ("keys") { tree("Set", items(w, x)) }
			 & (_ : "call" | "provide") {
				kind = @if(x.form == "call", "Call", "Give")
				tree(kind, expression(w, part(x, 0)), expression(w, part(x, 1)))
			 }
			 & ("get") { get(w, x) }
			 & ("op") { tree("Call", leaf("Var", x.name), tree("Set", items(w, x))) }
			 & ("macro") { tree("Macro", text(spelling(w, x)), arguments(w, x), items(w, part(x, 0))) }
			 & ("quote") { tree("Quote", expression(w, part(x, 0))) }
			 & ("function") { tree("Fn", names(x.parameters), list(arrays.map(x.parts, (item) { branch(w, item) }))) }
			 & ("block") { block(w, x) }
			 & (_) { fail("7.2", x.token.at, "Expected an expression in a template.") }
		value = @if(x.form != "macro" && not(arrays.is_empty(x.arguments)), tree("Instantiate", s, arguments(w, x)), s)
		at(value, x)
	})
}

// statement quotes a binding, a type definition or an expression statement.
statement = (w : #Writing, x : #Node) <- (_ : #Fail[#Fault]) -> #Tree {
	value = x.form
		|> ("bind") { tree("Let", pattern(w, part(x, 0)), expression(w, part(x, 1))) }
		 & ("define") {
			body = part(x, 0)
			tree("TypeDef", text(spelling(w, x)), names(body.parameters), type(w, body, #False()))
		 }
		 & (_) { tree("Do", expression(w, x)) }
	at(value, x)
}

// statements returns the list seen by '#Compiler.parse'.
statements = (block : #Node) <- (_ : #Fail[#Fault]) -> #Tree {
	w = plain()
	list(arrays.map(block.parts, (item) { statement(w, item) }))
}
