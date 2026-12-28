// SPDX-License-Identifier: GPL-3.0-or-later

// Runs the generator, and answers the script.

(
	coroutines/dialogs,
	coroutines/generators,
)

main = () {
	generators.print_all(start((yield : (Int) -> ()) { generators.count(1, 3, yield) }))
	dialogs.answer(start(dialogs.greet), #Cons("Ada", #Cons("London", #Nil())))
	dialogs.answer(start(dialogs.greet), #Cons("Grace", #Nil()))
}
