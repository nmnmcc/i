// SPDX-License-Identifier: GPL-3.0-or-later

// A script that pauses with each question until it has the answer.

(
	greet,
	answer,
)

// greet asks for a name, then where the person of that name is, and returns a sentence that says it. 'ask' returns the
// answer to a question.
greet = (ask : (String) -> String) -> String {
	name = ask("Name?")
	place = ask("Where are you, " <> name <> "?")
	name <> " is in " <> place
}

// answer answers each question of a script with the next reply, and prints the questions, the replies, and the result
// of the script. It stops with a message where the replies run out.
answer : (Step[String, String, String], List[String]) <- (#Console) -> () =
	  (#Done(result), _) { print(result) }
	& (#Wait(question, resume), #Cons(reply, rest)) {
		print(question <> " " <> reply)
		answer(resume(reply), rest)
	}
	& (#Wait(question, _), #Nil()) { print("No reply to: " <> question) }
