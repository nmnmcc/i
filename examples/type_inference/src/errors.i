// SPDX-License-Identifier: GPL-3.0-or-later

// The ways in which an expression can fail to have a type.

(
	(Type) = type_inference/types,
)

(
	#Unbound(..),
	#Mismatch(..),
	#Infinite(..),
	TypeError,
	describe,
)

// #Unbound says that nothing binds a name.
#Unbound = (name = String)

// #Mismatch says that two types cannot be the same.
#Mismatch = (first = Type, second = Type)

// #Infinite says that a variable would be a type that contains the variable.
#Infinite = (variable = Type, type = Type)

// TypeError is why an expression has no type.
TypeError = #Unbound | #Mismatch | #Infinite

// describe returns what is wrong, for a message.
describe : (TypeError) -> String =
	  (#Unbound(name)) { "unbound name " <> name }
	& (#Mismatch(first, second)) {
		"cannot unify " <> strings.join(types.render_together(arrays.of(first, second)), " with ")
	}
	& (#Infinite(variable, type)) {
		"infinite type " <> strings.join(types.render_together(arrays.of(variable, type)), " = ")
	}
