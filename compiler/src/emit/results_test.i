// SPDX-License-Identifier: GPL-3.0-or-later

(
	(#Function, #Jump, #Return, Kind, Step) = compiler/emit/code,
	(results) = compiler/emit/results,
	std/testing,
)

(
	a_function_of_numbers_returns_one,
	a_tail_call_passes_on_a_counted_value,
	functions_that_call_each_other_return_numbers,
	a_call_that_never_returns_does_not_matter,
	an_unknown_function_returns_a_counted_value,
)

function = (id : String, result : Kind, end : Step) -> #Function {
	#Function(id = id, name = id, arguments = 0, slots = 0, steps = arrays.of(end), open = #False(), closure = #False(), free = #True(), kinds = arrays.of(), result = result)
}

jump = (to : String, never : Bool = #False()) -> Step { #Jump(site = 0, id = to, self = "i_unit", values = arrays.repeat("0", 4), free = #True(), never = never) }

number = function("number", "int", #Return(value = "n0", kind = "int"))

value = function("value", "value", #Return(value = "v[0]", kind = "value"))

found = (functions : Array[#Function]) -> Array[Kind] {
	all = results(functions)
	arrays.map(functions, (f) { all.kind(f.id) })
}

a_function_of_numbers_returns_one = () { testing.equal(found(arrays.of(number, value)), arrays.of("int", "value")) }

a_tail_call_passes_on_a_counted_value = () {
	first = function("first", "int", jump("second"))
	second = function("second", "int", jump("value"))
	testing.equal(found(arrays.of(first, second, value, number)), arrays.of("value", "value", "value", "int"))
}

functions_that_call_each_other_return_numbers = () {
	even = function("even", "bool", jump("odd"))
	odd = function("odd", "bool", jump("even"))
	testing.equal(found(arrays.of(even, odd)), arrays.of("bool", "bool"))
}

a_call_that_never_returns_does_not_matter = () {
	testing.equal(found(arrays.of(function("stop", "int", jump("value", never = #True())), value)), arrays.of("int", "value"))
}

an_unknown_function_returns_a_counted_value = () {
	testing.equal(found(arrays.of(function("call", "int", jump("?")))), arrays.of("value"))
}
