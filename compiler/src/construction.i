// SPDX-License-Identifier: GPL-3.0-or-later

// Decide which values can be written as constants and which can be skipped
// when no one uses them. All other expressions keep their evaluation order [5.2].

(
	(#Bindings, binding) = compiler/bindings,
	(#Node, part) = compiler/syntax,
	compiler/typing,
)

(
	callee,
	fixed_function,
	kind,
	constant,
	skippable,
	local_function,
	positional,
)

// callee looks through a block that contributes no statements or coverage points.
callee = (call : #Node) -> #Node {
	unwrap = (fn : #Node) -> #Node {
		@if(fn.form == "block" && arrays.length(fn.parts) == 1 && fn.point == 0 && part(fn, 0).point == 0, unwrap(part(fn, 0)), fn)
	}
	unwrap(part(call, 0))
}

// fixed_function returns the code for a function whose value needs no environment
// at module scope. A constructor can also be used as a function.
fixed_function = (x : #Node) <- (_ : #Bindings) -> Option[#Node] {
	x.form
	|> ("function") { #Some(x) }
	 & (_ : "var" | "get" ? x.binding != 0 && binding(x.binding).global != 0) {
		b = binding(x.binding)
		@if(b.constructor != 0, #Some(b.target), options.filter(b.value, (v) { v.form == "function" || v.form == "foreign" }))
	 }
	 & (_) { #None() }
}

Kind = "evaluate" | "construct" | "constant"

// kind classifies the value of a tree of literals, names and constructor calls.
kind = (x : #Node, top : Bool) <- (_ : #Bindings) -> Kind {
	x.form
	|> (_ ? x.point != 0) { "evaluate" }
	 & (_ ? x.form == "literal" || { top && options.is_some(fixed_function(x)) }) { "constant" }
	 & ("function") { "construct" }
	 & (_ : "var" | "get" ? x.binding != 0) { "construct" }
	 & ("call") {
		fn = callee(x)
		@if({ fn.form == "var" || fn.form == "get" } && fn.binding != 0 && binding(fn.binding).constructor != 0, kind(part(x, 1), top), "evaluate")
	 }
	 & ("keys") {
		items = (i : Int, before : Kind) -> Kind {
			arrays.get(x.parts, i)
			|> (#None()) { before }
			 & (#Some(item) ? item.rest != "single") { "evaluate" }
			 & (#Some(item)) {
				kind(item, top)
				|> ("evaluate") { "evaluate" }
				 & ("construct") { items(i + 1, "construct") }
				 & ("constant") { items(i + 1, before) }
			 }
		}
		items(0, "constant")
	 }
	 & (_) { "evaluate" }
}

// Look through one call of a top-level factory. A guard, a parameter (even one
// with a default), or another statement can change the outcome.
factory = (x : #Node) <- (_ : #Bindings, _ : typing.#Typing) -> Option[#Node] {
	@if(x.form != "call" || not(arrays.is_empty(part(x, 1).parts)), #None(), {
		fn = callee(x)
		@if({ fn.form == "var" || fn.form == "get" } && fn.binding != 0 && binding(fn.binding).global != 0, {
			options.map(binding(fn.binding).value, typing.specialized)
			|> (#Some(v) ? v.form == "function" && arrays.length(v.parts) == 1) {
				b = part(v, 0)
				keys = part(b, 0)
				body = part(b, 1)
				plain = options.is_none(keys.guard) && arrays.is_empty(keys.parts) && body.form == "block" && arrays.length(body.parts) == 1
				@if(plain, #Some(part(body, 0)), #None())
			}
			 & (_) { #None() }
		}, #None())
	})
}

// constant recognizes a call that constructs a constant.
constant = (x : #Node) <- (_ : #Bindings, _ : typing.#Typing) -> Option[#Node] {
	options.filter(factory(x), (body) { kind(body, #False()) == "constant" })
}

// skippable tests whether constructing an unused service can have an effect.
skippable = (x : #Node) <- (_ : #Bindings, _ : typing.#Typing) -> Bool {
	kind(options.default_value(factory(x), x), #False()) != "evaluate"
}

// local_function identifies a definition whose closure can be built at the first use.
local_function = (s : #Node) <- (defs : #Bindings) -> Bool {
	@if(s.form == "bind" && part(s, 1).form == "function" && part(s, 0).form == "var", {
		defs.definitions.find(part(s, 0).id) |> (#Some(b)) { b.global == 0 } & (#None()) { #True() }
	}, #False())
}

// positional recognizes an argument list with a statically known number of services.
positional = (given : #Node) -> Bool {
	given.form == "keys" && arrays.all(given.parts, (item) { item.rest == "single" })
}
