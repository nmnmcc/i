// SPDX-License-Identifier: GPL-3.0-or-later

// Decide whether a finite value belongs to all the positive types and none of the
// negative types [4.3]. Separate the choice of alternatives from the search for
// rows, array elements and other values that meet the remaining constraints.

(
	(#Bindings) = compiler/bindings,
	(#Fault) = compiler/faults,
	(#Node, part) = compiler/syntax,
	(cell) = compiler/tables,
	(atom, combine, constructor, equal, expand, field, key, keys, named, structure, unknown) = compiler/types,
)

(
	Simple,
	witness,
)

// Simple compares atoms and function signatures without starting another search.
Simple = (#Node, #Node, Bool) <- (#Bindings, #Fail[#Fault]) -> Bool

Terms = List[#Node]
#Answer = (round = Int, active = Bool, found = Bool)
#Question = (inside = Terms, outside = Terms, answer = #State[#Answer])

#Solver = (
	simple    = Simple,
	questions = #State[List[#Question]],
	round     = #State[Int],
	cycle     = #State[Bool],
	changed   = #State[Bool],
)

includes = (terms : Terms, t : #Node) -> Bool { lists.exists(terms, (x) { equal(x, t) }) }

same = (a : Terms, b : Terms) -> Bool {
	lists.all(a, (t) { includes(b, t) }) && lists.all(b, (t) { includes(a, t) })
}

add = (terms : Terms, t : #Node) -> Terms { @if(includes(terms, t), terms, #Cons(t, terms)) }
distinct = (terms : Terms) -> Terms { lists.reverse(lists.fold(terms, #Nil(), add)) }

product = (t : #Node) <- (_ : #Bindings) -> Bool { t.form == "keys" || { t.form == "named" && constructor(t) } }

positions = (t : #Node) -> Int { arrays.count(t.parts, (x) { x.rest == "single" && x.label == "" }) }

extra = (set : #Node, label : Bool) -> #Node {
	@if(atom(set, "Data"), set, types.extra(set, label) |> (#Some(t)) { t } & (#None()) { named("Never") })
}

#Column = (inside = Terms, outside = Terms, optional = Bool)
#Item = (type = #Node, optional = Bool)
Row = Array[#Item]

// A value outside a negative row has a first key where it differs. Require all the
// earlier keys to match the row. The cases at successive keys are then disjoint.
escapes = (fields : Array[#Column], rows : List[Row]) <- (_ : #Solver, _ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	rows
	|> (#Nil()) { #True() }
	 & (#Cons(row, rest)) {
		at = (i : Int, before : Array[#Column]) -> Bool {
			@if(i == arrays.length(fields), #False(), {
				x = arrays.at(fields, i)
				item = arrays.at(row, i)
				outside = #Cons(item.type, x.outside)
				missing = x.optional && not(item.optional)
				different = { missing || possible(x.inside, outside) } && {
					next = #Column(..x, outside = outside, optional = missing)
					escapes(arrays.set(before, i, next), rest)
				}
				different || {
					optional = x.optional && item.optional
					{ optional || possible(#Cons(item.type, x.inside), x.outside) } && {
						next = #Column(..x, inside = add(x.inside, item.type), optional = optional)
						at(i + 1, arrays.set(before, i, next))
					}
				}
			})
		}
		at(0, fields)
	 }
}

row_at = (set : #Node, n : Int, labels : Array[String]) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Option[Row] {
	own = positions(set)
	@if(n < own || { n > own && atom(extra(set, #False()), "Never") }, #None(), {
		before = arrays.init(n, (i) {
			t = @if(i < own, options.or_panic(key(set, i)), extra(set, #False()))
			#Item(type = t, optional = #False())
		})
		after = arrays.map(labels, (label) {
			key(set, -1, label)
			|> (#None()) { #Item(type = extra(set, #True()), optional = #True()) }
			 & (#Some(t)) { #Item(type = t, optional = options.is_some(t.fallback)) }
		})
		#Some(arrays.append(before, after))
	})
}

has_row = (positive : Terms, negative : Terms, n : Int, labels : Array[String]) <- (_ : #Solver, _ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	at = (t : #Node) { row_at(t, n, labels) }
	columns = (rest : Terms, before : Array[#Column]) -> Bool {
		rest
		|> (#Nil()) {
			live = arrays.all(before, (x) { x.optional || possible(x.inside, #Nil()) })
			live && escapes(before, lists.reverse(lists.choose(negative, at)))
		}
		 & (#Cons(t, tail)) {
			at(t)
			|> (#None()) { #False() }
			 & (#Some(row)) {
				next = arrays.map_indexed(before, (i, x) {
					item = arrays.at(row, i)
					#Column(..x, inside = add(x.inside, item.type), optional = x.optional && item.optional)
				})
				columns(tail, next)
			 }
		 }
	}
	blank = #Column(inside = #Nil(), outside = #Nil(), optional = #True())
	columns(positive, arrays.repeat(blank, n + arrays.length(labels)))
}

// A further key can escape every negative row that fails to allow all its values.
allowing = (positive : Terms, negative : Terms, labels : Bool) <- (_ : #Solver, _ : #Bindings, _ : #Fail[#Fault]) -> (Bool, Terms) {
	types = lists.fold(positive, #Nil(), (before, t) { add(before, extra(t, labels)) })
	@if(not(possible(types, #Nil())), (#False(), negative), {
		rows = lists.fold(negative, #Nil(), (before, t) {
			@if(possible(types, #Cons(extra(t, labels), #Nil())), before, add(before, t))
		})
		(#True(), rows)
	})
}

data_fields = (first : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	data = named("Data")
	@if(first.binding == 0, keys(arrays.of(field(data, rest = "positions"), field(data, rest = "labels"))), {
		keys(arrays.map(structure(first).parts, (x) { field(data, x.label) }))
	})
}

sets_left = (first : #Node, yes : Terms, no : Terms) <- (_ : #Solver, _ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	row = (t : #Node) -> Bool { product(t) && t.binding == first.binding }
	rejected = lists.exists(yes, (t) { not(row(t) || atom(t, "Data") || unknown(t) || atom(t, "Any")) })
	@if(rejected, #False(), {
		collect = (items : Terms) -> Terms {
			lists.fold(items, #Nil(), (before, t) {
				t.form
				|> (_ ? atom(t, "Data")) { add(before, data_fields(first)) }
				 & (_ ? row(t)) { add(before, structure(t)) }
				 & (_) { before }
			})
		}
		positive = collect(yes)
		negative = collect(no)
		largest = (n : Int, t : #Node) {
			count = positions(t)
			@if(count > n, count, n)
		}
		least = lists.fold(positive, 0, largest)
		most = lists.fold(negative, least, largest)
		rows = lists.to_array(lists.append(lists.reverse(positive), lists.reverse(negative)))
		labels = arrays.distinct(arrays.flat_map(rows, (t) {
			arrays.choose(t.parts, (item) { @if(t.row || item.label == "", #None(), #Some(item.label)) })
		}))
		(_, remaining) = allowing(positive, negative, #True())
		test = (n : Int) -> Bool {
			@if(n > most, {
				(open, rest) = allowing(positive, remaining, #False())
				open && has_row(positive, rest, most, labels)
			}, has_row(positive, remaining, n, labels) || test(n + 1))
		}
		test(least)
	})
}

arrays_left = (yes : Terms, no : Terms) <- (_ : #Solver, _ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	element = (t : #Node) { @if(atom(t, "Data"), t, arrays.at(t.arguments, 0)) }
	array = (t : #Node) { atom(t, "Data") || atom(t, "Array") }
	lists.all(yes, (t) { array(t) || unknown(t) || atom(t, "Any") }) && {
		elements = lists.fold(yes, #Nil(), (before, t) { @if(array(t), add(before, element(t)), before) })
		// The array can have a separate element for every type it must avoid.
		lists.all(no, (t) { not(array(t)) || possible(elements, #Cons(element(t), #Nil())) })
	}
}

concrete = (t : #Node) -> Bool { not(unknown(t) || atom(t, "Any") || atom(t, "Data")) }

atomic = (yes : Terms, no : Terms) <- (s : #Solver, _ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	blocked = lists.exists(no, (t) { atom(t, "Any") || includes(yes, t) }) || lists.exists(yes, (t) { atom(t, "Never") })
	not(blocked) && {
		data = lists.exists(yes, (t) { atom(t, "Data") })
		list = lists.filter(yes, concrete)
		lists.reverse(list)
		|> (#Nil()) { #True() }
		 & (#Cons(first, _) ? product(first)) { sets_left(first, yes, no) }
		 & (#Cons(first, _) ? atom(first, "Array")) { arrays_left(yes, no) }
		 & (#Cons(first, _) ? first.form == "arrow") {
			not(data) && lists.all(list, (t) { t.form == "arrow" }) && {
				functions = options.or_panic(arrays.reduce(lists.to_array(list), (a, b) { combine("both", a, b) }))
				not(lists.exists(no, (t) { t.form == "arrow" && s.simple(functions, t, #False()) }))
			}
		 }
		 & (#Cons(first, _)) {
			test = (value : #Node, items : Terms) -> Bool {
				items
				|> (#Nil()) {
					not(data && atom(value, "Handle")) && not(lists.exists(no, (t) { not(unknown(t)) && s.simple(value, t, #False()) }))
				}
				 & (#Cons(t, rest)) { s.simple(value, t, #True()) && test(@if(t.form == "literal", t, value), rest) }
			}
			test(first, list)
		 }
	}
}

// Move one term to the list of atoms or split an operation into its alternatives.
// A difference puts its two operands on opposite sides of the question.
choose = (inside : Terms, outside : Terms, yes : Terms, no : Terms) <- (_ : #Solver, _ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	next = (head : #Node, positive : Bool, left : Terms, right : Terms) -> Bool {
		t = expand(head)
		t.form
		|> ("choice") {
			@if(positive, choose(#Cons(part(t, 0), left), right, yes, no) || choose(#Cons(part(t, 1), left), right, yes, no), {
				choose(left, #Cons(part(t, 0), #Cons(part(t, 1), right)), yes, no)
			})
		}
		 & ("both") {
			@if(positive, choose(#Cons(part(t, 0), #Cons(part(t, 1), left)), right, yes, no), {
				choose(left, #Cons(part(t, 0), right), yes, no) || choose(left, #Cons(part(t, 1), right), yes, no)
			})
		 }
		 & ("except") {
			@if(positive, choose(#Cons(part(t, 0), left), #Cons(part(t, 1), right), yes, no), {
				choose(left, #Cons(part(t, 0), right), yes, no) || choose(#Cons(part(t, 1), left), right, yes, no)
			})
		 }
		 & (_) {
			@if(positive, not(includes(no, t)) && choose(left, right, #Cons(t, yes), no), {
				not(includes(yes, t)) && choose(left, right, yes, #Cons(t, no))
			})
		 }
	}
	(inside, outside)
	|> ((#Cons(t, rest), _)) { next(t, #True(), rest, outside) }
	 & ((_, #Cons(t, rest))) { next(t, #False(), inside, rest) }
	 & (_) { atomic(yes, no) }
}

question = (inside : Terms, outside : Terms) <- (s : #Solver) -> #Question {
	known = s.questions.get()
	lists.find(known, (q) { same(inside, q.inside) && same(outside, q.outside) })
	|> (#Some(q)) { q }
	 & (#None()) {
		answer = cell(#Answer(round = 0, active = #False(), found = #False()))
		q = #Question(inside = distinct(inside), outside = distinct(outside), answer = answer)
		s.questions.put(#Cons(q, known))
		q
	 }
}

possible = (inside : Terms, outside : Terms) <- (s : #Solver, _ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	not(lists.exists(inside, (t) { atom(t, "Never") || includes(outside, t) })) && {
		q = question(inside, outside)
		before = q.answer.get()
		round = s.round.get()
		before.found || @if(before.round == round, {
			@if(before.active, s.cycle.put(#True()), ())
			#False()
		}, {
			q.answer.put(#Answer(round = round, active = #True(), found = #False()))
			found = choose(q.inside, q.outside, #Nil(), #Nil())
			@if(found, s.changed.put(#True()), ())
			q.answer.put(#Answer(round = round, active = #False(), found = found))
			found
		})
	}
}

// witness starts with no recursive witnesses. A question on the current path has
// no new witness this round. Repeat if the round also found a new finite value.
witness = (inside : Terms, outside : Terms, simple : Simple) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	s = #Solver(simple = simple, questions = cell(#Nil()), round = cell(0), cycle = cell(#False()), changed = cell(#False()))
	again = (round : Int) -> Bool {
		s.round.put(round)
		s.changed.put(#False())
		s.cycle.put(#False())
		answer = possible(inside, outside) <- (s)
		answer || { s.changed.get() && s.cycle.get() && again(round + 1) }
	}
	again(1)
}
