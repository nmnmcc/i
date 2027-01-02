// SPDX-License-Identifier: GPL-3.0-or-later

// Decide which references a function takes. Values cannot change, so a value that stays in its place can be looked at
// there, and the last use of a slot can have its reference.

(
	(#Arm, #Arms, #Assign, #Borrowed, #Boxed, #Choose, #Field, #Jump, #Leave, #Lend, #Lent, #Look, #Make, #Open, #Raw, #Return, #Set, #Slot, #Take, #Test, #Use, Step, Value, change, give, owner, pieces, reads, relocate, root) = compiler/emit/code,
	(flags) = compiler/emit/slots,
	(table) = compiler/tables,
)

(
	settle,
)

// A #State is what the steps after a point still need: the slots, and the borrowed parts.
#State = (live = Array[Int], parts = Array[Int])

// settle finds the last use of each slot, which takes its reference, and removes the parts that nobody looks at.
settle = (steps : Array[Step], slots : Int) -> Array[Step] {
	(settled, held) = walk(steps, slots)
	@if(arrays.is_empty(held), settled, settle(hold(steps, held), slots))
}

// hold takes a reference to each of these lent values, in the slot with the same index.
hold = (steps : Array[Step], held : Array[Int]) -> Array[Step] {
	again = (items : Array[Step]) -> Array[Step] {
		arrays.flat_map(items, (s) {
			s
			|> (#Lend(target = target, ..) ? arrays.contains(held, target.index)) {
				arrays.of[Step](s, #Assign(target = #Slot(index = target.index), value = give(target)))
			}
			 & (#Choose(test = test, yes = yes, no = no)) { arrays.of[Step](#Choose(test = test, yes = again(yes), no = options.map(no, again))) }
			 & (x : #Arms) { arrays.of[Step](#Arms(..x, arms = arrays.map(x.arms, (arm) { #Arm(..arm, steps = again(arm.steps)) }))) }
			 & (_) { arrays.of(s) }
		})
	}
	again(relocate(steps, (v) { v |> (#Lent(index = i, ..) ? arrays.contains(held, i)) { #Some(i) } & (_) { #None() } }))
}

// path names the slot that a place belongs to, and the fields on the way to it. What a C function has found is at no index.
// Only what belongs to a slot can change.
path = (v : Value) -> Array[Int] {
	further = (of : Value, index : Int) -> Array[Int] {
		before = path(of)
		@if(arrays.is_empty(before), before, arrays.append(before, arrays.of(index)))
	}
	v
	|> (#Slot(index = i)) { arrays.of(i) }
	 & (#Field(of = of, index = i)) { further(of, i) }
	 & (#Borrowed(of = of, ..)) { path(of) }
	 & (#Lent(of = of, ..)) { further(of, -1) }
	 & (_) { arrays.of() }
}

// walk goes back from the end of the function. It also finds the lent values that need a reference: those that are still used
// when the function gives away the value that has them. Without a reference, that value could not change in place.
walk = (steps : Array[Step], slots : Int) -> (Array[Step], Array[Int]) {
	live = flags(slots)
	parts = flags(slots)
	now = () -> #State { #State(live = live.read(), parts = parts.read()) }
	back = (s : #State) {
		live.put(s.live)
		parts.put(s.parts)
	}
	join = (s : #State) {
		live.join(s.live)
		parts.join(s.parts)
	}
	none = now()
	held = flags(slots)
	// The path to what has a lent value.
	lent = table[Int, Array[Int]]()
	// What is live where a test goes on if it fails.
	missed = table[String, #State]()
	note = (v : Value) -> () {
		v
		|> (#Slot(index = i)) { live.set(i) }
		 & (#Borrowed(index = i, of = of)) {
			parts.set(i)
			note(of)
		 }
		 & (#Lent(index = i, of = of)) {
			parts.set(i)
			lent.put(i, path(of))
			note(of)
		 }
		 & (#Field(of = of, ..)) { note(of) }
		 & (#Boxed(cell = place)) { note(place) }
		 & (_) { () }
	}
	settled = (s : Step) -> Step {
		code = pieces(s)
		uses = (i : Int) -> Int { arrays.count(code, (p) { p |> (u : #Use) { root(u.place) == #Some(i) } & (_) { #False() } }) }
		result = change(s, (u) {
			owner(u.place)
			|> (#Some(i) ? u.mode == "give" && not(live.has(i)) && uses(i) == 1) { #Use(..u, mode = "move") }
			 & (_) { u }
		})
		arrays.each(pieces(result), (p) {
			p
			|> (#Use(place = place, mode = "move", ..)) { options.each(owner(place), live.set) }
			 & (u : #Use) { note(u.place) }
			 & (_) { () }
		})
		arrays.each(code, (p) {
			p
			|> (u : #Use ? u.mode != "read" && u.kind == "value" && options.is_none(options.filter(u.to, reads))) {
				given = path(u.place)
				@if(arrays.is_empty(given), (), {
					arrays.each(parts.all(), (i) {
						inside = lent.find(i) |> (#Some(at)) { arrays.take(at, arrays.length(given)) == given } & (#None()) { #False() }
						@if(inside, held.set(i), ())
					})
				})
			}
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
		 & (#Lend(target = target, ..)) {
			parts.clear(target.index)
			#Cons(settled(s), rest)
		 }
		 & (#Open(index = i, parts = parts, again = again)) {
			used = arrays.filter(parts, ((_, slot)) { live.has(slot) })
			arrays.each(used, ((_, slot)) { live.clear(slot) })
			live.set(i)
			#Cons(#Open(index = i, parts = used, again = again), rest)
		 }
		 & (#Choose(test = test, yes = yes, no = no)) {
			after = now()
			first = all(yes)
			other = now()
			back(after)
			second = options.map(no, all)
			join(other)
			#Cons(settled(#Choose(test = test, yes = first, no = second)), rest)
		 }
		 & (x : #Arms) {
			after = now()
			settled_arms = arrays.fold_back(arrays.indexed(x.arms), #Nil(), (later : List[#Arm], (i, arm)) {
				@if(i == arrays.length(x.arms) - 1, (), missed.put(arm.miss, now()))
				back(after)
				#Cons(#Arm(steps = all(arm.steps), miss = arm.miss), later)
			})
			#Cons(#Arms(..x, arms = lists.to_array(settled_arms)), rest)
		 }
		 & (_) {
			s
			|> (x : #Set | #Make | #Assign) {
				x.target
				|> (#Slot(index = i)) { live.clear(i) }
				 & (_ : #Raw) { () }
				 & (place) { note(place) }
			}
			 & (x : #Test | #Take) { options.each(missed.find(x.miss), join) }
			 & (_ : #Return | #Jump) { back(none) }
			 & (#Leave(before = before)) { note(before) }
			 & (_) { () }
			#Cons(settled(s), rest)
		 }
	}
	result = all(steps)
	(result, held.all())
}
