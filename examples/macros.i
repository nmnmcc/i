// A macro is a function from syntax to syntax. It runs while the program compiles.

unless = (condition : #Syntax, body : #Syntax) {
	`{ ~condition |> (#True()) { () } & (#False()) { ~body } }
}

// The binding 'value' in the template cannot capture a name of the caller.
twice = (e : #Syntax) {
	`{
		value = ~e
		value + value
	}
}

// A macro can compute. This one unrolls a power at compile time.
power = (base : #Syntax, exponent : #Syntax) {
	exponent |> (#Syntax("Int", digits, _)) { unroll(base, number(digits)) } & (_) { panic("The exponent must be a literal.") }
}
unroll = (base : #Syntax, n : Int) -> #Syntax {
	n == 1 |> (#True()) { base } & (#False()) { `{ ~base * ~{ unroll(base, n - 1) } } }
}
number = (digits : String) { arrays.fold(strings.codes(digits), 0, (total, c) { total * 10 + c - 48 }) }

main = () {
	@unless(1 > 2, print("1 is not greater than 2"))
	value = 20
	print(show(@twice(value + 1)))
	print(show(@power(3, 4)))
}
