// SPDX-License-Identifier: GPL-3.0-or-later

// A language for state machines. A line such as 'Closed open Open' says that 'open' leads from the state 'Closed' to the
// state 'Open'. '--- machine Door' defines a nominal type for each state, their union 'Door', and a function for each event,
// which takes only the states that have the event. So the type checker knows what a machine can do.

(
	machine,
)

#Transition = (from = #Word, event = #Word, to = #Word)
#Word = (text = String, line = Int, column = Int)

machine = (name : String, text : String) <- (compiler : #Compiler) -> #Syntax {
	(transitions, errors) = read(text)
	states = arrays.distinct(arrays.flat_map(transitions, (t : #Transition) { arrays.of(t.from.text, t.to.text) }))
	types = arrays.map(states, (state : String) -> #Syntax {
		word = first(transitions, state)
		compiler.parse("#" <> state <> " = ()", word.line, word.column)
	})
	members = arrays.map(states, (state : String) { "#" <> state }) |> strings.join(" | ")
	events = arrays.distinct(arrays.map(transitions, (t : #Transition) { t.event.text }))
	functions = arrays.map(events, (event : String) -> #Syntax {
		event_function(arrays.filter(transitions, (t : #Transition) { t.event.text == event }))
	})
	syntax.combined(arrays.concat(arrays.of(errors, types, arrays.of(compiler.parse(name <> " = " <> members, 0, 1)), functions)))
}

// '(#Closed()) { #Open() }', with a branch for each state that has the event.
event_function = (transitions : Array[#Transition]) <- (_ : #Compiler) -> #Syntax {
	event = arrays.at(transitions, 0).event
	branches = arrays.map(transitions, (t : #Transition) -> (Array[#Syntax], #Syntax) {
		(
			arrays.of(placed(syntax.constructed("#" <> t.from.text, arrays.of(), arrays.of()), t.from)),
			syntax.call(placed(syntax.var("#" <> t.to.text), t.to), arrays.of()),
		)
	})
	syntax.definitions(arrays.of((placed(syntax.var(event.text), event), syntax.function(branches))))
}

placed = (syntax : #Syntax, word : #Word) <- (compiler : #Compiler) -> #Syntax {
	compiler.at(syntax, word.line, word.column)
}

// Where a state is mentioned first.
first = (transitions : Array[#Transition], state : String) -> #Word {
	words = arrays.flat_map(transitions, (t : #Transition) { arrays.of(t.from, t.to) })
	arrays.at(arrays.filter(words, (word : #Word) { word.text == state }), 0)
}

// The transitions, and an error for each line that is none.
read = (text : String) <- (_ : #Compiler) -> (Array[#Transition], Array[#Syntax]) {
	lines = arrays.map_indexed(strings.lines(text), (index : Int, line : String) -> Array[#Word] {
		arrays.map(regex.find_all(line, "\\S+"), (found : regex.#Match) {
			#Word(text = found.text, line = index + 1, column = found.index + 1)
		})
	})
	|> arrays.filter((words : Array[#Word]) { not(arrays.is_empty(words)) })
	transitions = arrays.choose(lines, (words : Array[#Word]) -> Option[#Transition] {
		@if(
			arrays.length(words) == 3,
			#Some(#Transition(from = arrays.at(words, 0), event = arrays.at(words, 1), to = arrays.at(words, 2))),
			#None(),
		)
	})
	errors = arrays.filter(lines, (words : Array[#Word]) { arrays.length(words) != 3 })
		|> arrays.map((words : Array[#Word]) -> #Syntax {
			message = "A transition is a state, an event, and the next state, such as 'Closed open Open'."
			placed(syntax.error(message), arrays.at(words, 0))
		})
	(transitions, errors)
}
