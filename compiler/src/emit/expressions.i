// SPDX-License-Identifier: GPL-3.0-or-later

// Write the expression tree in evaluation order. The checked operation for
// each numeric expression is monomorphic, including in an overload [4.9].

(
	(#Bindings, binding) = compiler/bindings,
	compiler/construction,
	compiler/emit/calls,
	compiler/emit/closures,
	compiler/emit/entries,
	(checked, literal) = compiler/emit/literals,
	compiler/emit/patterns,
	compiler/emit/records,
	compiler/emit/services,
	(#Frame, #Generator, #Value, fixed, move, reserve, slot, stored, temp) = compiler/emit/storage,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(#Typing, known, none, position_names) = compiler/typing,
)

(
	expression,
	statement,
	hit,
)

operation = (x : #Node, a : String, b : String) <- (pass : #Typing, _ : #Fail[#Fault]) -> String {
	op = x.name
	// A frozen data value can contain -math.infinity, which is already
	// typed when the evaluator writes it.
	numeric = @if(x.generated && op == "negate", #Some("float"), pass.numeric.find(x.id))
	equal = op == "==" || op == "!="
	comparison = equal || strings.starts_with(op, "<") || strings.starts_with(op, ">")
	numeric
	|> (_ ? op == "<>") { "i_p_concat(" <> a <> "," <> b <> ",s)" }
	 & (#Some(kind) ? comparison) {
		read = "i_use_" <> kind
		"i_bool(" <> read <> "(" <> a <> ")" <> op <> read <> "(" <> b <> "))"
	 }
	 & (_ ? equal) { "i_p_" <> @if(op == "==", "equal", "not_equal") <> "(" <> a <> "," <> b <> ",s)" }
	 & (#Some("float")) {
		op
		|> (_ ? b == "") { "i_float(-i_use_float(" <> a <> "))" }
		 & ("%") { "i_float(fmod(i_use_float(" <> a <> "),i_use_float(" <> b <> ")))" }
		 & (_) { "i_float(i_use_float(" <> a <> ")" <> op <> "i_use_float(" <> b <> "))" }
	 }
	 & (#Some("int") ? b == "") { "i_p_subtract(i_int(0)," <> a <> ",s)" }
	 & (#Some("int")) {
		name = op |> ("+") { "add" } & ("-") { "subtract" } & ("*") { "multiply" } & ("/") { "divide" } & (_) { "remainder" }
		"i_p_" <> name <> "(" <> a <> "," <> b <> ",s)"
	 }
	 & (#None()) { fail("4.5", x.token.at, "Cannot determine the numeric type of '" <> op <> "'.") }
}

conditional = (f : #Frame, condition : #Node, yes : #Node, no : #Node, tail : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> #Value {
	test = expression(f, condition, #False())
	result = @if(tail, "", slot(reserve(f)))
	arm = (x : #Node, constant : String) {
		value = @if(known(x), expression(f, x, tail), fixed(constant))
		@if(tail, {
			@if(known(x), (), f.code.add("result=" <> constant <> ";goto failed;\n"))
		}, f.code.add(result <> "=" <> move(value) <> ";\n"))
	}
	f.code.add("if(" <> test.code <> "==i_true){\n")
	arm(yes, "i_true")
	f.code.add("}else{\n")
	arm(no, "i_false")
	f.code.add("}\n")
	stored(result, #Some(f.transfers))
}

// hit records the execution of a numbered statement in a coverage build.
hit = (f : #Frame, x : #Node) -> () {
	@if(x.point == 0, (), f.code.add("i_coverage[" <> show(x.point - 1) <> "].hit=true;\n"))
}

// statement emits a binding or an expression used for its effects.
statement = (f : #Frame, s : #Node) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> () {
	bind = s.form == "bind"
	@if(bind, hit(f, s), ())
	@if(s.form == "define" || construction.local_function(s), (), {
		value = expression(f, @if(bind, part(s, 1), s), #False())
		@if(value.constant, f.code.add("(void)" <> value.code <> ";\n"), ())
		@if(bind, {
			target = part(s, 0)
			patterns.match(expression, f, target, value, "invalid", position_names(target), #True())
		}, ())
	})
}

block = (f : #Frame, x : #Node, tail : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> #Value {
	at = (i : Int) -> #Value {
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

evaluate = (f : #Frame, x : #Node, tail : Bool) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> #Value {
	x.form
	|> ("input") { temp(f, "i_compiler_input()") }
	 & ("literal") { fixed(literal(x)) }
	 & (_ : "var" | "get") {
		@if(x.binding == 0, records.get(expression, f, x), {
			v = closures.lookup(expression, f, x.binding)
			@if(v.constant || maps.contains_key(f.last, x.id), v, {
				source = @if(g.forward.has(x.binding), "((Cell*)" <> v.code <> ")->value", v.code)
				temp(f, "i_keep(" <> source <> ")")
			})
		})
	 }
	 & ("keys") { records.make(expression, f, x, 0) }
	 & ("function") { closures.closure(expression, f, x, #False()) }
	 & ("foreign") {
		entries.foreign(binding(x.binding).target, x)
		fixed(entries.value(entries.target(x)))
	 }
	 & ("call") { calls.call(expression, f, x, tail) }
	 & ("op") {
		a = expression(f, part(x, 0), #False())
		b = @if(arrays.length(x.parts) == 2, move(expression(f, part(x, 1), #False())), "")
		checked(f, x, operation(x, move(a), b))
	 }
	 & (_) { fail("7.2", x.token.at, "Unexpected syntax in the generated program.") }
}

// expression passes the tail position through blocks, provisions and
// short-circuit operations. Ordinary results go to the common exit.
expression = (f : #Frame, x : #Node, tail : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> #Value {
	hit(f, x)
	x.form
	|> ("frozen") { expression(f, part(x, 0), tail) }
	 & ("block") { block(f, x, tail) }
	 & ("provide") { services.provide(expression, f, x, tail) }
	 & ("op" ? x.name == "&&") { conditional(f, part(x, 0), part(x, 1), none, tail) }
	 & ("op" ? x.name == "||") { conditional(f, part(x, 0), none, part(x, 1), tail) }
	 & ("macro") {
		args = part(x, 0)
		@if(x.name == "if" && arrays.length(args.parts) == 3, conditional(f, part(args, 0), part(args, 1), part(args, 2), tail), {
			fail("7.1", x.token.at, "Cannot expand '@" <> x.name <> "'.")
		})
	 }
	 & (_) {
		value = evaluate(f, x, tail)
		@if(tail && value.code != "", f.code.add("result=" <> move(value) <> ";goto failed;\n"), ())
		value
	 }
}
