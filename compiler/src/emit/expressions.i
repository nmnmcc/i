// SPDX-License-Identifier: GPL-3.0-or-later

// Write the expression tree in evaluation order. The checked operation for
// each numeric expression is monomorphic, including in an overload [4.9].

(
	(#Bindings, binding) = compiler/bindings,
	compiler/construction,
	compiler/emit/calls,
	compiler/emit/closures,
	(#Boxed, #Choose, #Do, #Global, #Raw, #Return, #Slot, Piece, Result, give, hand, lend, number) = compiler/emit/code,
	compiler/emit/entries,
	compiler/emit/kinds,
	(literal, location) = compiler/emit/literals,
	compiler/emit/patterns,
	compiler/emit/records,
	compiler/emit/services,
	(#Frame, #Generator, add, called, compute, reserve, store, temp, whole, within) = compiler/emit/storage,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(#Typing, inferred, known, none, position_names) = compiler/typing,
)

(
	expression,
	statement,
	hit,
)

operation = (f : #Frame, x : #Node, values : Array[Result]) <- (pass : #Typing, _ : #Generator, _ : #Modules, _ : #Fail[#Fault]) -> Result {
	op = x.name
	first = arrays.at(values, 0)
	unary = arrays.length(values) == 1
	second = @if(unary, "", arrays.at(values, 1))
	// A frozen data value can contain -math.infinity, which is already
	// typed when the evaluator writes it.
	numeric = @if(x.generated && op == "negate", #Some("float"), pass.numeric.find(x.id))
	equal = op == "==" || op == "!="
	comparison = equal || strings.starts_with(op, "<") || strings.starts_with(op, ">")
	numeric
	|> (_ ? op == "<>") { called(f, arrays.of("i_p_concat(", hand(first), ",", give(second), ",s)"), location(x), "") }
	 & (#Some(kind) ? comparison) { compute(f, "bool", arrays.of(number(first, kind), op, number(second, kind))) }
	 & (_ ? equal) {
		a = whole(f, first)
		b = whole(f, second)
		compute(f, "bool", arrays.of(@if(op == "==", "", "!") <> "i_equal(", lend(a), ",", lend(b), ")"))
	 }
	 & (#Some("float")) {
		a = number(first, "float")
		b = number(second, "float")
		compute(
			f,
			"float",
			op
			|> (_ ? unary) { arrays.of[Piece]("-", a) }
			 & ("%") { arrays.of("fmod(", a, ",", b, ")") }
			 & (_) { arrays.of(a, op, b) },
		)
	 }
	 & (#Some("int")) {
		name = op |> ("+") { "add" } & (_ : "-" | "negate") { "subtract" } & ("*") { "multiply" } & ("/") { "divide" } & (_) { "remainder" }
		(a, b) = @if(unary, ("0", first), (number(first, "int"), second))
		compute(f, "int", arrays.of(a, ",", number(b, "int")), "i_int_" <> name, location(x))
	 }
	 & (#None()) { fail("4.5", x.token.at, "Cannot determine the numeric type of '" <> op <> "'.") }
}

// finish ends the function with a result.
finish = (f : #Frame, value : Result) -> () {
	add(f, #Return(value = @if(f.result == "value", give(value), number(value, f.result)), kind = f.result))
}

conditional = (f : #Frame, x : #Node, condition : #Node, yes : #Node, no : #Node, tail : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Result {
	test = arrays.of(number(expression(f, condition, #False()), "bool"))
	kind = kinds.kind(inferred(x))
	index = @if(tail, 0, reserve(f))
	result = @if(kind == "value", #Slot(index = index), #Raw(index = index, kind = kind))
	arm = (x : #Node, constant : String) {
		value = @if(known(x), expression(f, x, tail), constant)
		@if(not(tail), store(f, result, value), @if(known(x), (), finish(f, constant)))
	}
	first = within(f, () { arm(yes, "i_true") })
	second = within(f, () { arm(no, "i_false") })
	add(f, #Choose(test = test, yes = first, no = #Some(second)))
	@if(tail, "", result)
}

// hit records the execution of a numbered statement in a coverage build.
hit = (f : #Frame, x : #Node) -> () {
	@if(x.point == 0, (), add(f, #Do(code = arrays.of("I_STORE(i_coverage[" <> show(x.point - 1) <> "].hit,true);\n"))))
}

// statement emits a binding or an expression used for its effects.
statement = (f : #Frame, s : #Node) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> () {
	bind = s.form == "bind"
	@if(bind, hit(f, s), ())
	@if(s.form == "define" || construction.local_function(s), (), {
		value = expression(f, @if(bind, part(s, 1), s), #False())
		value |> (code : String) { add(f, #Do(code = arrays.of("(void)" <> code <> ";\n"))) } & (_) { () }
		@if(bind, {
			target = part(s, 0)
			patterns.match(expression, f, target, value, "invalid", position_names(target), #True())
		}, ())
	})
}

block = (f : #Frame, x : #Node, tail : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Result {
	at = (i : Int) -> Result {
		arrays.get(x.parts, i)
		|> (#None()) { fail("3.12", x.token.at, "A block must end with an expression.") }
		 & (#Some(item)) {
			@if(item.form == "bind" && part(item, 1).form == "function", (), closures.prepare(expression, f, x, item))
			@if(i == arrays.length(x.parts) - 1, expression(f, item, tail), {
				statement(f, item)
				at(i + 1)
			})
		 }
	}
	at(0)
}

evaluate = (f : #Frame, x : #Node, tail : Bool) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Result {
	x.form
	|> ("input") { temp(f, arrays.of("i_compiler_input()")) }
	 & ("literal") { literal(x) }
	 & (_ : "var" | "get") {
		@if(x.binding == 0, records.get(expression, f, x), {
			closures.lookup(expression, f, x.binding)
			|> (known : String | #Raw) { known }
			 & (place ? g.forward.has(x.binding)) { temp(f, arrays.of(give(#Boxed(cell = place)))) }
			 // A global without a value yet ends the program here.
			 & (place : #Global) { temp(f, arrays.of(give(place))) }
			 & (place) { place }
		})
	 }
	 & ("keys") { records.make(expression, f, x, 0) }
	 & ("function") { closures.closure(expression, f, x, #False()) }
	 & ("foreign") {
		entries.foreign(binding(x.binding).target, x)
		entries.value(entries.target(x))
	 }
	 & ("call") { calls.call(expression, f, x, tail) }
	 & ("op") {
		values = arrays.map(x.parts, (item) { expression(f, item, #False()) })
		operation(f, x, values)
	 }
	 & (_) { fail("7.2", x.token.at, "Unexpected syntax in the generated program.") }
}

// expression passes the tail position through blocks, provisions and
// short-circuit operations. Ordinary results go to the common exit.
expression = (f : #Frame, x : #Node, tail : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Result {
	hit(f, x)
	x.form
	|> ("frozen") { expression(f, part(x, 0), tail) }
	 & ("block") { block(f, x, tail) }
	 & ("provide") { services.provide(expression, f, x, tail) }
	 & ("op" ? x.name == "&&") { conditional(f, x, part(x, 0), part(x, 1), none, tail) }
	 & ("op" ? x.name == "||") { conditional(f, x, part(x, 0), none, part(x, 1), tail) }
	 & ("macro") {
		args = part(x, 0)
		@if(x.name == "if" && arrays.length(args.parts) == 3, conditional(f, x, part(args, 0), part(args, 1), part(args, 2), tail), {
			fail("7.1", x.token.at, "Cannot expand '@" <> x.name <> "'.")
		})
	 }
	 & (_) {
		value = evaluate(f, x, tail)
		@if(tail && value != "", finish(f, value), ())
		value
	 }
}
