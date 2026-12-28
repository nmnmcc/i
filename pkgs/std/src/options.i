// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Values that may be absent.

(
	(csharp) = std/languages,
)

(
	Option,
	#None(..),
	#Some(..),
	is_some,
	is_none,
	or_panic,
	default_value,
	default_with,
	map,
	flat_map,
	filter,
	or_else,
	each,
	to_array,
)

#None = ()
#Some = [A](A)
Option = [A] #None | #Some[A]

// Whether the option has a value.
is_some : [A](Option[A]) -> Bool = (#Some(_)) { #True() } & (#None()) { #False() }

// Whether the option has no value.
is_none : [A](Option[A]) -> Bool = (#Some(_)) { #False() } & (#None()) { #True() }

// The value. An empty option stops the program.
or_panic : [A](Option[A]) -> A = (#Some(value)) { value } & (#None()) { panic("options.or_panic: the option is empty.") }

// The value, or the given one when there is none.
default_value = [A](option : Option[A], value : A) -> A {
	option |> (#Some(found)) { found } & (#None()) { value }
}

// The value, or the result of 'make' when there is none. 'make' is not called when there is a value.
default_with = [A, N](option : Option[A], make : () <- (..N) -> A) -> A {
	option |> (#Some(found)) { found } & (#None()) { make() }
}

// Applies 'change' to the value, if there is one.
map = [A, B, N](option : Option[A], change : (A) <- (..N) -> B) -> Option[B] {
	option |> (#Some(value)) { #Some(change(value)) } & (#None()) { #None() }
}

// Applies 'next', which can also find nothing, to the value, if there is one.
flat_map = [A, B, N](option : Option[A], next : (A) <- (..N) -> Option[B]) -> Option[B] {
	option |> (#Some(value)) { next(value) } & (#None()) { #None() }
}

// Keeps the value only if it satisfies 'keep'.
filter = [A, N](option : Option[A], keep : (A) <- (..N) -> Bool) -> Option[A] {
	option
	|> (#Some(value)) { keep(value) |> (#True()) { #Some(value) } & (#False()) { #None() } }
	 & (#None()) { #None() }
}

// The first option if it has a value, and the second otherwise.
or_else = [A](option : Option[A], other : Option[A]) -> Option[A] {
	option |> (#Some(value)) { #Some(value) } & (#None()) { other }
}

// Calls 'action' with the value, if there is one.
each = [A, N](option : Option[A], action : (A) <- (..N) -> ()) -> () {
	option |> (#Some(value)) { action(value) } & (#None()) { () }
}

--- csharp pure
using System.Collections.Immutable;

// 'arrays.of', which this module cannot import: 'std/collections/arrays' imports it.
public static ImmutableArray<A> Items<A>(params ImmutableArray<A> items) => items;
--- i

// An array with the value, or an empty array.
to_array : [A](Option[A]) -> Array[A] = (#Some(value)) { items(value) } & (#None()) { items() }
