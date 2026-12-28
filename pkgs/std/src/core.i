// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What nearly every program uses: the conditional, values as text, order, and conversion between numbers.
//
//     label = @if(compare(first, second) < 0, "before", "not before")

(
	(csharp) = std/languages,
)

(
	if,
	not,
	compare,
	hash,
	show,
	to_float,
	to_int,
	bound,
)

// if is the conditional: '@if(condition, yes, no)' is the value of 'yes' when 'condition' is true, and of 'no' when it
// is not. It is a macro, so only the chosen expression is evaluated.
if = (condition : #Syntax, yes : #Syntax, no : #Syntax) -> #Syntax {
	`{ ~condition |> (#True()) { ~yes } & (#False()) { ~no } }
}

// not returns the other Boolean.
not : (Bool) -> Bool = (#True()) { #False() } & (#False()) { #True() }

// compare returns -1, 0, or 1, as 'first' orders before, equal to, or after 'second'. Numbers order by value and
// strings by their UTF-16 code units. A set orders by constructor, in the order of definition, and then element by
// element. Values of different kinds order as numbers, strings, bytes, sets, and arrays.
compare = (first : Data, second : Data) -> Int { order(first, second) }

// hash returns a number that equal values share. It is the same in every run.
hash = (value : Data) -> Int { hash_of(value) }

--- csharp pure
using System;
using System.Threading.Tasks;
using I.Runtime;

// show returns 'value' written as i source text, such as '#Some("a")'. The module of a nominal type can say what is
// written for its values, with a function 'to_source'.
public static string Show<A>(A value) => global::I.Runtime.Runtime.Show(value);

public static long Order(object first, object second) => Operations.Order(first, second);

public static long HashOf(object value) => Operations.Hash(value);

// to_float returns the Float that is nearest to 'value'.
public static double ToFloat(long value) => value;

// to_int returns the integer part of 'value', rounded toward zero. A value that is not in the range of Int stops the
// program.
public static long ToInt(double value) =>
    value >= long.MinValue && value < 9223372036854775808.0
        ? (long)value
        : throw new ProgramStoppedException($"core.to_int: {Show(value)} is not in the range of Int.");

// bound returns a function that calls 'function' with the services of the caller of 'bound', whoever calls it. A region
// calls a function that it receives with the services of its own call, so the delegate that it returns keeps them.
public static Func<A, ValueTask<B>> Bound<A, B>(Func<A, ValueTask<B>> function) => value => function(value);
