// SPDX-License-Identifier: GPL-3.0-or-later

// Values of a nominal type pass to C and back.
(
	describe,
	older,
)

#Person = (name = String, age = Int)

// describe returns the name and age of the person.
describe : (#Person) -> String = @extern("person_description", pure = #True())
// older returns the person a year later.
older : (#Person) -> #Person = @extern("person_older", pure = #True())

main = () {
	ada = #Person(name = "Ada", age = 36)
	print(describe(ada))
	print(show(older(ada)))
}
