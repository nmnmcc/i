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

// A macro can compute. This one writes a power as a product: it receives the base as syntax, and the value of the exponent.
power = (base : #Syntax, exponent : Int) -> #Syntax {
	exponent == 1 |> (#True()) { base } & (#False()) { `{ ~base * ~{ power(base, exponent - 1) } } }
}
