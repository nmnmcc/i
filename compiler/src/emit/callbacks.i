// SPDX-License-Identifier: GPL-3.0-or-later

// A fixed argument layout lets a call carry the identity of a function
// as well as its value. The identity chooses the code at compile time.
// The value still owns the captures and follows the usual calling convention.

(
	(#Bindings, binding) = compiler/bindings,
	(#Frame, #Generator, #Target, #Variant, fresh) = compiler/emit/storage,
	(#Node, part) = compiler/syntax,
)

(
	plain,
	callback,
	deferred,
	function,
	entry,
)

// plain means that a function has one branch that only names its parameters, and makes no functions or services.
plain = (fn : #Node) -> Bool {
	branch = part(fn, 0)
	keys = part(branch, 0)
	simple = (x : #Node) -> Bool {
		x.form != "function" && x.form != "foreign" && x.form != "provide" && options.is_none(x.guard) && options.is_none(x.fallback) && arrays.all(x.parts, simple)
	}
	named = arrays.length(fn.parts) == 1 && options.is_none(keys.guard) && arrays.all(keys.parts, (k) { k.form == "var" && k.rest == "single" && options.is_none(k.fallback) })
	named && simple(part(branch, 1))
}

// function follows aliases [3.11] and known arguments. A value supplied
// by an unknown caller still needs a call through its code table.
function = (f : #Frame, x : #Node) <- (_ : #Bindings) -> Option[#Node] {
	x.form
	|> (_ : "var" | "get" ? x.binding != 0) {
		maps.get(f.callbacks, x.binding)
		|> (#Some(fn)) { #Some(fn) }
		 & (#None()) { options.flat_map(binding(x.binding).value, (v) { function(f, v) }) }
	}
	 & (_ : "function" | "foreign") { #Some(x) }
	 & (_) { #None() }
}

// callback identifies a function parameter by its declared type.
callback = (key : #Node) -> Bool {
	key.annotation |> (#Some(a)) { a.form == "arrow" } & (#None()) { #False() }
}

// deferred means that direct calls can request all the entries they need.
// Keep the general entry for a function used as a value or by the host.
deferred = (t : #Target) <- (g : #Generator) -> Bool {
	{ t.higher || t.native != "" } && not(t.packed.get()) && t.binding != g.selection.run && not(g.selection.addressed.has(t.binding))
}

// entry declares a variant before it is needed, including by a recursive
// call that passes on the same function. Share it across all call sites.
entry = (f : #Frame, t : #Target, keys : #Node, slots : Array[Int]) <- (g : #Generator, _ : #Bindings) -> String {
	@if(not(t.higher) && not(deferred(t)), t.id, {
		known = @if(not(t.higher), arrays.of(), arrays.choose(arrays.indexed(keys.parts), ((i, arg)) {
			formal = arrays.at(t.layout.items, arrays.at(slots, i))
			@if(callback(formal), options.map(function(f, arg), (fn) { (formal.id, fn) }), #None())
		}))
		@if(arrays.is_empty(known) && not(deferred(t)), t.id, {
			callbacks = maps.from_array(known)
			key = (t.binding, arrays.map(maps.to_array(callbacks), ((id, fn)) { (id, fn.id) }))
			g.variants.find(key)
			|> (#Some(id)) { id }
			 & (#None()) {
				id = @if(arrays.is_empty(known), t.id, fresh(t.id <> "_direct"))
				g.variants.put(key, id)
				variant = #Variant(id = id, target = t, callbacks = callbacks)
				g.pending.put(#Cons(variant, g.pending.get()))
				g.declarations.add("static Entry " <> id <> ";\n")
				id
			 }
		})
	})
}
