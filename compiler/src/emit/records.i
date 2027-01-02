// SPDX-License-Identifier: GPL-3.0-or-later

// A closed record has one static shape. It can also have a static value.
// Use the runtime builder only when a spread leaves the layout open [3.8].

(
	(#Bindings, binding) = compiler/bindings,
	compiler/construction,
	compiler/emit/arguments,
	(#Do, #Field, #Make, #Slot, Result, Value, give, hand, member, read) = compiler/emit/code,
	compiler/emit/entries,
	(label, literal) = compiler/emit/literals,
	(shape) = compiler/emit/shapes,
	(#Frame, #Generator, Expression, add, fields, fresh, reserve, temp, whole) = compiler/emit/storage,
	(#Fault) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(expand, structure) = compiler/types,
	(#Typing, inferred) = compiler/typing,
)

(
	constant,
	make,
	get,
)

constant_set = (keys : #Node, id : Int) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> String {
	l = fields(keys)
	@if(arrays.is_empty(keys.parts), shape(id, l, #True()), {
		head = shape(id, l)
		values = arrays.map(l.items, (item) { constant(item) <> "," })
		body = head <> ",{" <> strings.concat(values) <> "}"
		index = g.sets.find(body)
			|> (#Some(i)) { i }
			 & (#None()) {
				i = maps.size(g.sets.read())
				g.sets.put(body, i)
				g.constants.add("static const Set set" <> show(i) <> "={{-1,I_SET,0,0}," <> body <> "};\n")
				i
			 }
		"((I)&set" <> show(index) <> ")"
	})
}

// constant returns the address of a static value. Defer writing a nested
// function body until the addresses of later globals are also known.
constant = (x : #Node) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> String {
	@if(x.form == "literal", literal(x), {
		construction.fixed_function(x)
		|> (#Some(fn)) {
			@if(x.form == "function", g.static_functions.put(#Cons(fn, g.static_functions.get())), ())
			entries.value(entries.target(fn))
		}
		 & (#None() ? x.form == "call") { constant_set(part(x, 1), construction.callee(x).binding) }
		 & (#None()) { constant_set(x, 0) }
	})
}

// Forwarding an entire argument set can preserve its constructor even
// when the number of positions or the labels are unknown.
same_constructor = (type : #Node, id : Int) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	t = expand(type)
	t.form
	|> ("except") { same_constructor(part(t, 0), id) }
	 & ("choice") { same_constructor(part(t, 0), id) && same_constructor(part(t, 1), id) }
	 & ("both") { same_constructor(part(t, 0), id) || same_constructor(part(t, 1), id) }
	 & ("keys") { t.binding == id }
	 & ("named") { id != 0 && t.binding == id }
	 & (_) { #False() }
}

build = (f : #Frame, x : #Node, id : Int, values : Array[Result]) <- (_ : #Generator, _ : #Bindings, _ : #Fail[#Fault]) -> Value {
	name = fresh("set")
	tag = @if(id == 0, 0, binding(id).constructor)
	out = (before : String, value : Result, after : String) { add(f, #Do(code = arrays.of(before, give(value), after))) }
	add(f, #Do(code = arrays.of("Building *" <> name <> "=i_start(" <> show(tag) <> ");\n")))
	arrays.each_indexed(x.parts, (i, item) {
		value = arrays.at(values, i)
		item.rest
		|> ("single" ? item.label != "") { out("i_add_label(" <> name <> "," <> label(item.label) <> ",", value, ");\n") }
		 & ("single") { out("i_add(" <> name <> ",", value, ");\n") }
		 & (_) {
			out("if(!i_add_all(" <> name <> ",", value, ")){i_abandon(" <> name <> ");i_panic(\"Invalid spread.\");goto failed;}\n")
		 }
	})
	temp(f, arrays.of("i_finish(" <> name <> ")"))
}

// make evaluates the fields in source order, then moves them into place.
make = (expression : Expression, f : #Frame, keys : #Node, id : Int) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Result {
	@if(construction.kind(keys, #False()) == "constant", constant_set(keys, id), {
		forward = arrays.length(keys.parts) == 1 && part(keys, 0).rest != "single" && same_constructor(inferred(part(keys, 0)), id)
		@if(forward, expression(f, part(keys, 0), #False()), {
			args = arguments.flatten(keys)
			x = args.keys
			l = fields(x)
			values = arguments.evaluate(expression, f, keys, args)
			@if(l.rest != 0, build(f, x, id, values), {
				result = #Slot(index = reserve(f))
				add(f, #Make(target = result, shape = shape(id, l), count = arrays.length(l.items), again = #None()))
				arrays.each_indexed(values, (i, v) {
					add(f, #Do(code = arrays.of(read(#Field(of = result, index = arguments.offset(l, i))), "=", give(v), ";\n")))
				})
				result
			})
		})
	})
}

known_offset = (type : #Node, name : String) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Int {
	t = structure(type)
	t.form
	|> ("except") { known_offset(part(t, 0), name) }
	 & (_ : "choice" | "both") {
		a = known_offset(part(t, 0), name)
		b = known_offset(part(t, 1), name)
		@if(t.form == "both" && { a < 0 || b < 0 }, @if(a < 0, b, a), @if(a == b, a, -1))
	 }
	 & ("keys" ? arrays.all(t.parts, (item) { item.rest == "single" && options.is_none(item.fallback) })) {
		options.default_value(arrays.find_index(fields(t).items, (item) { item.label == name }), -1)
	 }
	 & (_) { -1 }
}

// get selects a field by offset whenever the type fixes its location.
get = (expression : Expression, f : #Frame, x : #Node) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Value {
	from = whole(f, expression(f, part(x, 0), #False()))
	i = @if(x.token.kind == "int", options.or_panic(strings.parse_int(x.name)), known_offset(inferred(part(x, 0)), x.name))
	@if(i < 0, temp(f, arrays.of("i_get(", give(from), ",-1," <> label(x.name) <> ")")), {
		from
		|> (_ : #Slot ? part(x, 0).form != "var" && part(x, 0).form != "get") { temp(f, arrays.of(hand(member(from, i)))) }
		 & (_) { member(from, i) }
	})
}
