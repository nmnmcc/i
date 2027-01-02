// SPDX-License-Identifier: GPL-3.0-or-later

// Decide which parameters a function borrows. The caller of such a parameter keeps the value until the function returns,
// so a function that only reads a value changes no counts. A parameter needs a reference of its own if the function
// gives the whole value away, or hands a part of it to code that can change it in place.

(
	(#Argument, #Arm, #Arms, #Assign, #Borrowed, #Boxed, #Choose, #Drop, #Field, #Function, #Jump, #Lent, #Look, #Make, #Open, #Set, #Slot, #Use, Piece, Place, Step, Value, change, owner, pieces, reads, root, visit) = compiler/emit/code,
	(cell, table) = compiler/tables,
)

(
	#Parameters(..),
	parameters,
	borrow,
)

// A parameter is named by the entry of its function and its position.
Parameter = (String, Int)

// #Parameters answers whether a parameter is borrowed.
#Parameters = (borrowed = (Parameter) -> Bool)

// parameters starts with what needs a reference in any case, and follows what depends on it. In `f(x) { g(x) }`, 'x'
// needs a reference if the parameter of 'g' does. A jump leaves nobody behind to keep a value, so what it passes on is
// either borrowed already or needs a reference. A function that calls itself with a new value gives it away as well.
// Otherwise the values of all levels would exist at the same time. With 'opening', a function also needs a reference to a
// record if it gives away a part of it and then uses another part, because it can open the record then.
parameters = (functions : Array[#Function], opening : Bool = #False()) -> #Parameters {
	known = table[String, ()]()
	arrays.each(functions, (f) { @if(f.open, (), known.put(f.id, ())) })
	owned = table[Parameter, ()]()
	then = table[Parameter, List[Parameter]]()
	own = (p : Parameter) -> () {
		@if(owned.has(p), (), {
			owned.put(p, ())
			options.each(then.find(p), (items) { arrays.each(lists.to_array(items), own) })
		})
	}
	follow = (from : Parameter, to : Parameter) { @if(reads(from), (), @if(owned.has(from) || not(known.has(from.0)), own(to), then.put(from, #Cons(to, options.default_value(then.find(from), #Nil()))))) }
	arrays.each(functions, (f) {
		parameter = (slot : Option[Int]) -> Option[Parameter] { options.map(options.filter(slot, (i) { i < f.arguments }), (i) { (f.id, i) }) }
		kept = (u : #Use, to : Parameter) { parameter(root(u.place)) |> (#Some(p)) { follow(p, to) } & (#None()) { own(to) } }
		taken = (u : #Use) -> Bool { u.mode == "move" || { opening && u.mode == "give" && { u.place |> (_ : #Slot) { #False() } & (_) { #True() } } } }
		given = (u : #Use) { @if(taken(u) && u.kind == "value", options.each(parameter(owner(u.place)), (p) { u.to |> (#Some(to)) { follow(to, p) } & (#None()) { own(p) } }), ()) }
		visit(f.steps, (s) {
			s
			|> (x : #Set | #Make | #Assign) { x.target |> (#Slot(index = i)) { options.each(parameter(#Some(i)), own) } & (_) { () } }
			 & (#Open(index = i, ..)) { options.each(parameter(#Some(i)), own) }
			 & (_) { () }
			s
			|> (#Jump(id = id, values = values, self = self, ..)) {
				arrays.each_indexed(values, (i, v) {
					v
					|> (u : #Use) {
						given(#Use(..u, to = #Some((id, i))))
						kept(u, (id, i))
					}
					 & (_) { () }
				})
				self |> (u : #Use) { given(u) } & (_) { () }
			}
			 & (_) {
				arrays.each(pieces(s), (p) {
					p
					|> (u : #Use) {
						given(u)
						options.each(u.to, (to) { @if(to.0 == f.id && u.mode == "move", kept(u, to), ()) })
					}
					 & (_) { () }
				})
			 }
		})
	})
	#Parameters(borrowed = (p) { reads(p) || { known.has(p.0) && not(owned.has(p)) } })
}

// borrow changes the steps of a function to match what it and the functions that it calls borrow.
borrow = (f : #Function, all : #Parameters) -> Array[Step] {
	mine = (slot : Option[Int]) -> Bool { slot |> (#Some(i)) { i < f.arguments && all.borrowed((f.id, i)) } & (#None()) { #False() } }
	// A place that is read where it is. The local name of a part can be gone, if only its last use needed it.
	at = (v : Value, whole : Bool) -> Value {
		v
		|> (#Slot(index = i) ? mine(#Some(i))) { #Argument(index = i) }
		 & (#Field(of = of, index = i)) { #Field(of = at(of, whole), index = i) }
		 & (#Boxed(cell = place)) { at(place, whole) |> (_ : String) { v } & (inner) { #Boxed(cell = inner) } }
		 & (#Borrowed(of = of, ..) ? whole) { at(of, whole) }
		 & (#Lent(index = i, of = of)) { #Lent(index = i, of = at(of, #False())) }
		 & (_) { v }
	}
	place = (p : Place, whole : Bool) -> Place { at(p, whole) |> (_ : String) { p } & (other) { other } }
	used = (u : #Use, to : Option[Parameter], drop : (Int) -> ()) -> Piece {
		moved = u.mode == "move"
		lent = to |> (#Some(p)) { all.borrowed(p) } & (#None()) { #False() }
		@if(lent, {
			@if(moved && not(mine(owner(u.place))), options.each(owner(u.place), drop), ())
			#Use(..u, place = place(u.place, moved), mode = "read")
		}, @if(moved && mine(owner(u.place)), #Use(..u, place = place(u.place, #True()), mode = "keep"), #Use(..u, place = place(u.place, #False()))))
	}
	rewrite = (steps : Array[Step]) -> Array[Step] {
		arrays.flat_map(steps, (s) {
			s
			|> (x : #Jump) {
				pass = (p : Piece, to : Option[Parameter]) -> Piece { p |> (code : String) { code } & (u : #Use) { used(u, to, (_) { () }) } }
				arrays.of[Step](#Jump(..x, self = pass(x.self, #None()), values = arrays.map_indexed(x.values, (i, v) { pass(v, #Some((x.id, i))) })))
			}
			 & (#Look(target = t)) {
				arrays.of[Step](#Look(target = #Borrowed(..t, of = place(t.of, #False()))))
			 }
			 & (x : #Arms) {
				arrays.of[Step](#Arms(..x, arms = arrays.map(x.arms, (arm) { #Arm(..arm, steps = rewrite(arm.steps)) })))
			 }
			 & (_) {
				drops = cell(arrays.of[Step]())
				changed = change(s, (u) { used(u, u.to, (i) { drops.put(arrays.append(drops.get(), arrays.of(#Drop(index = i)))) }) })
				inner = changed
					|> (#Choose(test = test, yes = yes, no = no)) -> Step { #Choose(test = test, yes = rewrite(yes), no = options.map(no, rewrite)) }
					 & (x) { x }
				arrays.append(arrays.of(inner), drops.get())
			 }
		})
	}
	rewrite(f.steps)
}
