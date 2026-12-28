// SPDX-License-Identifier: GPL-3.0-or-later

// Algorithm W.

(
	(#Unbound) = type_inference/errors,
	(#Substitution) = type_inference/substitutions,
	(#Apply, #Boolean, #Integer, #Lambda, #Let, #Name, Expression) = type_inference/syntax,
	(#Arrow, #BoolType, #IntType, #Scheme, #Variable, Environment, Type) = type_inference/types,
)

(
	infer,
)

// infer returns the type of an expression whose names have the types of the environment, as far as the substitution of
// its caller knows it. It raises a 'TypeError' if the expression has no type.
infer = (environment : Environment, expression : Expression) <- (substitution : #Substitution) -> Type {
	expression
	|> (#Integer(_)) { #IntType() }
	 & (#Boolean(_)) { #BoolType() }
	 & (#Name(name)) {
		maps.get(environment, name)
		|> (#Some(scheme)) { instantiate(scheme) }
		 & (#None()) { raise(#Unbound(name = name)) }
	 }
	 & (#Lambda(name, body)) {
		parameter = substitution.fresh()
		result = infer(maps.insert(environment, name, monomorphic(parameter)), body)
		#Arrow(parameter = parameter, result = result)
	 }
	 & (#Apply(function, argument)) {
		function_type = infer(environment, function)
		argument_type = infer(environment, argument)
		result = substitution.fresh()
		substitutions.unify(function_type, #Arrow(parameter = argument_type, result = result))
		result
	 }
	 & (#Let(name, value, body)) {
		scheme = generalize(environment, infer(environment, value))
		infer(maps.insert(environment, name, scheme), body)
	 }
}

// instantiate returns the type of a scheme with fresh variables in place of its generic ones.
instantiate = (scheme : #Scheme) <- (substitution : #Substitution) -> Type {
	renaming = sets.fold(scheme.generic, maps.empty(), (renaming, variable) {
		maps.insert(renaming, variable, substitution.fresh())
	})
	rename(scheme.body, renaming)
}

rename = (type : Type, renaming : #Map[Int, Type]) -> Type {
	type
	|> (#Variable(variable)) { maps.get_or(renaming, variable, type) }
	 & (#Arrow(parameter, result)) {
		#Arrow(parameter = rename(parameter, renaming), result = rename(result, renaming))
	 }
	 & (_ : #IntType | #BoolType) { type }
}

// generalize makes a type generic in the variables that the environment does not mention.
generalize = (environment : Environment, type : Type) -> #Scheme {
	used = maps.fold(environment, sets.empty(), (used, _, scheme) {
		free = types.free_variables(substitutions.resolve(scheme.body))
		sets.union(used, sets.difference(free, scheme.generic))
	})
	body = substitutions.resolve(type)
	#Scheme(generic = sets.difference(types.free_variables(body), used), body = body)
}

monomorphic = (type : Type) -> #Scheme { #Scheme(generic = sets.empty(), body = type) }
