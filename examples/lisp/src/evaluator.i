// SPDX-License-Identifier: GPL-3.0-or-later

// The evaluator. Evaluating a form and applying a procedure call each other, so they share a module.

(
	lisp/builtins,
	lisp/machine,
	(definition, is_special, unzip) = lisp/syntax,
	(
		#Arity,
		#Closure,
		#InvalidArguments,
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
	top_level,
)

// Defines the primitive procedures as global names.
install = () {
	arrays.each(builtins.names, (name) { machine.define(name, #Primitive(name)) })
}

// Evaluates a form at the top level, where 'define' makes a global name.
top_level = (form : Value) -> Value {
	definition(form)
	|> (#Some((name, expression))) {
		machine.define(name, defined_value(name, expression, maps.empty()))
		#Void()
	}
	 & (#None()) { evaluate(form, maps.empty()) }
}

evaluate = (expression : Value, env : Env) -> Value {
	expression
	|> (#Symbol(name)) { machine.load(locate(name, env)) }
	 & (#Pair(head, rest)) { combination(head, rest, env) }
	 & (#Null()) { raise(#InvalidSyntax("application", expression)) }
	 & (_) { expression }
}

// The location of a local name, or else of a global one.
locate = (name : String, env : Env) {
	maps.get(env, name)
	|> options.or_else(machine.global(name))
	|> (#Some(location)) { location }
	 & (#None()) { raise(#Unbound(name)) }
}

// A special form, or the application of a procedure.
combination = (head : Value, rest : Value, env : Env) -> Value {
	(head, rest)
	|> ((#Symbol("quote"), #Pair(datum, #Null()))) { datum }
	 & ((#Symbol("if"), #Pair(test, #Pair(consequent, alternative)))) {
		// Without an alternative, the body is empty, and its value is '#Void'.
		@if(truthy(evaluate(test, env)), evaluate(consequent, env), body(alternative, env))
	 }
	 & ((#Symbol("cond"), _)) { cond(rest, env) }
	 & ((#Symbol("lambda"), #Pair(parameters, forms))) { #Closure("lambda", parameters, forms, env) }
	 & ((#Symbol("let"), #Pair(#Symbol(name), #Pair(bindings, forms)))) {
		// A named 'let' is a procedure that can call itself.
		(parameters, expressions) = unzip(bindings)
		location = machine.allocate(#Void())
		procedure = #Closure(name, parameters, forms, maps.insert(env, name, location))
		machine.save(location, procedure)
		apply(procedure, evaluate_each(expressions, env))
	 }
	 & ((#Symbol("let"), #Pair(bindings, forms))) {
		(parameters, expressions) = unzip(bindings)
		apply(#Closure("let", parameters, forms, env), evaluate_each(expressions, env))
	 }
	 & ((#Symbol("begin"), _)) { body(rest, env) }
	 & ((#Symbol("and"), _)) { conjunction(rest, env, #True()) }
	 & ((#Symbol("or"), _)) { disjunction(rest, env) }
	 & ((#Symbol("set!"), #Pair(#Symbol(name), #Pair(expression, #Null())))) {
		machine.save(locate(name, env), evaluate(expression, env))
		#Void()
	 }
	 & ((#Symbol(name), _) ? is_special(name)) { raise(#InvalidSyntax(name, rest)) }
	 & (_) { apply(evaluate(head, env), evaluate_each(rest, env)) }
}

// Every value but '#f' counts as true.
truthy = (value : Value) -> Bool { value != #False() }

cond = (clauses : Value, env : Env) -> Value {
	clauses
	|> (#Null()) { #Void() }
	 & (#Pair(#Pair(#Symbol("else"), forms), _)) { body(forms, env) }
	 & (#Pair(#Pair(test, #Null()), others)) {
		// A clause without a body has the value of its test.
		result = evaluate(test, env)
		@if(truthy(result), result, cond(others, env))
	 }
	 & (#Pair(#Pair(test, forms), others)) {
		@if(truthy(evaluate(test, env)), body(forms, env), cond(others, env))
	 }
	 & (_) { raise(#InvalidSyntax("cond", clauses)) }
}

conjunction = (forms : Value, env : Env, last : Value) -> Value {
	forms
	|> (#Null()) { last }
	 & (#Pair(form, others)) {
		result = evaluate(form, env)
		@if(truthy(result), conjunction(others, env, result), result)
	 }
	 & (_) { raise(#InvalidSyntax("and", forms)) }
}

disjunction = (forms : Value, env : Env) -> Value {
	forms
	|> (#Null()) { #False() }
	 & (#Pair(form, others)) {
		result = evaluate(form, env)
		@if(truthy(result), result, disjunction(others, env))
	 }
	 & (_) { raise(#InvalidSyntax("or", forms)) }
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
			raise(#Arity(name, lists.length(values.to_list(parameters)), lists.length(arguments)))
		 }
	}
	 & (#Primitive("apply")) {
		arguments
		|> (#Cons(function, #Cons(items, #Nil()))) { apply(function, values.to_list(items)) }
		 & (_) { raise(#InvalidArguments("apply", arguments)) }
	 }
	 & (#Primitive(name)) { builtins.call(name, arguments) }
	 & (_) { raise(#NotAProcedure(procedure)) }
}

// The environment with the parameters bound to the arguments, or '#None' if their numbers do not match.
bind = (parameters : Value, arguments : List[Value], env : Env) -> Option[Env] {
	(parameters, arguments)
	|> ((#Null(), #Nil())) { #Some(env) }
	 & ((#Pair(#Symbol(name), others), #Cons(argument, rest))) {
		bind(others, rest, maps.insert(env, name, machine.allocate(argument)))
	 }
	 & ((#Symbol(name), _)) { #Some(maps.insert(env, name, machine.allocate(values.of_list(arguments)))) }
	 & (_) { #None() }
}

// The value of a definition. An anonymous procedure takes the name that is defined.
defined_value = (name : String, expression : Value, env : Env) -> Value {
	evaluate(expression, env)
	|> (#Closure("lambda", parameters, forms, scope)) { #Closure(name, parameters, forms, scope) }
	 & (value) { value }
}

// The value of the last form. A definition is visible in all of a body, so the locations are made first.
body = (forms : Value, env : Env) -> Value { sequence(forms, declare(forms, env)) }

declare = (forms : Value, env : Env) -> Env {
	forms
	|> (#Pair(form, others)) {
		definition(form)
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
	 & (_) { raise(#InvalidSyntax("body", forms)) }
}

// A form in a body, where 'declare' has already made the location that a 'define' fills.
statement = (form : Value, env : Env) -> Value {
	definition(form)
	|> (#Some((name, expression))) {
		machine.save(locate(name, env), defined_value(name, expression, env))
		#Void()
	}
	 & (#None()) { evaluate(form, env) }
}
