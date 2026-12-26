// SPDX-License-Identifier: GPL-3.0-or-later
// Values of a nominal type cross into a region and back.
(
	describe,
	older,
)

#Person = (name = String, age = Int)

--- csharp
public static string Describe(Person person) => $"{person.Name}, {person.Age}";
public static Person Older(Person person) => new(person.Name, person.Age + 1);

--- i
main = () {
	// The class takes the labels in the order of the definition, which is not the order of the alphabet.
	ada = #Person(name = "Ada", age = 36)
	print(describe(ada))
	print(show(older(ada)))
}
