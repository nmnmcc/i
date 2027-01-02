// SPDX-License-Identifier: GPL-3.0-or-later

(
	(parameters) = compiler/emit/borrowing,
	(#Field, #Function, #Make, #Open, #Return, #Set, #Slot, #Use, Piece, Step, Value, hand, pieces, visit) = compiler/emit/code,
	(open) = compiler/emit/opening,
	(settle) = compiler/emit/ownership,
	(cell) = compiler/tables,
	std/testing,
)

(
	a_part_that_is_given_away_opens_its_record,
	a_record_that_is_needed_whole_stays_closed,
	a_record_that_is_only_read_stays_closed,
	a_new_record_takes_the_memory_of_the_old_one,
	a_smaller_record_takes_other_memory,
)

// function takes a record in the first slot.
function = (steps : Array[Step]) -> #Function {
	#Function(id = "f", name = "f", arguments = 1, slots = 4, steps = settle(steps, 4), open = #False(), closure = #False(), free = #False(), kinds = arrays.of("value"), result = "value")
}

record = #Slot(index = 0)

field = (index : Int) -> Value { #Field(of = record, index = index) }

// A call of a C function, which owns its argument.
call = (target : Int, argument : Value) -> Step {
	#Set(target = #Slot(index = target), code = arrays.of("change(", hand(argument), ")"), report = "", from = "")
}

make = (count : Int) -> Step { #Make(target = #Slot(index = 3), shape = "s", count = count, again = #None()) }

return = (v : Value) -> Step { #Return(value = hand(v), kind = "value") }

// opened returns the slots that are opened with the parts that they give, and the slots whose memory a new record takes.
opened = (steps : Array[Step]) -> (Array[(Int, Array[Int], Option[Int])], Array[Int]) {
	f = function(steps)
	after = open(f, parameters(arrays.of(f), opening = #True()), settle)
	opens = cell(arrays.of[(Int, Array[Int], Option[Int])]())
	again = cell(arrays.of[Int]())
	visit(after.steps, (s) {
		s
		|> (#Open(index = i, parts = parts, again = count)) {
			opens.put(arrays.append(opens.get(), arrays.of((i, arrays.map(parts, ((k, _)) { k }), count))))
		}
		 & (_ : #Make) {
			arrays.each(pieces(s), (p : Piece) {
				p
				|> (#Use(place = #Slot(index = i), ..)) { again.put(arrays.append(again.get(), arrays.of(i))) }
				 & (_) { () }
			})
		 }
		 & (_) { () }
	})
	(opens.get(), again.get())
}

a_part_that_is_given_away_opens_its_record = () {
	steps = arrays.of(call(1, field(0)), call(2, field(1)), return(#Slot(index = 1)))
	testing.equal(opened(steps), (arrays.of((0, arrays.of(0, 1), #None())), arrays.of()))
}

a_record_that_is_needed_whole_stays_closed = () {
	steps = arrays.of(call(1, field(0)), return(record))
	testing.equal(opened(steps), (arrays.of(), arrays.of()))
}

a_record_that_is_only_read_stays_closed = () {
	length = (target : Int, index : Int) -> Step {
		#Set(target = #Slot(index = target), code = arrays.of("i_length(", #Use(place = #Field(of = record, index = index), mode = "read", to = #None(), kind = "value", packed = #False()), ")"), report = "", from = "")
	}
	steps = arrays.of(length(1, 0), length(2, 1), return(#Slot(index = 1)))
	testing.equal(opened(steps), (arrays.of(), arrays.of()))
}

a_new_record_takes_the_memory_of_the_old_one = () {
	steps = arrays.of(call(1, field(0)), call(2, field(1)), make(2), return(#Slot(index = 3)))
	testing.equal(opened(steps), (arrays.of((0, arrays.of(0, 1), #Some(2))), arrays.of(0)))
}

a_smaller_record_takes_other_memory = () {
	steps = arrays.of(call(1, field(0)), call(2, field(1)), make(1), return(#Slot(index = 3)))
	testing.equal(opened(steps), (arrays.of((0, arrays.of(0, 1), #None())), arrays.of()))
}
