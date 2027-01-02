// SPDX-License-Identifier: GPL-3.0-or-later

// Open the records that a function needs only for their parts. If nothing else has such a record, its parts move to slots
// of their own, and one that only the record had can change in place. Otherwise each part gets another reference. In
// `#Node(keys = arrays.set(node.keys, i, key), values = arrays.set(node.values, i, value))` neither array is copied then.

(
	compiler/emit/borrowing,
	(#Arm, #Arms, #Assign, #Borrowed, #Choose, #Field, #Function, #Jump, #Leave, #Lent, #Make, #Open, #Return, #Set, #Slot, #Take, #Test, #Use, Place, Step, Value, owner, pieces, relocate, root) = compiler/emit/code,
	(flags) = compiler/emit/slots,
	(cell, table) = compiler/tables,
)

(
	open,
)

// What the steps after a point use: slots at all, and slots as a whole.
#State = (live = Array[Int], whole = Array[Int])

// part finds the slot and the field that a place belongs to, if it is a part of what is in a slot.
part = (v : Value) -> Option[(Int, Int)] {
	v
	|> (#Field(of = #Slot(index = s), index = k)) { #Some((s, k)) }
	 & (#Field(of = of, ..)) { part(of) }
	 & (#Borrowed(of = of, ..)) { part(of) }
	 & (#Lent(of = of, ..)) { part(of) }
	 & (_) { #None() }
}

// direct means that a place is a field of a slot itself, and not a part of such a field.
direct = (v : Value) -> Bool { v |> (#Field(of = #Slot(index = _), ..)) { #True() } & (#Borrowed(of = of, ..)) { direct(of) } & (_) { #False() } }

// mark puts an empty #Open where a record can be opened: before the first step from which on only parts of it are used, if
// that list of steps gives one of these away. It walks back from the end of the function.
mark = (f : #Function, all : borrowing.#Parameters) -> Option[Array[Step]] {
	found = cell[Bool](#False())
	live = flags(f.slots)
	whole = flags(f.slots)
	// Slots that are still used where the current list of steps ends, or where one of its tests goes on.
	outside = flags(f.slots)
	missing = flags(f.slots)
	missed = table[String, #State]()
	now = () -> #State { #State(live = live.read(), whole = whole.read()) }
	back = (s : #State) {
		live.put(s.live)
		whole.put(s.whole)
	}
	join = (s : #State) {
		live.join(s.live)
		whole.join(s.whole)
	}
	note = (v : Value) -> () {
		part(v)
		|> (#Some((s, _))) { live.set(s) }
		 & (#None()) {
			options.each(root(v), (s) {
				live.set(s)
				whole.set(s)
			})
		 }
	}
	kill = (i : Int) {
		live.clear(i)
		whole.clear(i)
	}
	lent = (u : #Use) -> Bool { u.to |> (#Some(p)) { all.borrowed(p) } & (#None()) { #False() } }
	gives = (u : #Use) -> Bool { u.kind == "value" && not(lent(u)) && options.is_some(owner(u.place)) && { u.mode == "give" || u.mode == "move" || { u.mode == "keep" && direct(u.place) } } }
	mine = (i : Int) -> Bool { i >= f.arguments || not(all.borrowed((f.id, i))) }
	nested = (steps : Array[Step], after : #State) -> Array[Step] {
		before = outside.read()
		back(after)
		outside.put(after.live)
		result = list(steps)
		outside.put(before)
		result
	}
	list = (steps : Array[Step]) -> Array[Step] {
		given = flags(f.slots)
		places = table[Int, Int]()
		visited = arrays.fold_back(arrays.indexed(steps), #Nil(), (rest : List[Step], (at, s)) {
			inner = one(s)
			arrays.each(pieces(s), (p) {
				p
				|> (u : #Use ? gives(u)) { options.each(part(u.place), ((i, _)) { given.set(i) }) }
				 & (_) { () }
			})
			arrays.each(given.all(), (i) {
				can = live.has(i) && mine(i) && not(whole.has(i) || outside.has(i) || missing.has(i))
				@if(can, places.put(i, at), given.clear(i))
			})
			#Cons(inner, rest)
		})
		marks = maps.to_array(places.read())
		@if(arrays.is_empty(marks), lists.to_array(visited), {
			found.put(#True())
			arrays.flat_map(arrays.indexed(lists.to_array(visited)), ((at, s)) {
				here = arrays.choose(marks, ((i, place)) -> Option[Step] { @if(place == at, #Some(#Open(index = i, parts = arrays.of(), again = #None())), #None()) })
				// What this list opens, the lists in it cannot open again.
				earlier = arrays.choose(marks, ((i, place)) { @if(place <= at, #Some(i), #None()) })
				arrays.append(here, arrays.of(without(s, earlier)))
			})
		})
	}
	one = (s : Step) -> Step {
		s
		|> (#Choose(test = test, yes = yes, no = no)) {
			after = now()
			first = nested(yes, after)
			other = now()
			second = options.map(no, (items) { nested(items, after) })
			@if(options.is_none(no), back(after), ())
			join(other)
			noted(#Choose(test = test, yes = first, no = second))
		}
		 & (x : #Arms) {
			after = now()
			before = missing.read()
			visited = arrays.fold_back(arrays.indexed(x.arms), #Nil(), (later : List[#Arm], (i, arm)) {
				@if(i == arrays.length(x.arms) - 1, (), missed.put(arm.miss, now()))
				missing.reset()
				#Cons(#Arm(steps = nested(arm.steps, after), miss = arm.miss), later)
			})
			missing.put(before)
			#Arms(..x, arms = lists.to_array(visited))
		 }
		 & (_) {
			s
			|> (x : #Set | #Make | #Assign) { x.target |> (#Slot(index = i)) { kill(i) } & (place : Place) { note(place) } & (_) { () } }
			 & (#Take(first = first, count = count, miss = miss, ..)) {
				arrays.each(arrays.range(first, first + count), kill)
				miss_at(miss)
			 }
			 & (#Test(miss = miss, ..)) { miss_at(miss) }
			 & (#Open(index = i, parts = parts, ..)) {
				arrays.each(parts, ((_, slot)) { kill(slot) })
				note(#Slot(index = i))
			 }
			 & (_ : #Return | #Jump) {
				live.reset()
				whole.reset()
				outside.reset()
			 }
			 & (#Leave(before = before)) { note(before) }
			 & (_) { () }
			noted(s)
		 }
	}
	miss_at = (label : String) {
		options.each(missed.find(label), (s) {
			join(s)
			missing.join(s.live)
		})
	}
	noted = (s : Step) -> Step {
		arrays.each(pieces(s), (p) { p |> (u : #Use) { note(u.place) } & (_) { () } })
		s
	}
	result = list(f.steps)
	@if(found.get(), #Some(result), #None())
}

// lists changes the lists of steps in a step.
lists_of = (s : Step, by : (Array[Step]) -> Array[Step]) -> Step {
	s
	|> (#Choose(test = test, yes = yes, no = no)) { #Choose(test = test, yes = by(yes), no = options.map(no, by)) }
	 & (x : #Arms) { #Arms(..x, arms = arrays.map(x.arms, (arm) { #Arm(steps = by(arm.steps), miss = arm.miss) })) }
	 & (x) { x }
}

without = (s : Step, slots : Array[Int]) -> Step {
	opened = (x : Step) -> Bool { x |> (#Open(index = i, parts = parts, ..)) { arrays.is_empty(parts) && arrays.contains(slots, i) } & (_) { #False() } }
	clean = (steps : Array[Step]) -> Array[Step] {
		arrays.choose(steps, (x) { @if(opened(x), #None(), #Some(without(x, slots))) })
	}
	@if(arrays.is_empty(slots), s, lists_of(s, clean))
}

// renew lets the first record with enough fields on each path take the memory of the one in a slot, and returns how many
// fields it has, if there is any. The slot is empty once its memory is taken, and the new record takes other memory then.
renew = (steps : Array[Step], index : Int, least : Int) -> (Array[Step], Option[Int]) {
	count = cell[Option[Int]](#None())
	// walk also answers whether a path through the steps takes the memory.
	walk = (items : Array[Step]) -> (Array[Step], Bool) {
		arrays.find_index(items, (s) { s |> (_ : #Make | #Choose | #Arms) { #True() } & (_) { #False() } })
		|> (#None()) { (items, #False()) }
		 & (#Some(at)) {
			taken = cell[Bool](#False())
			s = arrays.at(items, at)
				|> (x : #Make ? options.is_none(x.again) && x.count >= least && options.default_value(count.get(), x.count) == x.count) -> Step {
					taken.put(#True())
					count.put(#Some(x.count))
					#Make(..x, again = #Some(#Use(place = #Slot(index = index), mode = "move", to = #None(), kind = "value", packed = #False())))
				}
				 & (x) {
					lists_of(x, (inner) {
						(found, any) = walk(inner)
						taken.put(any || taken.get())
						found
					})
				 }
			rest = arrays.skip(items, at + 1)
			(after, later) = @if(taken.get(), (rest, #True()), walk(rest))
			(arrays.concat(arrays.of(arrays.take(items, at), arrays.of(s), after)), later)
		 }
	}
	(result, _) = walk(steps)
	(result, count.get())
}

// fill gives each part that is used after an empty #Open a slot, and uses it from there on. Settling the steps again finds
// the last use of each slot.
fill = (steps : Array[Step], next : () -> Int) -> Array[Step] {
	arrays.find_index(steps, (s) { s |> (#Open(parts = parts, ..)) { arrays.is_empty(parts) } & (_) { #False() } })
	|> (#None()) { arrays.map(steps, (s) { lists_of(s, (items) { fill(items, next) }) }) }
	 & (#Some(at)) {
		index = arrays.at(steps, at) |> (#Open(index = i, ..)) { i } & (_) { 0 }
		slots = table[Int, Int]()
		slot = (k : Int) -> Int {
			slots.find(k)
			|> (#Some(i)) { i }
			 & (#None()) {
				i = next()
				slots.put(k, i)
				i
			 }
		}
		rest = relocate(arrays.skip(steps, at + 1), (v) { v |> (#Field(of = #Slot(index = i), index = k) ? i == index) { #Some(slot(k)) } & (_) { #None() } })
		parts = maps.to_array(slots.read())
		least = arrays.fold(parts, 0, (n, (k, _)) { math.max(n, k + 1) })
		(later, again) = renew(rest, index, least)
		opened = arrays.of[Step](#Open(index = index, parts = parts, again = again))
		before = arrays.map(arrays.take(steps, at), (s) { lists_of(s, (items) { fill(items, next) }) })
		arrays.concat(arrays.of(before, opened, fill(later, next)))
	 }
}

// open returns a function that opens its records. A part can be a record itself, which the next turn opens.
open = (f : #Function, all : borrowing.#Parameters, settle : (Array[Step], Int) -> Array[Step]) -> #Function {
	mark(f, all)
	|> (#None()) { f }
	 & (#Some(steps)) {
		slots = cell(f.slots)
		filled = fill(steps, () {
			i = slots.get()
			slots.put(i + 1)
			i
		})
		open(#Function(..f, steps = settle(filled, slots.get()), slots = slots.get()), all, settle)
	 }
}
