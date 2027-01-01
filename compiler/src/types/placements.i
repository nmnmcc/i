// SPDX-License-Identifier: GPL-3.0-or-later

// The same placement rule applies to a function type, a call and a pattern [4.16].
// A destination is an index into the written input. Physical field offsets are a
// separate choice made only after the keys have been determined.

(
	(#Bindings) = compiler/bindings,
	(#Fault) = compiler/faults,
	(#Node, Rest, part, synthetic) = compiler/syntax,
	(combine, expand, field, keys, named, structure) = compiler/types,
)

(
	destinations,
	place,
	accepted,
	#Layout(..),
	layout,
	same,
	fixed,
)

index = (items : Array[#Node], rest : Rest) -> Int {
	options.default_value(arrays.find_index(items, (item) { item.rest == rest }), -1)
}

by_name = (params : Array[#Node], names : Array[String], label : String, labels : Int) -> Int {
	position = (i : Int, n : Int) -> Int {
		arrays.get(params, i)
		|> (#None()) { -1 }
		 & (#Some(p) ? p.rest != "single" || p.label != "") { position(i + 1, n) }
		 & (#Some(p)) {
			name = options.default_value(arrays.get(names, n), p.parameter)
			@if(name == label, i, position(i + 1, n + 1))
		 }
	}
	arrays.find_index(params, (p) { p.label == label })
	|> (#Some(i)) { i }
	 & (#None()) { @if(labels >= 0, labels, position(0, 0)) }
}

// destinations assigns names before positions. A negative destination means that even
// the rest parameters have no place for this argument.
destinations = (input : #Node, args : #Node, names : Array[String] = arrays.of()) -> Array[Int] {
	items = input.parts
	positions = index(items, "positions")
	labels = index(items, "labels")
	reserved = arrays.map(args.parts, (arg) {
		@if(arg.label == "", -1, by_name(items, names, arg.label, labels))
	})
	next = (n : Int) -> Int {
		arrays.get(items, n)
		|> (#None()) { positions }
		 & (#Some(item) ? item.rest != "single" || item.label != "" || arrays.contains(reserved, n)) { next(n + 1) }
		 & (_) { n }
	}
	(_, reversed) = arrays.fold(arrays.indexed(args.parts), (0, #Nil()), ((n : Int, before : List[Int]), (i, arg)) {
		(j, dest) = arg.rest
			|> ("others") { (arrays.length(items), -1) }
			 & ("labels") { (n, labels) }
			 & ("positions") { (n, positions) }
			 & (_ ? arg.label != "") { (n, arrays.at(reserved, i)) }
			 & (_) {
				k = next(n)
				(@if(k == positions, arrays.length(items), k + 1), k)
			 }
		(j, #Cons(dest, before))
	})
	lists.to_array(lists.reverse(reversed))
}

required = (p : #Node) -> Bool { p.rest == "single" && options.is_none(p.fallback) }

// place collects the types assigned to each parameter. A hole leaves the default
// available. The caller supplies the two type operations used during inference.
place = [N](
	input : #Node,
	args  : #Node,
	fits  : (#Node, #Node) <- (..N) -> Bool,
	unite : (#Node, #Node) <- (..N) -> #Node,
) -> (items = Array[#Node], ok = Bool) {
	dest = destinations(input, args)
	open = index(input.parts, "others") >= 0
	labels = index(input.parts, "labels") >= 0
	(named_args, positional) = arrays.partition(arrays.indexed(args.parts), ((_, item)) { item.label != "" })
	blank = arrays.repeat(synthetic("hole", ""), arrays.length(input.parts))
	(placed, _, ok) = arrays.fold(arrays.append(named_args, positional), (blank, open, #True()), (
		(before : Array[#Node], ignore : Bool, valid : Bool),
		(i, arg),
	) {
		n = arrays.at(dest, i)
		@if(arg.rest == "others", {
			filled = arrays.map(before, (t) { @if(t.form == "hole", named("?"), t) })
			(filled, #True(), valid)
		}, {
			allowed = arg.rest != "labels" || arrays.all(arrays.indexed(input.parts), ((k, p)) {
				{ p.label == "" || arrays.at(before, k).form != "hole" || fits(arg, p) } && { labels || p.parameter == "" }
			})
			@if(n < 0, (before, ignore, valid && allowed && ignore), {
				old = arrays.at(before, n)
				t = field(arg)
				value = @if(old.form == "hole", t, unite(old, t))
				(arrays.set(before, n, value), ignore, valid && allowed)
			})
		})
	})
	filled = arrays.all(arrays.zip(input.parts, placed), ((p, t)) { not(required(p)) || t.form != "hole" })
	(items = placed, ok = ok && filled)
}

// accepted expresses an overload's domain using the keys supplied by its caller.
// A generic branch or a spread can prevent this comparison.
accepted = (type : #Node, args : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Option[#Node] {
	fn = expand(type)
	fn.form
	|> (_ ? not(arrays.is_empty(fn.parameters)) || args.form != "keys") { #None() }
	 & ("both") {
		(accepted(part(fn, 0), args), accepted(part(fn, 1), args))
		|> ((#Some(a), #Some(b))) { #Some(combine("choice", a, b)) }
		 & (_) { #None() }
	 }
	 & ("arrow" ? arrays.all(args.parts, (item) { item.rest == "single" })) {
		input = part(fn, 0)
		dest = destinations(input, args)
		open = index(input.parts, "others") >= 0
		missing = arrays.exists(arrays.indexed(input.parts), ((i, p)) { required(p) && not(arrays.contains(dest, i)) })
		@if(missing || { not(open) && arrays.contains(dest, -1) }, #Some(named("Never")), {
			#Some(keys(arrays.map_indexed(args.parts, (i, item) {
				n = arrays.at(dest, i)
				field(@if(n < 0, named("Any"), part(input, n)), item.label)
			})))
		})
	 }
	 & (_) { #None() }
}

// A #Layout lists the source indices in physical order. Bits 0 and 1 denote a further
// position and label. Bit 2 denotes the untyped remainder of a pattern.
#Layout = (indices = Array[Int], positions = Int, labels = Int, rest = Int)

// layout puts fixed positions first, then sorted labels, then the two rest fields.
layout = (set : #Node) -> #Layout {
	single = arrays.filter(arrays.indexed(set.parts), ((_, item)) { item.rest == "single" })
	(pos, names) = arrays.partition(single, ((_, item)) { item.label == "" })
	ordered = arrays.append(pos, arrays.sort_by(names, ((_, item)) { item.label }))
	extra = index(set.parts, "positions")
	other = index(set.parts, "labels")
	tail = arrays.filter(arrays.of(extra, other), (i) { i >= 0 })
	mask = @if(extra >= 0, 1, 0) + @if(other >= 0, 2, 0) + @if(index(set.parts, "others") >= 0, 4, 0)
	#Layout(
		indices   = arrays.append(arrays.map(ordered, (pair) { pair.0 }), tail),
		positions = arrays.length(pos),
		labels    = arrays.length(names),
		rest      = mask,
	)
}

// same compares the fixed layouts of two products.
same = (a : #Node, b : #Node) -> Bool {
	x = layout(a)
	y = layout(b)
	x.rest == 0 && y.rest == 0 && x.positions == y.positions && x.labels == y.labels
		&& arrays.all(arrays.zip(x.indices, y.indices), ((i, j)) {
			u = part(a, i)
			v = part(b, j)
			u.label == v.label && options.is_none(u.fallback) && options.is_none(v.fallback)
		})
}

// fixed describes keys that are known without inspecting a value.
fixed = (type : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Option[#Node] {
	t = structure(type)
	t.form
	|> ("except") { fixed(part(t, 0)) }
	 & ("both") { fixed(part(t, 0)) |> (#None()) { fixed(part(t, 1)) } & (a) { a } }
	 & ("choice") {
		(fixed(part(t, 0)), fixed(part(t, 1)))
		|> ((#Some(a), #Some(b)) ? same(a, b)) { #Some(a) }
		 & (_) { #None() }
	 }
	 & ("keys" ? arrays.all(t.parts, required)) { #Some(t) }
	 & (_) { #None() }
}
