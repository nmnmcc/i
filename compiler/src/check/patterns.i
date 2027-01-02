// SPDX-License-Identifier: GPL-3.0-or-later

// The types of names bound by a pattern and the set of values it matches are
// different questions [4.7, 4.8]. A nested pattern can narrow a constructor field
// while a variable in another field keeps its type.

(
	(fits, overlaps, unite) = compiler/algebra,
	(#Bindings, binding) = compiler/bindings,
	compiler/check/messages,
	(member) = compiler/check/records,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(substitute) = compiler/syntax/changes,
	(alias, atom, constructor, describe, expand, field, key, keys, named, reference, structure, unknown) = compiler/types,
	(intersect) = compiler/types/normalize,
	(#Context, #Typing, Infer, known, none, position_names, save) = compiler/typing,
)

(
	parameter,
	testable,
	distinguishes,
	check,
	matches,
)

alternative = (type : #Node, id : Int) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	t = expand(type)
	t.form
	|> (_ ? not(known(t)) || t.binding == id) { t }
	 & ("choice") { unite(alternative(part(t, 0), id), alternative(part(t, 1), id)) }
	 & (_ : "except" | "both") { alternative(part(t, 0), id) }
	 & (_) { none }
}

// parameter finds a free type parameter among the alternatives.
parameter = (t : #Node) -> Bool {
	@if(t.form == "choice", parameter(part(t, 0)) || parameter(part(t, 1)), known(t) && unknown(t) && not(atom(t, "?")))
}

function_part = (t : #Node, params : Array[String], nested : Bool) -> Bool {
	{ nested && t.form == "named" && t.binding == 0 && arrays.contains(params, t.name) }
		|| arrays.exists(t.parts, (x) { function_part(x, params, nested || t.form == "arrow") })
		|| arrays.exists(t.arguments, (x) { function_part(x, params, nested) })
}

can_test = (type : #Node, seen : List[Int]) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	open = alias(type)
	@if(open && lists.contains(seen, type.binding), #True(), {
		path = @if(open, #Cons(type.binding, seen), seen)
		t = @if(open, expand(type), type)
		t.form
		|> (_ ? t.form == "arrow" || atom(t, "Handle") || unknown(t)) { #False() }
		 & (_) {
			hidden = constructor(t) && not(arrays.is_empty(t.arguments)) && {
				body = part(binding(t.binding).target, 0)
				function_part(body, body.parameters, #False())
			}
			child = (item : #Node) { can_test(item, path) }
			not(hidden) && arrays.all(t.parts, child) && arrays.all(t.arguments, child)
		 }
	})
}

// testable reports whether a value alone reveals membership in this type.
testable = (t : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool { can_test(t, #Nil()) }

// distinguishes checks if the known alternatives already settle a test that
// cannot be made on a value, such as a function signature.
distinguishes = (input : #Node, t : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	u = expand(input)
	u.form
	|> ("choice") { distinguishes(part(u, 0), t) && distinguishes(part(u, 1), t) }
	 & (_ ? unknown(t)) { t.name == u.name }
	 & (_) { not(overlaps(input, t)) || fits(input, t) }
}

variable = (infer : Infer, c : #Context, pat : #Node, expected : #Node, signature : Bool) <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> #Node {
	t = pat.annotation
		|> (#Some(item)) { item }
		 & (#None()) { @if(known(expected), expected, named("?")) }
	@if(not(signature), {
		@if(known(expected) && options.is_some(pat.annotation) && not(testable(t) || distinguishes(expected, t)), {
			fail("4.8", pat.token.at, "Cannot distinguish " <> describe(t) <> " from " <> describe(expected) <> " at run time.")
		}, ())
		options.each(pat.fallback, (value) {
			@if(options.is_none(pat.annotation) || pat.name == "_", fail("4.16", pat.token.at, "A default needs a name and type."), ())
			messages.require(pat, infer(c, value, t), t, "4.16")
		})
	}, ())
	bound = @if(pat.rest == "positions" || pat.rest == "labels", keys(arrays.of(field(t, rest = pat.rest))), t)
	_ = save(pat, bound)
	t
}

name_at = (names : Array[String], pos : Int) -> String { options.default_value(arrays.get(names, pos), "") }

verify = (pat : #Node, names : Array[String], given : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	(_, items) = arrays.fold(pat.parts, (0, #Nil()), ((pos : Int, before : List[#Node]), item) {
		@if(item.rest == "positions" || item.rest == "labels", {
			fail("4.8", item.token.at, "A constructor pattern cannot bind the other keys.")
		}, ())
		t = field(named("Any"), item.label, item.rest)
		@if(item.label == "" && item.rest == "single", {
			(pos + 1, #Cons(#Node(..t, parameter = name_at(names, pos)), before))
		}, (pos, #Cons(t, before)))
	})
	input = keys(lists.to_array(lists.reverse(items)))
	@if(algebra.place(input, given).ok, (), messages.pattern(pat, input, given))
}

whole = (type : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	t = expand(type)
	@if(t.form == "except", whole(part(t, 0)), t)
}

given = (pat : #Node, expected : #Node, names : Array[String], full : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	@if(pat.binding == 0, {
		@if(expand(expected).form != "except", expected, {
			row = keys(arrays.map(pat.parts, (x) {
				t = @if(x.form == "literal", x, options.default_value(x.annotation, named("Any")))
				field(t, x.label, x.rest)
			}))
			intersect(expected, row)
		})
	}, {
		body = part(binding(pat.binding).target, 0)
		verify(pat, names, body)
		t = alternative(expected, pat.binding)
		value = t.form
			|> (_ ? known(t)) { structure(t) }
			 & (_ ? atom(full, "Any") || atom(full, "Data")) {
				substitute(body, body.parameters, arrays.repeat(full, arrays.length(body.parameters)))
			 }
			 & (_) { body }
		@if(expected.form == "choice" && parameter(expected), {
			arrays.each(pat.parts, (item) {
				@if(item.form == "var" && not(strings.starts_with(item.name, "_")), {
					fail("4.8", item.token.at, "Cannot inspect a type parameter.")
				}, ())
			})
		}, ())
		value
	})
}

// A successful pattern establishes the presence of a key. A rest item may then
// say what that key holds, even when direct access would be invalid.
source = (item : #Node, name : String, pos : Int, value : #Node, full : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	first = @if(name == "", none, member(item, value, 0, name))
	t = @if(known(first), first, member(item, value, pos, item.label))
	from = @if(known(t) || value.form != "keys", t, {
		types.extra(value, item.label != "") |> (#Some(rest)) { field(rest) } & (#None()) { none }
	})
	full.name
	|> (_ ? atom(full, "Any") && { from.form == "arrow" || not(known(from)) }) { named("Any") }
	 & (_ ? atom(full, "Data")) { @if(known(from), intersect(from, named("Data")), named("Data")) }
	 & (_) { from }
}

others = (pat : #Node, item : #Node, value : #Node, pos : Int) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	(_, before) = arrays.fold(value.parts, (0, #Nil()), ((n : Int, items : List[#Node]), arg) {
		arg.rest
		|> (_ ? arg.rest == item.rest) { (n, #Cons(arg, items)) }
		 & ("single" ? arg.label != "" && item.rest == "labels" && options.is_none(key(pat, -1, arg.label))) { (n, #Cons(arg, items)) }
		 & ("single" ? arg.label == "" && item.rest == "positions") { (n + 1, @if(n >= pos, #Cons(arg, items), items)) }
		 & (_) { (n, items) }
	})
	keys(lists.to_array(lists.reverse(before)))
}

// Recover the arguments of a constructor from the types of the fields matched.
constructed = (pat : #Node, result : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	target = binding(pat.binding).target
	def = part(target, 0)
	sub = algebra.arguments(def.parameters)
	_ = arrays.fold(result.parts, 0, (pos, item) {
		@if(item.rest != "single", pos, {
			first = @if(item.parameter != "", key(def, -1, item.parameter), #None())
			from = first |> (#None()) { key(def, pos, item.label) } & (value) { value }
			options.each(from, (t) { algebra.receive(sub, t, field(item)) })
			@if(item.label == "", pos + 1, pos)
		})
	})
	args = arrays.map(sub.actual.get(), (t) { @if(known(t), t, named("?")) })
	#Node(..reference(target), arguments = arrays.append(args, arrays.map(target.parameters, named)))
}

// check binds the names of a pattern and returns its input type. A signature
// pass leaves defaults and the rest of the function body for the full check.
check = (infer : Infer, c : #Context, pat : #Node, expected : #Node, names : Array[String], signature : Bool) <- (_ : #Bindings, _ : #Modules, pass : #Typing, _ : #Fail[#Fault]) -> #Node {
	@if(signature || pat.id == 0, (), pass.subjects.put(pat.id, expected))
	pat.form
	|> ("literal") { pat }
	 & ("var") { variable(infer, c, pat, expected, signature) }
	 & ("keys") {
		full = whole(expected)
		value = given(pat, expected, names, full)
		(_, before) = arrays.fold(pat.parts, (0, #Nil()), ((pos : Int, prior : List[#Node]), item) {
			@if(item.rest == "others", (pos, #Cons(field(named("Any"), rest = "others"), prior)), {
				name = @if(item.label == "", name_at(names, pos), "")
				from = source(item, name, pos, value, full)
				@if(pat.binding != 0 && options.is_some(item.fallback), {
					fail("4.16", item.token.at, "Constructor patterns cannot have defaults.")
				}, ())
				t = check(infer, c, item, from, position_names(item), signature)
				@if(item.rest != "single" && options.is_none(item.annotation) && value.form == "keys", {
					_ = save(item, others(pat, item, value, pos))
					()
				}, ())
				position = item.label == "" && item.rest == "single"
				component = #Node(..field(t, item.label, item.rest), parameter = @if(position, name, ""), fallback = item.fallback)
				(@if(position, pos + 1, pos), #Cons(component, prior))
			})
		})
		result = keys(lists.to_array(lists.reverse(before)))
		@if(pat.binding == 0, result, constructed(pat, result))
	 }
	 & (_) { named("?") }
}

// matches preserves the constructor on a product narrowed by a nested pattern.
matches = (pat : #Node, input : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	pat.form
	|> ("var") { options.default_value(pat.annotation, named("Any")) }
	 & ("literal") { pat }
	 & (_ ? pat.binding != 0 && arrays.is_empty(pat.parts)) { reference(binding(pat.binding).target) }
	 & (_) {
		row = @if(pat.binding == 0, input, {
			t = structure(alternative(input, pat.binding))
			@if(known(t), t, part(binding(pat.binding).target, 0))
		})
		names = position_names(pat)
		(_, before) = arrays.fold(pat.parts, (0, #Nil()), ((pos : Int, prior : List[#Node]), item) {
			@if(item.rest == "others", (pos, #Cons(field(named("Any"), rest = "others"), prior)), {
				name = name_at(names, pos)
				label = @if(item.label == "" && name != "" && known(member(item, row, -1, name)), name, item.label)
				from = member(item, row, pos, label)
				t = #Node(..field(matches(item, from), label, item.rest), fallback = item.fallback)
				(@if(item.label == "", pos + 1, pos), #Cons(t, prior))
			})
		})
		#Node(..keys(lists.to_array(lists.reverse(before))), binding = pat.binding)
	 }
}
