// SPDX-License-Identifier: GPL-3.0-or-later

// Values of a nominal type cross into a C region and back.
(
	describe,
	older,
)

#Person = (name = String, age = Int)

--- c pure
// describe returns the name and age of the person.
describe : (#Person) -> String = person_description
// older returns the person a year later.
older : (#Person) -> #Person = person_older

--- i
main = () {
	ada = #Person(name = "Ada", age = 36)
	print(describe(ada))
	print(show(older(ada)))
}
