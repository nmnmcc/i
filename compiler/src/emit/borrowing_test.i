// SPDX-License-Identifier: GPL-3.0-or-later

(
	(borrow, parameters) = compiler/emit/borrowing,
	compiler/emit/code,
	(#Field, #Function, #Jump, #Return, #Set, #Slot, Piece, Step, Value, hand, lend, read) = compiler/emit/code,
	compiler/tables,
	std/testing,
)

(
	a_reader_borrows,
	a_result_needs_a_reference,
	a_caller_depends_on_what_it_calls,
	a_function_used_as_a_value_owns,
	a_jump_gives_a_new_value_away,
	a_jump_passes_on_what_is_borrowed,
	a_recursive_call_gives_a_new_value_away,
	a_c_function_that_reads_borrows,
	the_caller_releases_what_it_lends,
)

// function takes one argument, which is in the first slot. Its steps are those after the last uses have been found.
function = (id : String, steps : Array[Step], open : Bool = #False()) -> #Function {
	#Function(id = id, name = id, arguments = 1, slots = 4, steps = steps, open = open, closure = #False(), free = #False(), kinds = arrays.of("value"), result = "value")
}

slot = (i : Int) -> Value { #Slot(index = i) }

moved = (v : Value, to : Option[(String, Int)] = #None()) -> Piece { hand(v, to) |> (code : String) { code } & (u) { code.#Use(..u, mode = "move") } }

call = (to : String, target : Int, argument : (Option[(String, Int)]) -> Piece) -> Step {
	#Set(target = #Slot(index = target), code = arrays.of(to <> "(", argument(#Some((to, 0))), ")"), report = "", from = to)
}

jump = (to : String, argument : Piece) -> Step { #Jump(site = 0, id = to, self = "i_unit", values = arrays.of(argument, "0", "0", "0"), free = #False(), never = #False()) }

end = #Return(value = "i_unit", kind = "value")

borrowed = (functions : Array[#Function]) -> Array[String] {
	all = parameters(functions)
	arrays.choose(functions, (f) { @if(all.borrowed((f.id, 0)), #Some(f.id), #None()) })
}

reader = function("reader", arrays.of(#Set(target = #Slot(index = 1), code = arrays.of("i_has(", read(slot(0)), ")"), report = "", from = ""), end))

keeper = function("keeper", arrays.of(#Return(value = moved(slot(0)), kind = "value")))

a_reader_borrows = () { testing.equal(borrowed(arrays.of(reader)), arrays.of("reader")) }

a_result_needs_a_reference = () { testing.equal(borrowed(arrays.of(keeper)), arrays.of()) }

a_caller_depends_on_what_it_calls = () {
	first = function("first", arrays.of(call("reader", 1, (to) { moved(slot(0), to) }), end))
	second = function("second", arrays.of(call("keeper", 1, (to) { moved(slot(0), to) }), end))
	unknown = function("unknown", arrays.of(call("elsewhere", 1, (to) { moved(slot(0), to) }), end))
	testing.equal(borrowed(arrays.of(first, second, unknown, reader, keeper)), arrays.of("first", "reader"))
}

a_function_used_as_a_value_owns = () { testing.equal(borrowed(arrays.of(function("open", arrays.of(end), open = #True()))), arrays.of()) }

a_jump_gives_a_new_value_away = () {
	f = function("f", arrays.of(call("make", 1, (_) { "" }), jump("reader", moved(slot(1)))))
	testing.equal(borrowed(arrays.of(f, reader)), arrays.of("f"))
}

a_jump_passes_on_what_is_borrowed = () {
	f = function("f", arrays.of(jump("f", moved(#Field(of = #Slot(index = 0), index = 1)))))
	testing.equal(borrowed(arrays.of(f)), arrays.of("f"))
}

a_recursive_call_gives_a_new_value_away = () {
	make = #Set(target = #Slot(index = 1), code = arrays.of("make()"), report = "", from = "make")
	f = function("f", arrays.of(make, call("f", 2, (to) { moved(slot(1), to) }), end))
	g = function("g", arrays.of(make, call("reader", 2, (to) { moved(slot(1), to) }), end))
	testing.equal(borrowed(arrays.of(f, g, reader)), arrays.of("g", "reader"))
}

a_c_function_that_reads_borrows = () {
	lent = lend(slot(0)) |> (text : String) { text } & (u) { code.#Use(..u, mode = "move") }
	measure = function("measure", arrays.of(call("i_n_array_length", 1, (_) { lent }), end))
	push = function("push", arrays.of(call("i_p_array_push", 1, (to) { moved(slot(0), to) }), end))
	testing.equal(borrowed(arrays.of(measure, push)), arrays.of("measure"))
}

the_caller_releases_what_it_lends = () {
	make = #Set(target = #Slot(index = 1), code = arrays.of("make()"), report = "", from = "make")
	part = (to : Option[(String, Int)]) -> Piece { hand(#Field(of = #Slot(index = 0), index = 3), to) }
	f = function("f", arrays.of(make, call("reader", 2, (to) { moved(slot(1), to) }), call("reader", 3, part), end))
	functions = arrays.of(f, reader)
	lines = tables.cell[List[String]](#Nil())
	_ = code.write(borrow(f, parameters(functions)), arrays.of(), 4, #False(), "value", code.#Results(kind = (_) { "value" }), (s) { lines.put(#Cons(s, lines.get())) })
	testing.equal(
		strings.concat(lists.to_array(lists.reverse(lines.get()))),
		"v[1]=make();\nif(!v[1])goto failed;\nv[2]=reader(v[1]);\nif(!v[2])goto failed;\ni_release(&v[1]);\nv[3]=reader(I_FIELD(a0,3));\nif(!v[3])goto failed;\n{I result=i_unit;\ni_release(&v[3]);\ni_release(&v[2]);\ni_drop_services(s);return result;}\n",
	)
}
