// 'start' runs a function until it pauses. The rest of it is a value that can be resumed once.

// A generator: the body pauses with each number.
count = (from : Int, to : Int, yield : (Int) -> ()) {
	from > to |> (#True()) { () } & (#False()) {
		yield(from)
		count(from + 1, to, yield)
	}
}

print_all = (step : Step(Int, (), ())) -> () {
	step |> (#Done(_)) { () } & (#Wait(value, resume)) {
		print(show(value))
		print_all(resume(()))
	}
}

// A script: it waits for an answer before it continues.
greet = (ask : (String) -> String) {
	name = ask("Name?")
	place = ask("Where are you, " <> name <> "?")
	name <> " is in " <> place
}

answer = (step : Step(String, String, String), replies : List(String)) -> () {
	(step, replies)
	|> ((#Done(result), _)) { print(result) }
	& ((#Wait(question, resume), #Cons(reply, rest))) {
		print(question <> " " <> reply)
		answer(resume(reply), rest)
	}
	& ((#Wait(question, _), #Nil())) { print("No reply to: " <> question) }
}

main = () {
	print_all(start((yield : (Int) -> ()) { count(1, 3, yield) }))
	answer(start(greet), #Cons("Ada", #Cons("London", #Nil())))
	answer(start(greet), #Cons("Grace", #Nil()))
}
