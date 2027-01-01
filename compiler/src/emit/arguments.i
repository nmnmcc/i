// SPDX-License-Identifier: GPL-3.0-or-later

// Flatten spreads of known shape at compile time [4.16]. Each surviving field
// records its argument and slot. Evaluate the original arguments in order,
// including fields that a later spread replaces.

(
	(#Bindings) = compiler/bindings,
	(#Fields, #Frame, #Generator, #Target, #Value, Expression, fields, move, temp) = compiler/emit/storage,
	(#Fault) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node) = compiler/syntax,
	compiler/tables,
	compiler/types,
	(destinations, fixed) = compiler/types/placements,
	(#Typing, inferred, known) = compiler/typing,
)

(
	#Arguments(..),
	flatten,
	evaluate,
	offset,
	direct,
)

#Origin = (index = Int, field = Int)

// #Arguments describes the inputs seen by a callee. Without a spread
// the original expression supplies the keys directly.
#Arguments = (keys = #Node, origins = Option[Array[#Origin]])

expanded = (item : #Node, i : Int) <- (_ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> Option[Array[(#Node, #Origin)]] {
	@if(item.rest == "single", #Some(arrays.of((item, #Origin(index = i, field = -1)))), {
		options.map(fixed(inferred(item)), (row) {
			arrays.map_indexed(fields(row).items, (k, field) { (field, #Origin(index = i, field = k)) })
		})
	})
}

// flatten retains the order of first occurrence and the value of last occurrence.
flatten = (keys : #Node) <- (_ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> #Arguments {
	original = #Arguments(keys = keys, origins = #None())
	@if(arrays.all(keys.parts, (item) { item.rest == "single" }), original, {
		rows = arrays.map_indexed(keys.parts, (i, item) { expanded(item, i) })
		@if(arrays.exists(rows, options.is_none), original, {
			all = arrays.flat_map(rows, options.or_panic)
			labels = tables.table[String, #Origin]()
			unique = arrays.filter(all, ((item, origin)) {
				@if(item.label == "", #True(), {
					first = not(labels.has(item.label))
					labels.put(item.label, origin)
					first
				})
			})
			origins = arrays.map(unique, ((item, origin)) { @if(item.label == "", origin, labels.get(item.label)) })
			#Arguments(keys = types.keys(arrays.map(unique, (pair) { pair.0 })), origins = #Some(origins))
		})
	})
}

// evaluate writes the arguments once and moves or borrows their fields.
evaluate = (expression : Expression, f : #Frame, keys : #Node, args : #Arguments) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Array[#Value] {
	values = arrays.map(keys.parts, (item) { expression(f, item, #False()) })
	args.origins
	|> (#None()) { values }
	 & (#Some(origins)) {
		moved = tables.table[Int, ()]()
		result = arrays.map(origins, (origin) {
			value = arrays.at(values, origin.index)
			@if(origin.field < 0, {
				moved.put(origin.index, ())
				value
			}, {
				ref = "I_FIELD(" <> value.code <> "," <> show(origin.field) <> ")"
				@if(value.constant, storage.fixed(ref), temp(f, "i_keep(" <> ref <> ")"))
			})
		})
		arrays.each_indexed(values, (i, value) {
			@if(moved.has(i), (), f.code.add("i_drop(" <> move(value) <> ");\n"))
		})
		result
	 }
}

// offset maps one written position to its physical field in the record.
offset = (l : #Fields, index : Int) -> Int {
	options.or_panic(arrays.find_index(l.indices, (i) { i == index }))
}

// direct maps arguments to slots of the direct entry. Only optional
// parameters may remain unfilled.
direct = (t : #Target, args : #Node) -> Option[Array[Int]] {
	@if(not(known(t.keys)) || arrays.length(args.parts) > 4 || arrays.exists(args.parts, (x) { x.rest != "single" }), #None(), {
		dest = destinations(t.keys, args, t.names)
		unique = arrays.length(arrays.distinct(dest)) == arrays.length(dest)
		complete = arrays.all(arrays.indexed(t.keys.parts), ((i, item)) { arrays.contains(dest, i) || options.is_some(item.fallback) })
		@if(not(unique && complete) || arrays.contains(dest, -1), #None(), #Some(arrays.map(dest, (i) { offset(t.layout, i) })))
	})
}
