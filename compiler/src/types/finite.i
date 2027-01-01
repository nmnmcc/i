// SPDX-License-Identifier: GPL-3.0-or-later

// Membership in a closed family of recursive constructor types [4.3]. At a node
// of a finite tree, only the tests passed by its immediate children matter. Record
// those tests in a word. A new tree depth can add a word, but cannot remove one.

(
	(#Bindings) = compiler/bindings,
	(#Fault) = compiler/faults,
	(#Node, part) = compiler/syntax,
	(cell) = compiler/tables,
	(atom, constructor, equal, expand, structure) = compiler/types,
)

(
	decide,
)

Test = (Int) -> Bool
#Pattern = (constructor = Int, bit = Int, fields = Array[Test])
#Family = (terms = #State[Array[#Node]], supported = #State[Bool])

// Look for a recursive definition. An ordinary comparison does not need this table.
anchor = (t : #Node) <- (defs : #Bindings) -> Int {
	t.form
	|> ("named" ? t.binding != 0 && defs.groups.has(t.binding)) { t.binding }
	 & ("named" ? not(arrays.is_empty(t.arguments))) {
		arrays.fold(t.arguments, 0, (n, item) { @if(n == 0, anchor(item), n) })
	 }
	 & (_ : "choice" | "both" | "except") {
		first = anchor(part(t, 0))
		@if(first != 0, first, anchor(part(t, 1)))
	 }
	 & (_) { 0 }
}

never = (_ : Int) -> Bool { #False() }

unsupported = (family : #Family) -> Test {
	family.supported.put(#False())
	never
}

// Reserve each constructor application before inspecting the types of its fields.
// Zero denotes other data. Reserve the sign bit to distinguish values outside Data.
test = (family : #Family, type : #Node, root : Bool) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Test {
	t = expand(type)
	t.form
	|> (_ : "choice" | "both" | "except") {
		left = test(family, part(t, 0), root)
		right = test(family, part(t, 1), root)
		t.form
		|> ("choice") { (word : Int) { left(word) || right(word) } }
		 & ("both") { (word : Int) { left(word) && right(word) } }
		 & (_) { (word : Int) { left(word) && not(right(word)) } }
	}
	 & (_ ? atom(t, "Never")) { never }
	 & (_ ? root && atom(t, "Any")) { (_ : Int) { #True() } }
	 & (_ ? root && atom(t, "Data")) { (word : Int) { word >= 0 } }
	 & ("named" ? constructor(t)) {
		before = family.terms.get()
		index = arrays.find_index(before, (known) { equal(known, t) })
			|> (#Some(i)) { i }
			 & (#None()) {
				family.terms.put(arrays.append(before, arrays.of(t)))
				arrays.length(before)
			 }
		@if(index >= 63, unsupported(family), {
			bit = math.shift_left(1, index)
			(word : Int) { math.bit_and(word, bit) != 0 }
		})
	 }
	 & (_) { unsupported(family) }
}

patterns = (family : #Family, i : Int, before : List[#Pattern]) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Array[#Pattern] {
	arrays.get(family.terms.get(), i)
	|> (#None()) { lists.to_array(before) }
	 & (#Some(t)) {
		tests = arrays.map(structure(t).parts, (field) {
			@if(field.rest == "single" && options.is_none(field.fallback), test(family, field, #False()), unsupported(family))
		})
		@if(family.supported.get(), {
			pattern = #Pattern(constructor = t.binding, bit = math.shift_left(1, i), fields = tests)
			patterns(family, i + 1, #Cons(pattern, before))
		}, arrays.of())
	 }
}

// Keep an intermediate product to 64 by 64 words. Beyond that
// size the general search can explore one alternative at a time instead.
budget = 4096

// A constructor passes every test whose fields all pass. Intersect the results
// one column at a time, merging equal answers before considering the next field.
apply = (family : #Family, items : Array[#Pattern], words : Array[Int]) -> Array[Int] {
	initial = arrays.fold(items, 0, (word, p) { math.bit_or(word, p.bit) })
	size = arrays.length(arrays.at(items, 0).fields)
	step = (i : Int, rows : Array[Int]) -> Array[Int] {
		@if(i == size || not(family.supported.get()), rows, {
			column = arrays.distinct(arrays.map(words, (word) {
				arrays.fold(items, 0, (bits, p) {
					@if(arrays.at(p.fields, i)(word), math.bit_or(bits, p.bit), bits)
				})
			}))
			@if(arrays.length(rows) * arrays.length(column) > budget, {
				family.supported.put(#False())
				arrays.of()
			}, {
				next = arrays.flat_map(rows, (row) { arrays.map(column, (bits) { math.bit_and(row, bits) }) })
				step(i + 1, arrays.distinct(next))
			})
		})
	}
	step(0, arrays.of(initial))
}

close = (family : #Family, patterns : Array[#Pattern]) -> Array[Int] {
	grouped = arrays.group_by(patterns, (p) { p.constructor })
	add = (words : Array[Int]) -> Array[Int] {
		next = arrays.flat_map(grouped, ((_, items)) { apply(family, items, words) })
		all = arrays.distinct(arrays.append(words, next))
		@if(arrays.length(all) == arrays.length(words) || not(family.supported.get()) || arrays.length(all) > budget, all, add(all))
	}
	add(arrays.of(0))
}

model = (id : Int, a : #Node, b : #Node, overlap : Bool) <- (defs : #Bindings, _ : #Fail[#Fault]) -> Option[Bool] {
	(terms, known) = options.default_value(defs.models.find(id), (arrays.of(), arrays.of()))
	family = #Family(terms = cell(terms), supported = cell(#True()))
	left = test(family, a, #True())
	right = test(family, b, #True())
	build = arrays.length(family.terms.get()) != arrays.length(terms)
	words = @if(build && family.supported.get(), {
		items = patterns(family, 0, #Nil())
		@if(family.supported.get(), close(family, items), arrays.of())
	}, known)
	@if(not(family.supported.get()) || arrays.length(words) > budget || arrays.is_empty(words), #None(), {
		@if(build, defs.models.put(id, (family.terms.get(), words)), ())
		matches = (word : Int) { left(word) && right(word) == overlap }
		found = matches(math.min_int) || arrays.exists(words, matches)
		#Some(found == overlap)
	})
}

// decide answers inclusion or overlap when the types describe a closed family.
// Open fields, other value kinds and large families use the general witness search.
decide = (a : #Node, b : #Node, overlap : Bool) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Option[Bool] {
	first = anchor(a)
	id = @if(first == 0, anchor(b), first)
	@if(id == 0, #None(), model(id, a, b, overlap))
}
