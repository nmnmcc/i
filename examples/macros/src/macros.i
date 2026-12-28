// SPDX-License-Identifier: GPL-3.0-or-later

// Macros that do what a function cannot: they see the names in their arguments, define names, and reject a wrong value
// while the program compiles. A name that a template binds cannot capture a name of the caller.

(
	inspect,
	enumerate,
	percent,
)

// inspect prints a name and its value: '@inspect(total)' prints 'total = 3'. A function does not see the names at its
// call.
inspect = (name : #Syntax) -> #Syntax {
	spelled = syntax.text(syntax.name_of(name))
	// 'text' is private to the template, so it does not capture a 'text' of the caller.
	`{
		text = show(~name)
		print(~spelled <> " = " <> text)
	}
}

// enumerate defines each name of a set as its position: '@enumerate((red, green))' at the top level of a module defines
// 'red' as 0 and 'green' as 1. A function cannot define names.
enumerate = (names : #Syntax) -> #Syntax {
	syntax.definitions(arrays.map_indexed(syntax.elements(names), (position, name) { (name, syntax.number(position)) }))
}

// percent is a number from 0 to 100 that the program writes. Another number is an error of the compiler, at the call.
percent = (value : Int) -> #Syntax {
	@if(value >= 0 && value <= 100, syntax.number(value), syntax.error("A percentage is from 0 to 100."))
}
