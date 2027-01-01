// SPDX-License-Identifier: GPL-3.0-or-later

// What is wrong with a program. A step that finds a violation of a rule raises a '#Fault', which ends the analysis of that
// part of the program. The service '#Faults' collects them, so that one error does not hide the others: 'attempt' runs a
// step, and goes on with something else if it fails. What has an error gets the type 'Never', whose values fit
// everywhere, so that it causes no further errors.
//
//     (type, found) = faults.run(() {
//         faults.attempt(() { check(expression) }, () { never })
//     })

(
	(#Place) = compiler/core,
)

(
	#Fault(..),
	#Faults,
	broken,
	identifier,
	fail,
	fail_here,
	give_up,
	run,
	collects,
	count,
	add,
	explain,
	report,
	attempt,
	tentatively,
)

// A #Fault is a violation of a rule of SPEC.md, whose number determines the identifier of the diagnostic. Without a place,
// a caller that knows it supplies it. Without a message, the fault is a consequence of one that is reported elsewhere.
#Fault = (rule = String, message = String, at = Option[#Place])

// #Faults collects faults.
#Faults = (
	// Whether a fault is kept here. Otherwise whoever tries the step answers the fault.
	collects = Bool,
	read     = () -> #Collected,
	write    = (#Collected) -> (),
)

// The faults, the last one first, and what 'explain' has said, by the rule and the place.
#Collected = (found = List[#Fault], notes = #Map[(String, #Place), String])

// broken is the name that stands for one whose definition has an error. No source can write it.
broken = "%error"

// identifier derives a diagnostic identifier from a numbered rule.
identifier = (rule : String) -> String {
	@if(rule == "", "i", "I" <> strings.concat(arrays.map(strings.split(rule, "."), (part) { strings.pad_start(part, 2, "0") })))
}

// fail raises the violation of a rule at a place.
fail = (rule : String, at : #Place, message : String) <- (_ : #Fail[#Fault]) -> Never {
	raise(#Fault(rule = rule, message = message, at = #Some(at)))
}

// fail_here raises the violation of a rule whose place the caller supplies.
fail_here = (rule : String, message : String) <- (_ : #Fail[#Fault]) -> Never {
	raise(#Fault(rule = rule, message = message, at = #None()))
}

// give_up ends the analysis of a part of a program because of a fault that is reported elsewhere.
give_up = (at : #Place) <- (_ : #Fail[#Fault]) -> Never { fail("", at, "") }

// run returns what 'body' returns, and the faults that it has collected in the order of the text. The checker can visit an
// expression again when it knows more, so the last fault of a rule at a place counts.
run = [A, N](body : () <- (..N, #Faults) -> A) -> (A, Array[#Fault]) {
	nothing = #Collected(found = #Nil(), notes = maps.empty())
	states.cell(nothing, (read : () -> #Collected, write : (#Collected) -> (), _) -> (A, Array[#Fault]) {
		result = body() <- (#Faults(collects = #True(), read = read, write = write))
		(result, in_order(lists.to_array(read().found)))
	})
}

in_order = (found : Array[#Fault]) -> Array[#Fault] {
	(_, last) = arrays.fold(found, (sets.empty(), #Nil()), ((seen : sets.#Set[(String, Option[#Place])], kept : List[#Fault]), fault) {
		key = (fault.rule, fault.at)
		@if(sets.contains(seen, key), (seen, kept), (sets.add(seen, key), #Cons(fault, kept)))
	})
	lists.to_array(last) |> arrays.reverse |> arrays.sort_by((fault) { options.map(fault.at, (at) { (at.file, at.line, at.column) }) })
}

// collects reports whether a fault is kept here. Otherwise the caller tries something else.
collects = () <- (faults : #Faults) -> Bool { faults.collects }

// count returns how many faults have been collected.
count = () <- (faults : #Faults) -> Int { lists.length(faults.read().found) }

// add keeps a fault that has a message, with what 'explain' has said about it.
add = (fault : #Fault) <- (faults : #Faults) -> () {
	collected = faults.read()
	note = fault.at |> options.flat_map((at) { maps.get(collected.notes, (fault.rule, at)) })
	message = fault.message <> { note |> (#Some(text)) { " " <> text } & (#None()) { "" } }
	kept = #Cons(#Fault(..fault, message = message), collected.found)
	@if(fault.message == "", (), faults.write(#Collected(..collected, found = kept)))
}

// explain says what the fault of a rule at a place means, if there is one. A step before the one that finds it knows.
explain = (rule : String, at : #Place, explanation : String) <- (faults : #Faults) -> () {
	collected = faults.read()
	faults.write(#Collected(..collected, notes = maps.insert(collected.notes, (rule, at), explanation)))
}

// report reports a fault that does not keep the analysis from going on.
report = (rule : String, at : #Place, message : String) <- (faults : #Faults, _ : #Fail[#Fault]) -> () {
	fault = #Fault(rule = rule, message = message, at = #Some(at))
	@if(faults.collects, add(fault), raise(fault))
}

// attempt runs a step. If it raises a fault, the fault is kept, and the result is that of 'otherwise'.
attempt = [A, N](step : () <- (..N, #Fail[#Fault]) -> A, otherwise : () <- (..N) -> A) <- (faults : #Faults, _ : #Fail[#Fault]) -> A {
	catch(step)
	|> (#Ok(value)) { value }
	 & (#Error(fault) ? faults.collects) {
		add(fault)
		otherwise()
	 }
	 & (#Error(fault)) { raise(fault) }
}

// tentatively runs a step whose faults the caller answers: nothing in it keeps one.
tentatively = [A, N](step : () <- (..N, #Faults) -> A) <- (faults : #Faults) -> A {
	step() <- (#Faults(..faults, collects = #False()))
}
