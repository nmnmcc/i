// SPDX-License-Identifier: GPL-3.0-or-later

// Record construction and access [4.13]. Spreading a union produces a union of
// whole rows. Combining each field separately would lose correlations.

(
	compiler/access,
	(unite) = compiler/algebra,
	(#Bindings, binding) = compiler/bindings,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(atom, constructor, describe, expand, field, key, keys, named, structure, unknown) = compiler/types,
	(intersect) = compiler/types/normalize,
	(#Context, #Typing, Infer, known, none) = compiler/typing,
)

(
	member,
	visible,
	infer_set,
)

missing = (site : #Node, t : #Node, pos : Int, label : String, strict : Bool) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	@if(not(strict), none, {
		name = @if(label == "", show(pos), label)
		fail("4.13", site.token.at, describe(t) <> " has no key '" <> name <> "'.")
	})
}

// member requires a key in every alternative for direct access. While checking a
// pattern or supplying a hint to inference, use any available information.
member = (site : #Node, type : #Node, pos : Int, label : String, strict : Bool = #False()) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	t = expand(type)
	t.form
	|> (_ ? not(known(t)) || atom(t, "?") || atom(t, "Never")) { none }
	 & (_ : "choice" | "both") {
		required = strict && t.form == "choice"
		a = member(site, part(t, 0), pos, label, required)
		b = member(site, part(t, 1), pos, label, required)
		@if(known(a) || known(b), unite(a, b), missing(site, t, pos, label, strict))
	 }
	 & ("except") { member(site, part(t, 0), pos, label, strict) }
	 & (_) {
		key(t, pos, label)
		|> (#Some(item)) { field(item) }
		 & (#None()) { missing(site, t, pos, label, strict) }
	 }
}

// visible checks whether the current module can inspect a constructed value.
visible = (file : Int, site : #Node, type : #Node) <- (_ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> () {
	t = expand(type)
	t.form
	|> (_ : "choice" | "both" | "except") {
		visible(file, site, part(t, 0))
		@if(t.form == "except", (), visible(file, site, part(t, 1)))
	}
	 & (_ ? constructor(t)) {
		d = binding(t.binding).target
		m = modules.module(d.token.at.file)
		@if(m.id == file || m.path == "%" || access.open(m, d.name), (), {
			fail("3.14", site.token.at, "The keys of '" <> d.name <> "' are private.")
		})
	 }
	 & (_) { () }
}

order = (t : #Node) -> Int {
	t.rest |> (_ : "labels" | "others") { 2 } & (_ ? t.label != "") { 1 } & (_) { 0 }
}

add = (items : Array[#Node], item : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Array[#Node] {
	prior = item.label
		|> ("" ? item.rest == "single") { #None() }
		 & ("") { arrays.find_index(items, (t) { t.rest == item.rest }) }
		 & (_) { arrays.find_index(items, (t) { t.label == item.label }) }
	prior
	|> (#Some(i)) {
		value = @if(item.label != "", item, field(unite(arrays.at(items, i), item), rest = item.rest))
		arrays.set(items, i, value)
	}
	 & (#None()) {
		rank = order(item)
		arrays.find_index(items, (other) { order(other) > rank })
		|> (#None()) { arrays.append(items, arrays.of(item)) }
		 & (#Some(i)) { arrays.concat(arrays.of(arrays.take(items, i), arrays.of(item), arrays.skip(items, i))) }
	 }
}

spread = (items : Array[#Node], source : #Node, open : Bool) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	(result, _) = arrays.fold(source.parts, (items, open), ((before : Array[#Node], open : Bool), x) {
		adjusted = @if(x.rest == "labels" || x.rest == "others", {
			arrays.map(before, (prior) {
				@if(prior.label == "" || options.is_some(key(source, -1, prior.label)), prior, {
					later = @if(x.rest == "others", named("Any"), x)
					field(unite(prior, later), prior.label)
				})
			})
		}, before)
		after = open || x.rest == "positions" || x.rest == "others"
		element = @if(after && x.label == "" && x.rest == "single", field(x, rest = "positions"), x)
		(add(adjusted, element), after)
	})
	keys(result)
}

append = (set : #Node, item : #Node, value : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	@if(set.form == "choice", {
		unite(append(part(set, 0), item, value), append(part(set, 1), item, value))
	}, {
		open = arrays.exists(set.parts, (x) { x.rest == "positions" || x.rest == "others" })
		@if(item.rest == "single", {
			t = field(value, item.label, @if(open && item.label == "", "positions", "single"))
			keys(add(set.parts, t))
		}, {
			source = structure(value)
			reject = () -> Never { fail("4.13", item.token.at, "Cannot spread " <> describe(value) <> ".") }
			source.form
			|> ("choice") { unite(append(set, item, part(source, 0)), append(set, item, part(source, 1))) }
			 & ("except") { append(set, item, part(source, 0)) }
			 & ("both") {
				a = part(source, 0)
				b = part(source, 1)
				common = intersect(a, b)
				common.form
				|> (_ ? common.form != "both") { append(set, item, common) }
				 & (_ ? unknown(expand(a)) || atom(expand(a), "Data")) { append(set, item, b) }
				 & (_ ? unknown(expand(b)) || atom(expand(b), "Data")) { append(set, item, a) }
				 & (_) { reject() }
			 }
			 & (_ ? atom(source, "Array")) { keys(add(set.parts, field(arrays.at(source.arguments, 0), rest = "positions"))) }
			 & ("keys") { spread(set.parts, source, open) }
			 & (_ ? atom(source, "?")) { keys(add(set.parts, field(named("Any"), rest = "others"))) }
			 & (_) { reject() }
		})
	})
}

// infer_set checks items in evaluation order. A spread can change the next known position.
infer_set = (infer : Infer, c : #Context, x : #Node, expected : #Node) <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> #Node {
	(result, _) = arrays.fold(x.parts, (keys(), 0), ((before : #Node, pos : Int), item) {
		wanted = member(item, expected, pos, item.label)
		t = infer(c, item, wanted)
		@if(item.rest != "single", visible(c.file, item, t), ())
		set = append(before, item, t)
		next = item.rest
			|> (_ ? item.label != "") { pos }
			 & ("single") { pos + 1 }
			 & (_ ? set.form == "keys") { arrays.count(set.parts, (field) { field.label == "" && field.rest == "single" }) }
			 & (_) { pos }
		(set, next)
	})
	result
}
