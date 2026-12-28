// SPDX-License-Identifier: GPL-3.0-or-later

// What the inference has learned so far, which type each variable stands for, and unification, which learns more.

(
	(#Infinite, #Mismatch) = type_inference/errors,
	(#Arrow, #BoolType, #IntType, #Variable, Type) = type_inference/types,
)

(
	#Substitution(..),
	live,
	resolve,
	unify,
)

// #Substitution is what the inference has learned: the type that each variable stands for, as far as it is known.
#Substitution = (
	// fresh returns a variable that no type uses yet.
	fresh = () -> Type,
	// find returns the type that the variable stands for, if it is known.
	find = (variable : Int) -> Option[Type],
	// bind lets the variable stand for the type.
	bind = (variable : Int, type : Type) -> (),
)

// Learned is what a substitution holds: the number of variables, and the types of those that are known.
Learned = (next = Int, types = #Map[Int, Type])

// live runs 'body' with a substitution that knows nothing yet.
live = [A, N](body : () <- (..N, #Substitution) -> A) -> A {
	empty : Learned = (next = 0, types = maps.empty())
	states.cell(empty, (read : () -> Learned, _ : (Learned) -> (), change : ((Learned) -> Learned) -> Learned) -> A {
		body() <- (#Substitution(
			fresh = () {
				after = change((learned) { (..learned, next = learned.next + 1) })
				#Variable(after.next - 1)
			},
			find = (variable) { maps.get(read().types, variable) },
			bind = (variable, type) {
				_ = change((learned) { (..learned, types = maps.insert(learned.types, variable, type)) })
				()
			},
		))
	})
}

// resolve returns 'type' with every variable that is known replaced by what it stands for.
resolve = (type : Type) <- (substitution : #Substitution) -> Type {
	type
	|> (#Variable(variable)) {
		substitution.find(variable) |> (#Some(known)) { resolve(known) } & (#None()) { type }
	}
	 & (#Arrow(parameter, result)) { #Arrow(parameter = resolve(parameter), result = resolve(result)) }
	 & (_ : #IntType | #BoolType) { type }
}

// unify makes two types the same, by learning what their variables stand for. It raises '#Mismatch' if they cannot be
// the same, and '#Infinite' if a variable would have to contain itself.
unify = (first : Type, second : Type) -> () {
	(resolve(first), resolve(second))
	|> ((#Variable(v), #Variable(w)) ? v == w) { () }
	 & ((#Variable(v), type)) { assign(v, type) }
	 & ((type, #Variable(v))) { assign(v, type) }
	 & ((first : #Arrow, second : #Arrow)) {
		unify(first.parameter, second.parameter)
		unify(first.result, second.result)
	 }
	 & ((first, second)) { @if(first == second, (), raise(#Mismatch(first = first, second = second))) }
}

// assign binds the variable, unless the type contains it, which makes a type without an end.
assign = (variable : Int, type : Type) <- (substitution : #Substitution) -> () {
	@if(
		sets.contains(types.free_variables(type), variable),
		raise(#Infinite(variable = #Variable(variable), type = type)),
		substitution.bind(variable, type),
	)
}
