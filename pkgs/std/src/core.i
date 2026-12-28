// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What nearly every program uses: the conditional, values as text, order, and conversion between numbers.

(
	(csharp) = std/languages,
)

(
	if,
	not,
	show,
	compare,
	hash,
	to_float,
	to_int,
	bound,
)

--- csharp pure
using System;
using System.Collections.Generic;
using I.Runtime;
using System.Threading.Tasks;

public static string Show<A>(A value) => global::I.Runtime.Runtime.Show(value);

public static long Ordered(object first, object second) => Operations.Order(first, second);

public static long HashOf(object value) => Operations.Hash(value);

public static double ToFloat(long value) => value;

public static long ToInt(double value) => checked((long)value);

// A region calls a function that it receives with the services of its own call, so a delegate that it returns keeps
// them.
public static System.Func<A, ValueTask<B>> Bound<A, B>(System.Func<A, ValueTask<B>> function) => value => function(value);

--- i
// '@if(condition, yes, no)' is the value of 'yes' when the condition is true, and of 'no' when it is not. It is a
// macro, so only the chosen expression is evaluated.
if = (condition : #Syntax, yes : #Syntax, no : #Syntax) {
	`{ ~condition |> (#True()) { ~yes } & (#False()) { ~no } }
}

not = (#True()) { #False() } & (#False()) { #True() }

// -1, 0, or 1, as 'first' orders before, equal to, or after 'second'. Numbers order by value and strings by their UTF-16 code
// units. A set orders by constructor, in the order of definition, and then element by element. Values of different kinds
// order as numbers, strings, bytes, sets, and arrays.
compare = (first : Data, second : Data) -> Int { ordered(first, second) }

// A number that equal values share. It is the same in every run.
hash = (value : Data) -> Int { hash_of(value) }

// The region also defines:
// show(value) - the value written as i source text, such as '#Some("a")'. The module of a nominal type can say what is
// written for its values, with a function 'to_source'.
// to_float(value) - the nearest Float.
// to_int(value) - the integer part, rounded toward zero. A value outside the range of Int stops the program.
