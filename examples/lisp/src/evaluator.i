// SPDX-License-Identifier: GPL-3.0-or-later

// The evaluator. Evaluating a form and applying a procedure call each other, so they share a module.

(
	lisp/builtins,
	(#Machine) = lisp/machines,
	lisp/syntax,
	(
		#Closure,
		#InvalidArguments,
		#InvalidArity,
		#InvalidSyntax,
		#NotAProcedure,
		#Null,
		#Pair,
		#Primitive,
		#Symbol,
		#Unbound,
		#Void,
		Env,
		Value,
	) = lisp/values,
)

(
	install,
	run,
)

// install defines the primitive procedures as global names.
install = () <- (machine : #Machine) -> () {
	arrays.each(builtins.names, (name) { machine.define(name, #Primitive(name)) })
}

// run evaluates a form at the top level, where 'define' makes a global name, and returns its value. It raises a
// 'values.SchemeError' for a mistake in the form.
run = (form : Value) <- (machine : #Machine) -> Value {
	syntax.definition(form)
	|> (#Some((name, expression))) {
		machine.define(name, defined_value(name, expression, maps.empty()))
		#Void()
	}
	 & (#None()) { evaluate(form, maps.empty()) }
}

evaluate = (expression : Value, env : Env) <- (machine : #Machine) -> Value {
	expression
	|> (#Symbol(name)) { machine.load(locate(name, env)) }
	 & (#Pair(head, rest)) { combination(head, rest, env) }
	 & (#Null()) { raise(#InvalidSyntax(name = "application", form = expression)) }
	 & (_) { expression }
}

// locate returns the location of a local name, or else of a global one.
locate = (name : String, env : Env) <- (machine : #Machine) -> Int {
	maps.get(env, name)
	|> options.or_else(machine.global(name))
	|> (#Some(location)) { location }
	 & (#None()) { raise(#Unbound(name = name)) }
}

// combination evaluates a special form, or applies a procedure.
combination = (head : Value, rest : Value, env : Env) <- (machine : #Machine) -> Value {
	(head, rest)
	|> ((#Symbol("quote"), #Pair(datum, #Null()))) { datum }
	 & ((#Symbol("if"), #Pair(test, #Pair(consequent, alternative)))) {
		// Without an alternative, the body is empty, and its value is '#Void'.
		@if(is_truthy(evaluate(test, env)), evaluate(consequent, env), body(alternative, env))
	 }
	 & ((#Symbol("cond"), _)) { cond(rest, env) }
	 & ((#Symbol("lambda"), #Pair(parameters, forms))) {
		#Closure(name = "lambda", parameters = parameters, forms = forms, env = env)
	 }
	 & ((#Symbol("let"), #Pair(#Symbol(name), #Pair(bindings, forms)))) {
		// A named 'let' is a procedure that can call itself.
		(parameters, expressions) = syntax.unzip(bindings)
		location = machine.allocate(#Void())
		inner = maps.insert(env, name, location)
		procedure = #Closure(name = name, parameters = parameters, forms = forms, env = inner)
		machine.save(location, procedure)
		apply(procedure, evaluate_each(expressions, env))
	 }
	 & ((#Symbol("let"), #Pair(bindings, forms))) {
		(parameters, expressions) = syntax.unzip(bindings)
		procedure = #Closure(name = "let", parameters = parameters, forms = forms, env = env)
		apply(procedure, evaluate_each(expressions, env))
	 }
	 & ((#Symbol("begin"), _)) { body(rest, env) }
	 & ((#Symbol("and"), _)) { conjunction(rest, env, last = #True()) }
	 & ((#Symbol("or"), _)) { disjunction(rest, env) }
	 & ((#Symbol("set!"), #Pair(#Symbol(name), #Pair(expression, #Null())))) {
		machine.save(locate(name, env), evaluate(expression, env))
		#Void()
	 }
	 & ((#Symbol(name), _) ? syntax.is_special(name)) { raise(#InvalidSyntax(name = name, form = rest)) }
	 & (_) { apply(evaluate(head, env), evaluate_each(rest, env)) }
}

// Every value but '#f' counts as true.
is_truthy = (value : Value) -> Bool { value != #False() }

cond = (clauses : Value, env : Env) -> Value {
	clauses
	|> (#Null()) { #Void() }
	 & (#Pair(#Pair(#Symbol("else"), forms), _)) { body(forms, env) }
	 & (#Pair(#Pair(test, #Null()), others)) {
		// A clause without a body has the value of its test.
		result = evaluate(test, env)
		@if(is_truthy(result), result, cond(others, env))
	 }
	 & (#Pair(#Pair(test, forms), others)) {
		@if(is_truthy(evaluate(test, env)), body(forms, env), cond(others, env))
	 }
	 & (_) { raise(#InvalidSyntax(name = "cond", form = clauses)) }
}

conjunction = (forms : Value, env : Env, last : Value) -> Value {
	forms
	|> (#Null()) { last }
	 & (#Pair(form, others)) {
		result = evaluate(form, env)
		@if(is_truthy(result), conjunction(others, env, result), result)
	 }
	 & (_) { raise(#InvalidSyntax(name = "and", form = forms)) }
}

disjunction = (forms : Value, env : Env) -> Value {
	forms
	|> (#Null()) { #False() }
	 & (#Pair(form, others)) {
		result = evaluate(form, env)
		@if(is_truthy(result), result, disjunction(others, env))
	 }
	 & (_) { raise(#InvalidSyntax(name = "or", form = forms)) }
}

evaluate_each = (forms : Value, env : Env) -> List[Value] {
	values.to_list(forms) |> lists.map((form) { evaluate(form, env) })
}

apply = (procedure : Value, arguments : List[Value]) -> Value {
	procedure
	|> (#Closure(name, parameters, forms, env)) {
		bind(parameters, arguments, env)
		|> (#Some(inner)) { body(forms, inner) }
		 & (#None()) {
			expected = lists.length(values.to_list(parameters))
			raise(#InvalidArity(name = name, expected = expected, count = lists.length(arguments)))
		 }
	}
	 & (#Primitive("apply")) {
		arguments
		|> (#Cons(function, #Cons(items, #Nil()))) { apply(function, values.to_list(items)) }
		 & (_) { raise(#InvalidArguments(name = "apply", arguments = arguments)) }
	 }
	 & (#Primitive(name)) { builtins.call(name, arguments) }
	 & (_) { raise(#NotAProcedure(value = procedure)) }
}

// bind returns the environment with the parameters bound to the arguments, unless their numbers do not match.
bind = (parameters : Value, arguments : List[Value], env : Env) <- (machine : #Machine) -> Option[Env] {
	(parameters, arguments)
	|> ((#Null(), #Nil())) { #Some(env) }
	 & ((#Pair(#Symbol(name), others), #Cons(argument, rest))) {
		bind(others, rest, maps.insert(env, name, machine.allocate(argument)))
	 }
	 & ((#Symbol(name), _)) { #Some(maps.insert(env, name, machine.allocate(values.from_list(arguments)))) }
	 & (_) { #None() }
}

// defined_value returns the value of a definition. An anonymous procedure takes the name that is defined.
defined_value = (name : String, expression : Value, env : Env) -> Value {
	evaluate(expression, env)
	|> (procedure : #Closure ? procedure.name == "lambda") { #Closure(..procedure, name = name) }
	 & (value) { value }
}

// body returns the value of the last form of a body. A definition is visible in all of the body, so the locations are
// made first.
body = (forms : Value, env : Env) -> Value { sequence(forms, declare(forms, env)) }

declare = (forms : Value, env : Env) <- (machine : #Machine) -> Env {
	forms
	|> (#Pair(form, others)) {
		syntax.definition(form)
		|> (#Some((name, _))) { declare(others, maps.insert(env, name, machine.allocate(#Void()))) }
		 & (#None()) { declare(others, env) }
	}
	 & (_) { env }
}

sequence = (forms : Value, env : Env) -> Value {
	forms
	|> (#Null()) { #Void() }
	 & (#Pair(form, #Null())) { statement(form, env) }
	 & (#Pair(form, others)) {
		_ = statement(form, env)
		sequence(others, env)
	 }
	 & (_) { raise(#InvalidSyntax(name = "body", form = forms)) }
}

// statement evaluates a form of a body, where 'declare' has already made the location that a 'define' fills.
statement = (form : Value, env : Env) <- (machine : #Machine) -> Value {
	syntax.definition(form)
	|> (#Some((name, expression))) {
		machine.save(locate(name, env), defined_value(name, expression, env))
		#Void()
	}
	 & (#None()) { evaluate(form, env) }
}
