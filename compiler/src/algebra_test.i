// SPDX-License-Identifier: GPL-3.0-or-later

// The obligations of a call include named inputs, generic parameters, the
// direction of the callback's input and output and any required services.

(
	(empty, fits, instantiate, overlaps, solve) = compiler/algebra,
	(#Bindings, create) = compiler/bindings,
	(#Fault) = compiler/faults,
	compiler/parser,
	(#Node, part) = compiler/syntax,
	(numbered, substitute) = compiler/syntax/changes,
	(describe, named, reference) = compiler/types,
	compiler/types/normalize,
)

(
	callbacks,
	overload_domains,
	type_arguments,
	ambiguous_parameter,
	service_rows,
	same_reference,
	equal_structure,
	handles,
	narrowing,
	literal_values,
)

type = (text : String) <- (_ : #Fail[#Fault]) -> #Node {
	part(part(parser.statements(1, "T = " <> text), 0), 0)
}

check = [A](body : () <- (#Bindings, #Fail[#Fault]) -> A) -> A {
	catch(() { body() <- (create()) })
	|> (#Ok(value)) { value }
	 & (#Error(fault)) { panic(show(fault)) }
}

accepts = (given : String, wanted : String) -> Bool { check(() { fits(type(given), type(wanted)) }) }

callbacks = () {
	testing.equal(accepts("(Int) -> 0", "(0) -> Int"), #True())
	testing.equal(accepts("(0) -> Int", "(Int) -> 0"), #False())
	testing.equal(accepts("(a : Int) -> Int", "(b : Int) -> Int"), #False())
	testing.equal(accepts("[T](T) -> T", "(Int) -> Int"), #True())
	testing.equal(accepts("[T](T) -> T", "(Int) -> String"), #False())
}

overload_domains = () {
	fn = "(0) -> Int & (1) -> String"
	testing.equal(accepts(fn, "(0 | 1) -> Int | String"), #True())
	testing.equal(accepts(fn, "(0 | 1 | 2) -> Int | String"), #False())
}

type_arguments = () {
	result = check(() {
		t = type("[A, B](a : A, b : B) -> (B, A)")
		specialized = options.or_panic(instantiate(t, type("(Int, a = String)")))
		describe(specialized)
	})
	testing.equal(result, "(a : String, b : Int) -> (Int, String)")
}

ambiguous_parameter = () {
	attempt = () <- (_ : #Bindings) {
		t = type("[A, B](A | B) -> ()")
		_ = solve(t.parameters, arrays.of(), part(t, 0).parts, arrays.of(named("Int")))
		()
	}
	result = catch(() { attempt() <- (create()) })
	testing.equal(result |> (#Error(fault)) { fault.rule } & (_) { "" }, "4.10")
}

service_rows = () {
	result = check(() {
		t = type("() <- (..N) -> Int")
		apply = (row : #Node) { describe(substitute(t, arrays.of("N"), arrays.of(row))) }
		(apply(named("Never")), apply(type("(#Clock, #Console)")))
	})
	testing.equal(result, ("() -> Int", "() <- (#Clock, #Console) -> Int"))
}

handles = () {
	testing.equal(accepts("Array[0]", "Array[Int]"), #True())
	testing.equal(accepts("Handle[0]", "Handle[Int]"), #False())
	testing.equal(accepts("Handle[Int]", "Handle[0]"), #False())
}

narrowing = () {
	result = check(() {
		t = normalize.without(type("(0 | 1, Int | String)"), type("(0, String)"))
		(fits(type("(0, Int)"), t), fits(type("(0, String)"), t), fits(type("(1, String)"), t))
	})
	testing.equal(result, (#True(), #False(), #True()))
}

literal_values = () {
	testing.equal(accepts("1.0", "1.00"), #True())
	testing.equal(accepts("\"\\u{61}\"", "\"a\""), #True())
	testing.equal(accepts("\"1\"", "1"), #False())
}

// Two requests for the same service still need a possible provider.
// Only a type without arguments has a single answer for its definition.
same_reference = () {
	run = () <- (defs : #Bindings) {
		declare = (text : String) {
			target = part(numbered(parser.statements(1, text), defs.fresh), 0)
			_ = bindings.declare(bindings.empty(), target, target.id)
			reference(target)
		}
		live = declare("#Service = ()")
		absent = declare("#Service = (Never)")
		testing.equal(overlaps(live, live), #True())
		testing.equal(overlaps(absent, absent), #False())
		testing.equal(empty(live), #False())
		testing.equal(empty(absent), #True())
		box = declare("#Box = [A](A)")
		with = (name : String) { #Node(..box, arguments = arrays.of(named(name))) }
		testing.equal(empty(with("Never")), #True())
		testing.equal(empty(with("Int")), #False())
		testing.equal(overlaps(with("Int"), with("String")), #False())
	}
	run() <- (create())
}

equal_structure = () {
	same = (a : String, b : String) { types.equal(type(a), type(b)) }
	testing.equal(same("Array[(a = String)]", "Array[ (a = String) ]"), #True())
	testing.equal(same("(a = String)", "(other = String)"), #False())
	testing.equal(same("(String)", "(String, Int)"), #False())
	testing.equal(same("(Int) -> ()", "(Int) <- (#Clock) -> ()"), #False())
	testing.equal(same("(Int = _) -> ()", "(Int) -> ()"), #False())
}
