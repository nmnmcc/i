// SPDX-License-Identifier: GPL-3.0-or-later

// Algorithm W.

(
	(#Unbound, TypeError) = type_inference/errors,
	(#Apply, #Boolean, #Integer, #Lambda, #Let, #Name, Expression) = type_inference/syntax,
	(#Arrow, #BoolType, #IntType, #Scheme, #Variable, Environment, Type, free) = type_inference/types,
	(#Inference, fresh, resolve, unify) = type_inference/unify,
)

(
	infer,
)

// Replaces the generic variables of a scheme with fresh ones.
instantiate = (scheme : #Scheme) <- (state : #State[#Inference]) -> Type {
	renaming = sets.fold(scheme.generic, maps.empty(), (found, v) {
		maps.insert(found, v, fresh())
	})
	rename(scheme.body, renaming)
}

rename = (t : Type, renaming : #Map[Int, Type]) -> Type {
	t
	|> (#Variable(v)) { maps.get_or(renaming, v, t) }
	 & (#Arrow(parameter, result)) { #Arrow(rename(parameter, renaming), rename(result, renaming)) }
	 & (_) { t }
}

// Makes a type generic in the variables that the environment does not mention.
generalize = (environment : Environment, t : Type) <- (state : #State[#Inference]) -> #Scheme {
	used = maps.fold(environment, sets.empty(), (found, _, scheme) {
		sets.union(found, sets.difference(free(resolve(scheme.body)), scheme.generic))
	})
	body = resolve(t)
	#Scheme(generic = sets.difference(free(body), used), body = body)
}

monomorphic = (t : Type) { #Scheme(generic = sets.empty(), body = t) }

infer = (environment : Environment, expression : Expression)
	<- (state : #State[#Inference], fail : #Fail[TypeError]) -> Type {
	expression
	|> (#Integer(_)) { #IntType() }
	 & (#Boolean(_)) { #BoolType() }
	 & (#Name(name)) {
		maps.get(environment, name)
		|> (#Some(scheme)) { instantiate(scheme) }
		 & (#None()) { raise(#Unbound(name)) }
	 }
	 & (#Lambda(name, body)) {
		parameter = fresh()
		#Arrow(parameter, infer(maps.insert(environment, name, monomorphic(parameter)), body))
	 }
	 & (#Apply(function, argument)) {
		function_type = infer(environment, function)
		argument_type = infer(environment, argument)
		result = fresh()
		unify(function_type, #Arrow(argument_type, result))
		result
	 }
	 & (#Let(name, value, body)) {
		scheme = generalize(environment, infer(environment, value))
		infer(maps.insert(environment, name, scheme), body)
	 }
}
