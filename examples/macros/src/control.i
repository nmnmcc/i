// SPDX-License-Identifier: GPL-3.0-or-later

// Macros. A name that a template binds cannot capture a name of the caller.

(
	unless,
	twice,
	power,
)

unless = (condition : #Syntax, body : #Syntax) {
	`{ ~condition |> (#True()) { () } & (#False()) { ~body } }
}

// The binding 'value' is private to the template.
twice = (e : #Syntax) {
	`{
		value = ~e
		value + value
	}
}

// A macro can compute. This one unrolls a power at compile time.
power = (base : #Syntax, exponent : #Syntax) {
	exponent
	|> (#Syntax("Int", digits, _)) { unroll(base, number(digits)) }
	 & (_) { panic("The exponent must be a literal.") }
}

unroll = (base : #Syntax, n : Int) -> #Syntax {
	n == 1 |> (#True()) { base } & (#False()) { `{ ~base * ~{ unroll(base, n - 1) } } }
}

number = (digits : String) { options.get(strings.parse_int(digits)) }
