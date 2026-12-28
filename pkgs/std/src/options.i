// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Values that may be absent. Use an option where there can be nothing to give, such as for a key that a map does not
// have.
//
//     maps.get(ages, "ada") |> (#Some(age)) { show(age) } & (#None()) { "unknown" }

(
	(if) = std/core,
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

// Option is a value that may be absent: '#Some' with it, or '#None'.
Option = [A] #None | #Some[A]

#None = ()
#Some = [A](A)

// is_some reports whether the option has a value.
is_some : [A](Option[A]) -> Bool = (#Some(_)) { #True() } & (#None()) { #False() }

// is_none reports whether the option has no value.
is_none : [A](Option[A]) -> Bool = (#Some(_)) { #False() } & (#None()) { #True() }

// or_panic returns the value. An empty option stops the program.
or_panic : [A](Option[A]) -> A = (#Some(value)) { value } & (#None()) { panic("options.or_panic: the option is empty.") }

// default_value returns the value of 'option', or 'value' when it has none.
default_value = [A](option : Option[A], value : A) -> A {
	option |> (#Some(found)) { found } & (#None()) { value }
}

// default_with returns the value of 'option', or what 'make' returns when it has none. 'make' is not called when there
// is a value.
default_with = [A, N](option : Option[A], make : () <- (..N) -> A) -> A {
	option |> (#Some(found)) { found } & (#None()) { make() }
}

// map returns the option with what 'change' makes of its value, if it has one.
map = [A, B, N](option : Option[A], change : (A) <- (..N) -> B) -> Option[B] {
	option |> (#Some(value)) { #Some(change(value)) } & (#None()) { #None() }
}

// flat_map returns what 'next', which can also find nothing, makes of the value, if there is one.
flat_map = [A, B, N](option : Option[A], next : (A) <- (..N) -> Option[B]) -> Option[B] {
	option |> (#Some(value)) { next(value) } & (#None()) { #None() }
}

// filter returns the option if its value satisfies 'keep', and '#None' otherwise.
filter = [A, N](option : Option[A], keep : (A) <- (..N) -> Bool) -> Option[A] {
	flat_map(option, (value) { @if(keep(value), #Some(value), #None()) })
}

// or_else returns 'option' if it has a value, and 'other' otherwise.
or_else = [A](option : Option[A], other : Option[A]) -> Option[A] {
	option |> (#Some(value)) { #Some(value) } & (#None()) { other }
}

// each calls 'action' with the value, if there is one.
each = [A, N](option : Option[A], action : (A) <- (..N) -> ()) -> () {
	option |> (#Some(value)) { action(value) } & (#None()) { () }
}

--- csharp pure
using System.Collections.Immutable;

// 'arrays.of', which this module cannot import: 'std/collections/arrays' imports it.
public static ImmutableArray<A> Items<A>(params ImmutableArray<A> items) => items;
--- i

// to_array returns an array with the value, or an empty array.
to_array : [A](Option[A]) -> Array[A] = (#Some(value)) { items(value) } & (#None()) { items() }
