// SPDX-License-Identifier: GPL-3.0-or-later

// The ways in which an expression can fail to have a type.

(
	(Type, render_together) = type_inference/types,
)

(
	#Unbound(..),
	#Mismatch(..),
	#Infinite(..),
	TypeError,
	describe,
)

#Unbound = (String)
#Mismatch = (Type, Type)
#Infinite = (Type, Type) // a variable and a type that contains it
TypeError = #Unbound | #Mismatch | #Infinite

describe =
	  (#Unbound(name)) { "unbound name " <> name }
	& (#Mismatch(first, second)) { "cannot unify " <> strings.join(render_together(arrays.of(first, second)), " with ") }
	& (#Infinite(variable, type)) { "infinite type " <> strings.join(render_together(arrays.of(variable, type)), " = ") }
