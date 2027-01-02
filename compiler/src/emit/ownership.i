// SPDX-License-Identifier: GPL-3.0-or-later

// Decide which references a function takes. Values cannot change, so a value that stays in its place can be looked at
// there, and the last use of a slot can have its reference.

(
	(#Assign, #Borrowed, #Boxed, #Choose, #Field, #Label, #Leave, #Look, #Part, #Set, #Take, #Temporary, #Test, #Use, #Variable, Step, Value, change, owner, pieces, root) = compiler/emit/code,
	(flags) = compiler/emit/slots,
	(cell) = compiler/tables,
)

(
	settle,
)

// settle finds the last use of each slot, which takes its reference, and removes the parts that nobody looks at. It walks
// back from the end. A test can go on with the next branch, which needs the arguments.
settle = (steps : Array[Step], arguments : Int, slots : Int) -> Array[Step] {
	live = flags(slots)
	parts = flags(slots)
	note = (v : Value) -> () {
		v
		|> (slot : #Temporary | #Variable) { live.set(slot.index) }
		 & (#Borrowed(index = i, of = of)) {
			parts.set(i)
			note(of)
		 }
		 & (#Field(of = of, ..)) { note(of) }
		 & (#Boxed(cell = cell)) { note(cell) }
		 & (_) { () }
	}
	settled = (s : Step) -> Step {
		code = pieces(s)
		uses = (i : Int) -> Int { arrays.count(code, (p) { p |> (u : #Use) { root(u.place) == #Some(i) } & (_) { #False() } }) }
		result = change(s, (u) {
			owner(u.place)
			|> (#Some(i) ? u.mode == "keep" && not(live.has(i)) && uses(i) == 1) { #Use(..u, mode = "move") }
			 & (_) { u }
		})
		arrays.each(pieces(result), (p) {
			p
			|> (#Use(place = place, mode = "move")) { options.each(owner(place), live.set) }
			 & (u : #Use) { note(u.place) }
			 & (_) { () }
		})
		result
	}
	all = (items : Array[Step]) -> Array[Step] { lists.to_array(arrays.fold_back(items, #Nil(), (rest, s) { one(s, rest) })) }
	one = (s : Step, rest : List[Step]) -> List[Step] {
		s
		|> (#Look(target = target)) {
			used = parts.has(target.index)
			parts.clear(target.index)
			@if(used, #Cons(settled(s), rest), rest)
		}
		 & (#Choose(test = test, yes = yes, no = no)) {
			first = cell[Array[Step]](arrays.of())
			second = cell[Option[Array[Step]]](#None())
			live.either(() { parts.either(() { first.put(all(yes)) }, () { () }) }, () { second.put(options.map(no, all)) })
			#Cons(settled(#Choose(test = test, yes = first.get(), no = second.get())), rest)
		 }
		 & (_) {
			s
			|> (x : #Set | #Assign | #Part) {
				x.target
				|> (slot : #Temporary | #Variable) { live.clear(slot.index) }
				 & (place) { note(place) }
			}
			 & (_ : #Test | #Take) { arrays.each(arrays.range(0, arguments), live.set) }
			 & (#Leave(before = before)) { note(before) }
			 & (_ : #Label) {
				live.reset()
				parts.reset()
			 }
			 & (_) { () }
			#Cons(settled(s), rest)
		 }
	}
	all(steps)
}
