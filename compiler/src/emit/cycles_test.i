// SPDX-License-Identifier: GPL-3.0-or-later

(
	(#Function, #Jump, #Return, #Set, #Slot, Step) = compiler/emit/code,
	(cycles) = compiler/emit/cycles,
	std/testing,
)

(
	a_function_that_calls_itself_repeats,
	a_chain_of_functions_does_not_repeat,
	functions_that_call_each_other_repeat,
	what_lies_between_two_groups_does_not_repeat,
	an_unknown_function_can_be_any_value,
)

function = (id : String, steps : Array[Step], open : Bool = #False()) -> #Function {
	#Function(id = id, name = id, arguments = 0, slots = 1, steps = steps, open = open, closure = #False(), free = #True(), kinds = arrays.of(), result = "value")
}

jump = (to : String) -> Step { #Jump(site = 0, id = to, self = "i_unit", values = arrays.repeat("0", 4), free = #True(), never = #False()) }

call = (to : String) -> Step { #Set(target = #Slot(index = 0), code = arrays.of(to <> "()"), report = "", from = to) }

end : Step = #Return(value = "0", kind = "value")

found = (functions : Array[#Function]) -> Array[String] {
	repeats = cycles(functions)
	arrays.map(arrays.filter(functions, (f) { repeats(f.id) }), (f) { f.id })
}

a_function_that_calls_itself_repeats = () {
	testing.equal(found(arrays.of(function("loop", arrays.of(jump("loop"))), function("tree", arrays.of(call("tree"), end)))), arrays.of("loop", "tree"))
}

a_chain_of_functions_does_not_repeat = () {
	testing.equal(found(arrays.of(function("first", arrays.of(jump("get"))), function("get", arrays.of(call("at"), end)), function("at", arrays.of(end)))), arrays.of())
}

functions_that_call_each_other_repeat = () {
	testing.equal(
		found(arrays.of(function("even", arrays.of(call("odd"), end)), function("odd", arrays.of(jump("next"))), function("next", arrays.of(jump("even"))))),
		arrays.of("even", "odd", "next"),
	)
}

what_lies_between_two_groups_does_not_repeat = () {
	testing.equal(
		found(arrays.of(
			function("before", arrays.of(call("between"), jump("before"))),
			function("between", arrays.of(jump("after"))),
			function("after", arrays.of(jump("after"))),
		)),
		arrays.of("before", "after"),
	)
}

an_unknown_function_can_be_any_value = () {
	testing.equal(
		found(arrays.of(
			function("apply", arrays.of(jump("?")), open = #True()),
			function("value", arrays.of(call("simple"), end), open = #True()),
			function("back", arrays.of(call("apply"), end), open = #True()),
			function("simple", arrays.of(end)),
		)),
		arrays.of("apply", "back"),
	)
}
