// SPDX-License-Identifier: GPL-3.0-or-later

// Decide which references a function takes. Values cannot change, so a value that stays in its place can be looked at
// there, and the last use of a slot can have its reference.

(
	(#Arm, #Arms, #Assign, #Borrowed, #Boxed, #Choose, #Field, #Jump, #Leave, #Look, #Part, #Return, #Set, #Take, #Temporary, #Test, #Use, #Variable, Step, Value, change, owner, pieces, root) = compiler/emit/code,
	(flags) = compiler/emit/slots,
	(table) = compiler/tables,
)

(
	settle,
)

// A #State is what the steps after a point still need: the slots, and the borrowed parts.
#State = (live = Array[Int], parts = Array[Int])

// settle finds the last use of each slot, which takes its reference, and removes the parts that nobody looks at. It walks
// back from the end of the function.
settle = (steps : Array[Step], slots : Int) -> Array[Step] {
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
	// What is live where a test goes on if it fails.
	missed = table[String, #State]()
	note = (v : Value) -> () {
		v
		|> (slot : #Temporary | #Variable) { live.set(slot.index) }
		 & (#Borrowed(index = i, of = of)) {
			parts.set(i)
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
			after = now()
			first = all(yes)
			other = now()
			back(after)
			second = options.map(no, all)
			join(other)
			#Cons(settled(#Choose(test = test, yes = first, no = second)), rest)
		 }
		 & (#Arms(arms = arms, first = first, done = done)) {
			after = now()
			settled_arms = arrays.fold_back(arrays.indexed(arms), #Nil(), (later : List[#Arm], (i, arm)) {
				@if(i == arrays.length(arms) - 1, (), missed.put(arm.miss, now()))
				back(after)
				#Cons(#Arm(steps = all(arm.steps), miss = arm.miss), later)
			})
			#Cons(#Arms(arms = lists.to_array(settled_arms), first = first, done = done), rest)
		 }
		 & (_) {
			s
			|> (x : #Set | #Assign | #Part) {
				x.target
				|> (slot : #Temporary | #Variable) { live.clear(slot.index) }
				 & (place) { note(place) }
			}
			 & (x : #Test | #Take) { options.each(missed.find(x.miss), join) }
			 & (_ : #Return | #Jump) { back(none) }
			 & (#Leave(before = before)) { note(before) }
			 & (_) { () }
			#Cons(settled(s), rest)
		 }
	}
	all(steps)
}
