// SPDX-License-Identifier: GPL-3.0-or-later

// Resolve @extern in the declaration pass [6.1]. The same operation applies to definitions
// written in a module and to definitions that a macro returned.

(
	(#Fault, fail) = compiler/faults,
	compiler/literals,
	(#Node, node, part) = compiler/syntax,
)

(
	declaration,
)

symbol = (x : #Node, library : Bool) <- (_ : #Fail[#Fault]) -> String {
	@if(x.form == "literal" && x.token.kind == "string" && arrays.is_empty(x.arguments), (), {
		fail("6.1", x.token.at, "Expected a string literal for the " <> @if(library, "library.", "C symbol."))
	})
	name = literals.unescape(x.token.text, x.token.at)
	kind = @if(library, "library name", "C symbol")
	@if(name == "", fail("6.1", x.token.at, "A " <> kind <> " cannot be empty."), ())
	pattern = @if(library, "^[a-zA-Z0-9_+][a-zA-Z0-9_+.\\-]*\\z", "^[a-zA-Z_][a-zA-Z0-9_]*\\z")
	@if(regex.is_match(name, pattern), name, fail("6.1", x.token.at, "Invalid " <> kind <> "."))
}

// option reads the value of a labeled argument.
option = (arg : #Node) <- (_ : #Fail[#Fault]) -> Option[Bool] {
	invalid = () -> Never { fail("6.1", arg.token.at, "Expected #True() or #False() for '" <> arg.label <> "'.") }
	@if(arg.form == "call" && arrays.is_empty(arg.arguments) && arrays.is_empty(part(arg, 1).parts), (), invalid())
	fn = part(arg, 0)
	@if(fn.form == "var" && arrays.is_empty(fn.arguments), (), invalid())
	fn.name
	|> ("#True") { #Some(#True()) }
	 & ("#False") { #Some(#False()) }
	 & (_) { invalid() }
}

single = (arg : #Node) <- (_ : #Fail[#Fault]) -> () {
	@if(arg.rest == "single", (), fail("6.1", arg.token.at, "An argument to @extern cannot be spread."))
}

// declaration returns the binding and the libraries it needs. Add only the implicit service.
// A pure declaration can still have an explicit #Foreign need in its type. The label of the value says whether the C
// function takes plain values [6.2].
declaration = (statement : #Node) <- (_ : #Fail[#Fault]) -> (#Node, Array[String]) {
	target = part(statement, 0)
	call = part(statement, 1)
	type = target.annotation
		|> (#Some(t) ? target.form == "var" && target.token.kind == "name" && t.form == "arrow") { t }
		 & (_) { fail("6.1", target.token.at, "An external declaration needs a name and a function type.") }
	@if(arrays.is_empty(call.arguments), (), fail("6.1", call.token.at, "Declare type parameters in the function type."))
	args = part(call, 0).parts
	first = arrays.first(args)
		|> (#Some(arg) ? arg.label == "") { arg }
		 & (_) { fail("6.1", call.token.at, "Expected a C symbol as the first argument.") }
	single(first)
	name = symbol(first, #False())
	(libraries, pure, plain) = arrays.fold(arrays.skip(args, 1), (arrays.of(), #None(), #None()), ((libraries : Array[String], pure : Option[Bool], plain : Option[Bool]), arg) {
		single(arg)
		arg.label
		|> ("") { (arrays.append(libraries, arrays.of(symbol(arg, #True()))), pure, plain) }
		 & ("pure") { (libraries, option(arg), plain) }
		 & ("plain") { (libraries, pure, option(arg)) }
		 & (_) { fail("6.1", arg.token.at, "The optional arguments are 'pure' and 'plain'.") }
	})
	foreign = (need : #Node) -> Bool { need.form == "named" && need.name == "#Foreign" }
	explicit = arrays.exists(type.needs, foreign)
	direct = plain == #Some(#True())
	@if(direct && not(arrays.all(type.needs, foreign)), fail("6.1", call.token.at, "A function with plain values cannot need services."), ())
	signature = @if(pure == #Some(#True()) || explicit, type, {
		#Node(..type, needs = arrays.append(type.needs, arrays.of(node("named", call.token, "#Foreign"))))
	})
	binding = #Node(..target, annotation = #Some(signature))
	value = #Node(..call, form = "foreign", name = name, label = @if(direct, "plain", ""))
	(#Node(..statement, parts = arrays.of(binding, value)), arrays.distinct(libraries))
}
