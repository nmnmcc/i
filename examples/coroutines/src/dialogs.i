// SPDX-License-Identifier: GPL-3.0-or-later

// A script: it waits for an answer before it continues.

(
	greet,
	answer,
)

greet = (ask : (String) -> String) {
	name = ask("Name?")
	place = ask("Where are you, " <> name <> "?")
	name <> " is in " <> place
}

answer = (step : Step[String, String, String], replies : List[String]) -> () {
	(step, replies)
	|> ((#Done(result), _)) { print(result) }
	 & ((#Wait(question, resume), #Cons(reply, rest))) {
		print(question <> " " <> reply)
		answer(resume(reply), rest)
	 }
	 & ((#Wait(question, _), #Nil())) { print("No reply to: " <> question) }
}
