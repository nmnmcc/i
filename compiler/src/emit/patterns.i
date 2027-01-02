// SPDX-License-Identifier: GPL-3.0-or-later

// Test all fields before evaluating a default [4.16]. Load services only
// after a branch matches. An alternative overload can need different services.

(
	(#Bindings, binding) = compiler/bindings,
	(offset) = compiler/emit/arguments,
	(#Assign, #Borrowed, #Choose, #Look, #Raw, #Slot, #Take, #Test, Result, Value, give, member, number, read) = compiler/emit/code,
	compiler/emit/kinds,
	(literal) = compiler/emit/literals,
	(test) = compiler/emit/predicates,
	(plan, service, shape) = compiler/emit/shapes,
	(#Fields, #Frame, #Generator, Expression, add, fields, global, reserve, temp, whole, within) = compiler/emit/storage,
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
bind = (f : #Frame, id : Int, v : Result) <- (_ : #Bindings, _ : #Generator) -> () {
	@if(is_global(id), {
		global(id) |> (_ : String) { panic("A constant is not assigned.") } & (place) { add(f, #Assign(target = place, value = give(v))) }
	}, f.bindings.put(id, v))
}

// check goes on with the next branch if a value that exists does not have a type.
check = (f : #Frame, subject : Result, type : #Node, miss : String) <- (_ : #Generator, _ : #Bindings, _ : #Fail[#Fault]) -> () {
	sure = subject |> (r : #Raw) { kinds.covers(type, r.kind) } & (_) { #False() }
	@if(sure, (), {
		v = read(whole(f, subject))
		add(f, #Test(code = arrays.of(v, "&&!" <> test(type) <> "(", v, ")"), miss = miss))
	})
}

services = (f : #Frame, pat : #Node, l : #Fields, subjects : Array[Result], miss : String) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> () {
	t = inferred(pat)
	@if(known(t), {
		_ = arrays.fold(arrays.indexed(pat.parts), 0, (pos : Int, (i, item)) {
			@if(item.rest != "single", pos, {
				options.each(key(t, pos, item.label), (type) {
					check(f, arrays.at(subjects, offset(l, i)), type, miss)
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
			value = temp(f, arrays.of("i_required(s," <> show(service(type.binding)) <> "," <> failure <> ")"))
			bind(f, need.id, value)
		})
	})
}

// items visits the written pattern in source order. An omitted optional
// argument still has its own slot, filled only when the default runs.
items = (expression : Expression, f : #Frame, pat : #Node, l : #Fields, subjects : Array[Result], miss : String, certain : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> () {
	arrays.each_indexed(pat.parts, (i, item) {
		@if(item.rest == "others", (), {
			match(expression, f, item, arrays.at(subjects, offset(l, i)), miss, position_names(item), certain)
		})
	})
	@if(known(f.branch) && pat.id == part(f.branch, 0).id, services(f, pat, l, subjects, miss), ())
	arrays.each_indexed(pat.parts, (i, item) {
		options.each(item.fallback, (fallback) {
			arrays.at(subjects, offset(l, i))
			|> (_ : String | #Raw) { () }
			 & (target) {
				steps = within(f, () { add(f, #Assign(target = target, value = give(expression(f, fallback, #False())))) })
				add(f, #Choose(test = arrays.of("!", read(target)), yes = steps, no = #None()))
				@if(is_global(item.id), bind(f, item.id, target), ())
			 }
		})
	})
}

take = (f : #Frame, pat : #Node, l : #Fields, start : Int, value : Value, names : Array[String], miss : String, certain : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Fail[#Fault]) -> Array[Value] {
	slots = arrays.map(arrays.range(start, start + arrays.length(l.items)), (i) -> Value { #Slot(index = i) })
	@if(pat.binding != 0, {
		given = part(binding(pat.binding).target, 0)
		from = fields(given)
		dest = destinations(pat, given, names)
		@if(certain, (), add(f, #Test(code = arrays.of("!i_has(", read(value), "," <> shape(pat.binding, from) <> ")"), miss = miss)))
		arrays.fold(arrays.indexed(dest), slots, (before, (i, n)) {
			@if(n < 0, before, {
				at = offset(l, n)
				member(value, offset(from, i))
				|> (code : String) { arrays.set(before, at, code) }
				 & (field) {
					target = #Borrowed(index = start + at, of = field)
					add(f, #Look(target = target))
					arrays.set(before, at, target)
				 }
			})
		})
	}, {
		place = plan(0, l, names)
		add(f, #Take(plan = place, from = read(value), first = start, count = arrays.length(l.items), miss = miss))
		slots
	})
}

// match tests a borrowed subject and binds its names. A proof of exhaustiveness
// removes the final literal, constructor or annotation test.
match = (expression : Expression, f : #Frame, pat : #Node, subject : Result, miss : String, names : Array[String], certain : Bool) <- (_ : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> () {
	pat.form
	|> (_ ? pat.rest == "others") { () }
	 & ("literal" ? certain) { () }
	 & ("literal") {
		code = subject
			|> (r : #Raw ? pat.token.kind == r.kind) { arrays.of(number(r, r.kind), "!=", number(literal(pat), r.kind)) }
			 & (_) { arrays.of("!i_matches(", read(whole(f, subject)), "," <> literal(pat) <> ")") }
		add(f, #Test(code = code, miss = miss))
	 }
	 & ("var") {
		@if(certain, (), options.each(pat.annotation, (type) {
			@if(pat.rest == "single", check(f, subject, type, miss), {
				v = read(whole(f, subject))
				add(f, #Test(code = arrays.of(v, "&&!i_every(", v, "," <> test(type) <> ")"), miss = miss))
			})
		}))
		@if(strings.starts_with(pat.name, "_") || { is_global(pat.id) && options.is_some(pat.fallback) }, (), bind(f, pat.id, subject))
	 }
	 & ("keys") {
		l = fields(pat)
		truth = @if(pat.binding == 0, 0, binding(pat.binding).constructor)
		subject
		|> (r : #Raw ? r.kind == "bool" && { truth == 1 || truth == 2 }) {
			@if(certain, (), add(f, #Test(code = arrays.of(@if(truth == 1, "!", ""), number(r, "bool")), miss = miss)))
		}
		 & (_) {
			start = reserve(f, arrays.length(l.items))
			items(expression, f, pat, l, take(f, pat, l, start, whole(f, subject), names, miss, certain), miss, certain)
		 }
	 }
	 & (_) { fail("4.8", pat.token.at, "Unsupported pattern.") }
}
