// SPDX-License-Identifier: GPL-3.0-or-later

// Values and errors as text.

(
	(
		#Arity,
		#Closure,
		#Integer,
		#InvalidArguments,
		#InvalidSyntax,
		#NotAProcedure,
		#Null,
		#Pair,
		#Primitive,
		#Real,
		#Symbol,
		#Text,
		#Unbound,
		#Unreadable,
		#Void,
		Error,
		Value,
	) = lisp/values,
)

(
	write,
	display,
	describe,
)

// As Scheme source text, with strings in quotes, as 'write' prints.
write = (value : Value) -> String { to_string(value, #True()) }

// With strings as they are, as 'display' prints.
display = (value : Value) -> String { to_string(value, #False()) }

to_string = (value : Value, quoted : Bool) -> String {
	value
	|> (#Integer(n)) { show(n) }
	 & (#Real(x)) { show(x) }
	 & (#Text(text)) { @if(quoted, show(text), text) }
	 & (#Symbol(name)) { name }
	 & (#True()) { "#t" }
	 & (#False()) { "#f" }
	 & (#Null()) { "()" }
	 & (#Pair(head, tail)) { "(" <> to_string(head, quoted) <> tail_to_string(tail, quoted) <> ")" }
	 & (#Closure(name, _, _, _)) { "#<procedure " <> name <> ">" }
	 & (#Primitive(name)) { "#<primitive " <> name <> ">" }
	 & (#Void()) { "" }
}

// What follows the first element of a pair.
tail_to_string = (tail : Value, quoted : Bool) -> String {
	tail
	|> (#Null()) { "" }
	 & (#Pair(head, rest)) { " " <> to_string(head, quoted) <> tail_to_string(rest, quoted) }
	 & (_) { " . " <> to_string(tail, quoted) }
}

describe : (Error) -> String =
	  (#Unbound(name)) { "unbound variable: " <> name }
	& (#InvalidArguments(name, arguments)) {
		written = arguments |> lists.map(write) |> lists.to_array |> strings.join(" ")

		"bad arguments to " <> name <> ": " <> written
	}
	& (#NotAProcedure(value)) { "not a procedure: " <> write(value) }
	& (#InvalidSyntax(what, form)) { "bad syntax in " <> what <> ": " <> write(form) }
	& (#Arity(name, expected, count)) {
		"wrong number of arguments to " <> name <> ": expected " <> show(expected) <> ", got " <> show(count)
	}
	& (#Unreadable(problem)) { "cannot read: " <> problem }
