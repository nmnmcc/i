// SPDX-License-Identifier: GPL-3.0-or-later

(
	(#Choose, #Compute, #Raw, #Return, #Set, #Slot, #Use, Step, hand, read) = compiler/emit/code,
	(divide) = compiler/emit/heads,
	std/testing,
)

(
	the_simple_case_is_the_head,
	the_simple_case_can_come_second,
	what_both_need_is_in_both,
	a_case_that_calls_is_no_head,
	a_head_takes_no_value,
	a_function_without_cases_has_no_head,
)

end : Step = #Return(value = "i_unit", kind = "value")

calls : Step = #Set(target = #Slot(index = 1), code = arrays.of("f()"), report = "", from = "f")

looks : Step = #Compute(target = #Raw(index = 2, kind = "bool"), code = arrays.of("i_is_small(", read(#Slot(index = 0)), ")"), test = "", report = "")

choice = (yes : Array[Step], no : Array[Step]) -> Step { #Choose(test = arrays.of("t2"), yes = yes, no = #Some(no)) }

head = (test : Array[String]) -> Step { #Choose(test = test, yes = arrays.of(end), no = #None()) }

the_simple_case_is_the_head = () {
	other = arrays.of(calls, end)
	testing.equal(divide(arrays.of(choice(arrays.of(end), other))), #Some((arrays.of(head(arrays.of("t2"))), other)))
}

the_simple_case_can_come_second = () {
	other = arrays.of(calls, end)
	testing.equal(divide(arrays.of(choice(other, arrays.of(end)))), #Some((arrays.of(head(arrays.of("!(", "t2", ")"))), other)))
}

what_both_need_is_in_both = () {
	other = arrays.of(calls, end)
	expected = (arrays.of(looks, head(arrays.of("t2"))), arrays.append(arrays.of(looks), other))
	testing.equal(divide(arrays.of(looks, choice(arrays.of(end), other))), #Some(expected))
}

a_case_that_calls_is_no_head = () {
	both = arrays.of(calls, end)
	testing.equal(divide(arrays.of(choice(both, both))), #None())
}

a_head_takes_no_value = () {
	moved = hand(#Slot(index = 0)) |> (text : String) { text } & (u) { #Use(..u, mode = "move") }
	takes : Step = #Compute(target = #Raw(index = 2, kind = "bool"), code = arrays.of("i_use_bool(", moved, ")"), test = "", report = "")
	testing.equal(divide(arrays.of(takes, choice(arrays.of(end), arrays.of(calls, end)))), #None())
}

a_function_without_cases_has_no_head = () { testing.equal(divide(arrays.of(calls, end)), #None()) }
