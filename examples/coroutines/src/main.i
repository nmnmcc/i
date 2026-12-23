// SPDX-License-Identifier: GPL-3.0-or-later

// Runs the generator, and answers the script.

(
	(answer, greet) = coroutines/dialogs,
	(count, print_all) = coroutines/generators,
)

main = () {
	print_all(start((yield : (Int) -> ()) { count(1, 3, yield) }))
	answer(start(greet), #Cons("Ada", #Cons("London", #Nil())))
	answer(start(greet), #Cons("Grace", #Nil()))
}
