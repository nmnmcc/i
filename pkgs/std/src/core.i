// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Values as text, order, and conversion between numbers.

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
compare : (Data, Data) -> Int = @extern("i_n_order", pure = #True(), plain = #True())

// hash returns a number that equal values share. It is the same in every run.
hash : (Data) -> Int = @extern("i_n_hash", pure = #True(), plain = #True())

// show returns 'value' written as i source text, such as '#Some("a")'. The module of a nominal type can say what is
// written for its values, with a function 'to_source'.
show : [A](A) -> String = @extern("i_p_show", pure = #True())

// to_float returns the Float that is nearest to 'value'.
to_float : (Int) -> Float = @extern("i_n_to_float", pure = #True(), plain = #True())

// to_int returns the integer part of 'value', rounded toward zero. A value that is not in the range of Int stops the
// program.
to_int : (Float) -> Int = @extern("i_n_truncate", pure = #True(), plain = #True())

// bound captures the services that a function needs. Calling the result supplies those services.
bound : [A, B, N]((A) <- (..N) -> B) <- (..N) -> (A) -> B = @extern("i_p_bound", pure = #True())
