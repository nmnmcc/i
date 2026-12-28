// SPDX-License-Identifier: GPL-3.0-or-later

// A language for state machines. A line such as 'Closed open Open' says that 'open' leads from the state 'Closed' to
// the state 'Open'. '--- machine Door' defines a nominal type for each state, their union 'Door', and a function for
// each event, which takes only the states that have the event. So the type checker knows what a machine can do.

(
	machine,
)

#Transition = (from = #Word, event = #Word, to = #Word)

// #Word is a word of the region, and where it is.
#Word = (text = String, line = Int, column = Int)

// machine is the language of the region: it defines a type for each state of the machine 'name', their union, and a
// function for each event. 'text' holds one transition on each line, and a line that holds none is an error there.
machine = (name : String, text : String) <- (compiler : #Compiler) -> #Syntax {
	(transitions, errors) = parse(text)
	state_names = arrays.distinct(arrays.flat_map(transitions, (transition) {
		arrays.of(transition.from.text, transition.to.text)
	}))
	types = arrays.map(state_names, (state) -> #Syntax {
		word = first_mention(transitions, state)
		compiler.parse("#" <> state <> " = ()", word.line, word.column)
	})
	members = arrays.map(state_names, (state) { "#" <> state }) |> strings.join(" | ")
	events = arrays.distinct(arrays.map(transitions, (transition) { transition.event.text }))
	functions = arrays.map(events, (event) -> #Syntax {
		event_function(arrays.filter(transitions, (transition) { transition.event.text == event }))
	})
	union = compiler.parse(name <> " = " <> members, line = 0, column = 1)
	syntax.combined(arrays.concat(arrays.of(errors, types, arrays.of(union), functions)))
}

// event_function returns the function of one event, such as '(#Closed()) { #Open() }', with a branch for each
// transition.
event_function = (transitions : Array[#Transition]) <- (_ : #Compiler) -> #Syntax {
	event = arrays.at(transitions, 0).event
	branches = arrays.map(transitions, (transition) -> (Array[#Syntax], #Syntax) {
		state = syntax.constructed("#" <> transition.from.text, arrays.of(), arrays.of())
		next = syntax.var("#" <> transition.to.text)
		(arrays.of(placed(state, transition.from)), syntax.call(placed(next, transition.to), arrays.of()))
	})
	syntax.definitions(arrays.of((placed(syntax.var(event.text), event), syntax.function(branches))))
}

placed = (code : #Syntax, word : #Word) <- (compiler : #Compiler) -> #Syntax {
	compiler.at(code, word.line, word.column)
}

// first_mention returns the first word that names 'state'.
first_mention = (transitions : Array[#Transition], state : String) -> #Word {
	words = arrays.flat_map(transitions, (transition) { arrays.of(transition.from, transition.to) })
	arrays.find(words, (word) { word.text == state }) |> options.or_panic
}

// parse returns the transitions of the text, and an error for each line that is none.
parse = (text : String) <- (_ : #Compiler) -> (Array[#Transition], Array[#Syntax]) {
	lines = arrays.map_indexed(strings.lines(text), (index, line) -> Array[#Word] {
		arrays.map(regex.find_all(line, "\\S+"), (match) {
			#Word(text = match.text, line = index + 1, column = match.index + 1)
		})
	})
	|> arrays.filter((words) { not(arrays.is_empty(words)) })
	(complete, others) = arrays.partition(lines, (words) { arrays.length(words) == 3 })
	transitions = arrays.map(complete, (words) {
		#Transition(from = arrays.at(words, 0), event = arrays.at(words, 1), to = arrays.at(words, 2))
	})
	errors = arrays.map(others, (words) -> #Syntax {
		message = "A transition is a state, an event, and the next state, such as 'Closed open Open'."
		placed(syntax.error(message), arrays.at(words, 0))
	})
	(transitions, errors)
}
