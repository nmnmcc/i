// SPDX-License-Identifier: GPL-3.0-or-later

// Test all fields before evaluating a default [4.16]. Load services only
// after a branch matches. An alternative overload can need different services.

(
	(#Bindings, binding) = compiler/bindings,
	(offset) = compiler/emit/arguments,
	(literal) = compiler/emit/literals,
	(test) = compiler/emit/predicates,
	(plan, service, shape) = compiler/emit/shapes,
	(#Fields, #Frame, #Generator, #Value, Expression, fields, global, keep, move, reserve, slot, stored, temp) = compiler/emit/storage,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(expand, key) = compiler/types,
	(destinations) = compiler/types/placements,
	(#Typing, inferred, known, position_names) = compiler/typing,
)

(
	bind,
	match,
	items,
)

is_global = (id : Int) <- (defs : #Bindings) -> Bool {
	defs.definitions.find(id) |> (#Some(b)) { b.global != 0 } & (#None()) { #False() }
}

// bind records a local value or takes a reference for a global.
bind = (f : #Frame, id : Int, v : #Value) <- (_ : #Bindings, _ : #Generator) -> () {
	@if(is_global(id), f.code.add(global(id).code <> "=" <> keep(v) <> ";\n"), f.bindings.put(id, v))
}

services = (f : #Frame, pat : #Node, l : #Fields, start : Int, miss : String) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> () {
	t = inferred(pat)
	@if(known(t), {
		_ = arrays.fold(arrays.indexed(pat.parts), 0, (pos : Int, (i, item)) {
			@if(item.rest != "single", pos, {
				options.each(key(t, pos, item.label), (type) {
					v = slot(start + offset(l, i))
					f.code.add("if(" <> v <> "&&!" <> test(type) <> "(" <> v <> "))goto " <> miss <> ";\n")
				})
				@if(item.label == "", pos + 1, pos)
			})
		})
		()
	}, ())
	arrays.each(f.branch.needs, (need) {
		@if(strings.starts_with(need.name, "_"), (), {
			type = expand(options.or_panic(need.annotation))
			@if(type.binding == 0 || binding(type.binding).constructor == 0, fail("4.6", need.token.at, "Expected a service constructor."), ())
			failure = @if(binding(type.binding).constructor == 6, "1", "0")
			value = temp(f, "i_required(s," <> show(service(type.binding)) <> "," <> failure <> ")")
			bind(f, need.id, value)
		})
	})
}

// items visits the written pattern in source order. An omitted optional
// argument still has its own slot, filled only when the default runs.
items = (expression : Expression, f : #Frame, pat : #Node, l : #Fields, start : Int, miss : String, certain : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> () {
	arrays.each_indexed(pat.parts, (i, item) {
		@if(item.rest == "others", (), {
			match(expression, f, item, stored(slot(start + offset(l, i))), miss, position_names(item), certain)
		})
	})
	@if(known(f.branch) && pat.id == part(f.branch, 0).id, services(f, pat, l, start, miss), ())
	arrays.each_indexed(pat.parts, (i, item) {
		options.each(item.fallback, (fallback) {
			target = slot(start + offset(l, i))
			f.code.add("if(!" <> target <> "){\n")
			value = expression(f, fallback, #False())
			f.code.add(target <> "=" <> move(value) <> ";\n}\n")
			@if(is_global(item.id), bind(f, item.id, stored(target)), ())
		})
	})
}

take = (f : #Frame, pat : #Node, l : #Fields, start : Int, value : String, names : Array[String], miss : String, certain : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Fail[#Fault]) -> () {
	@if(pat.binding != 0, {
		given = part(binding(pat.binding).target, 0)
		from = fields(given)
		dest = destinations(pat, given, names)
		@if(certain, (), f.code.add("if(!i_has(" <> value <> "," <> shape(pat.binding, from) <> "))goto " <> miss <> ";\n"))
		arrays.each_indexed(dest, (i, n) {
			@if(n < 0, (), {
				target = slot(start + offset(l, n))
				f.code.add(target <> "=i_keep(I_FIELD(" <> value <> "," <> show(offset(from, i)) <> "));\n")
			})
		})
	}, {
		place = plan(0, l, names)
		f.code.add("if(!i_take(&" <> place <> "," <> value <> ",v+" <> show(start) <> "))goto " <> miss <> ";\n")
	})
}

// match tests a borrowed subject and binds its names. A proof of exhaustiveness
// removes the final literal, constructor or annotation test.
match = (expression : Expression, f : #Frame, pat : #Node, subject : #Value, miss : String, names : Array[String], certain : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> () {
	value = subject.code
	pat.form
	|> (_ ? pat.rest == "others") { () }
	 & ("literal") {
		@if(certain, (), f.code.add("if(!i_matches(" <> value <> "," <> literal(pat) <> "))goto " <> miss <> ";\n"))
	 }
	 & ("var") {
		@if(certain, (), options.each(pat.annotation, (type) {
			check = test(type)
			call = @if(pat.rest == "single", check <> "(" <> value <> ")", "i_every(" <> value <> "," <> check <> ")")
			f.code.add("if(" <> value <> "&&!" <> call <> ")goto " <> miss <> ";\n")
		}))
		@if(strings.starts_with(pat.name, "_") || { is_global(pat.id) && options.is_some(pat.fallback) }, (), bind(f, pat.id, subject))
	 }
	 & ("keys") {
		l = fields(pat)
		start = reserve(f, arrays.length(l.items))
		take(f, pat, l, start, value, names, miss, certain)
		items(expression, f, pat, l, start, miss, certain)
	 }
	 & (_) { fail("4.8", pat.token.at, "Unsupported pattern.") }
}
