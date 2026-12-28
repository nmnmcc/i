// SPDX-License-Identifier: GPL-3.0-or-later

// Values and errors as text.

(
	(
		#Closure,
		#Integer,
		#InvalidArguments,
		#InvalidArity,
		#InvalidSyntax,
		#NotAProcedure,
		#Null,
		#Pair,
		#Primitive,
		#Real,
		#Symbol,
		#Text,
		#Unbound,
		#UnexpectedEnd,
		#UnopenedList,
		#UnterminatedString,
		#Void,
		SchemeError,
		Value,
	) = lisp/values,
)

(
	write,
	display,
	describe,
)

// write returns a value as Scheme source text, with strings in quotes, as the procedure 'write' prints it.
write = (value : Value) -> String { to_string(value, quoted = #True()) }

// display returns a value with its strings as they are, as the procedure 'display' prints it.
display = (value : Value) -> String { to_string(value, quoted = #False()) }

to_string = (value : Value, quoted : Bool) -> String {
	value
	|> (#Integer(number)) { show(number) }
	 & (#Real(number)) { show(number) }
	 & (#Text(text)) { @if(quoted, show(text), text) }
	 & (#Symbol(name)) { name }
	 & (#True()) { "#t" }
	 & (#False()) { "#f" }
	 & (#Null()) { "()" }
	 & (#Pair(_, _)) { "(" <> strings.join(element_texts(value, quoted, #Nil()), " ") <> ")" }
	 & (#Closure(name, ..)) { "#<procedure " <> name <> ">" }
	 & (#Primitive(name)) { "#<primitive " <> name <> ">" }
	 & (#Void()) { "" }
}

// element_texts returns 'texts', which are held the last one first, followed by those of the elements of the list
// 'value'. The last value of a list that does not end as a list does comes after a '.'.
element_texts = (value : Value, quoted : Bool, texts : List[String]) -> Array[String] {
	value
	|> (#Null()) { lists.to_array(lists.reverse(texts)) }
	 & (#Pair(head, tail)) { element_texts(tail, quoted, #Cons(to_string(head, quoted), texts)) }
	 & (_) { lists.to_array(lists.reverse(#Cons(". " <> to_string(value, quoted), texts))) }
}

// describe returns what is wrong in a Scheme program, for a message.
describe : (SchemeError) -> String =
	  (#Unbound(name)) { "unbound variable: " <> name }
	& (#InvalidArguments(name, arguments)) {
		written = arguments
			|> lists.map(write)
			|> lists.to_array
			|> strings.join(" ")
		"bad arguments to " <> name <> ": " <> written
	}
	& (#NotAProcedure(value)) { "not a procedure: " <> write(value) }
	& (#InvalidSyntax(name, form)) { "bad syntax in " <> name <> ": " <> write(form) }
	& (#InvalidArity(name, expected, count)) {
		"wrong number of arguments to " <> name <> ": expected " <> show(expected) <> ", got " <> show(count)
	}
	& (#UnterminatedString()) { "cannot read: unterminated string" }
	& (#UnexpectedEnd()) { "cannot read: unexpected end of input" }
	& (#UnopenedList()) { "cannot read: unexpected ')'" }
