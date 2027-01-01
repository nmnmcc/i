// SPDX-License-Identifier: GPL-3.0-or-later

// Use the compiler's parameter placement for both signature help and
// argument completions, including pipelines and named arguments [4.16].

(
	(#Node, part) = compiler/syntax,
	compiler/tables,
	(keys) = compiler/types,
	(destinations) = compiler/types/placements,
	(#Context) = ilsp/context,
	(Object) = ilsp/protocol,
	(describe) = ilsp/symbols,
	(#Null, object) = std/data/json,
)

(
	help,
	remaining,
)

// remaining lists named arguments that have not yet been supplied.
remaining = (c : #Context) -> Array[(String, #Node)] {
	arrays.flat_map(c.functions, (fn) {
		input = part(fn, 0)
		assigned = destinations(input, c.arguments)
		used = arrays.take(assigned, arrays.length(assigned) - 1)
		arrays.choose(arrays.indexed(input.parts), ((i, p)) {
			name = @if(p.label == "", p.parameter, p.label)
			@if(name == "" || p.rest != "single" || arrays.contains(used, i), #None(), #Some((name <> " = ", p)))
		})
	})
}

signature = (c : #Context, fn : #Node) -> (Object, Bool) {
	input = part(fn, 0)
	assigned = destinations(input, c.arguments)
	current = options.default_value(arrays.last(assigned), -1)
	fallback = arrays.find_index(input.parts, (p) { p.rest == "others" })
	active = @if(current >= 0, current, options.default_value(fallback, arrays.length(input.parts)))
	label = c.callee <> describe(#Node(..fn, parameters = arrays.of()))
	next = tables.cell(strings.length(c.callee) + 1)
	parameters = arrays.map(input.parts, (p) {
		start = next.get()
		stop = start + math.max(0, strings.length(describe(keys(arrays.of(p)))) - 2)
		next.put(stop + 2)
		object(label = arrays.of(start, stop))
	})
	(object(("activeParameter", active), label = label, parameters = parameters), active < arrays.length(input.parts))
}

// help selects the first overload with a destination for this argument.
help = (c : #Context) -> Json {
	@if(arrays.is_empty(c.functions), #Null(), {
		items = arrays.map(c.functions, (fn) { signature(c, fn) })
		active = options.default_value(arrays.find_index(items, (entry) { entry.1 }), 0)
		object(("activeSignature", active), signatures = arrays.map(items, (entry) { entry.0 }))
	})
}
