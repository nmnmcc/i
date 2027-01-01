// SPDX-License-Identifier: GPL-3.0-or-later

// A fixed argument layout lets a call carry the identity of a function
// as well as its value. The identity chooses the code at compile time.
// The value still owns the captures and follows the usual calling convention.

(
	(#Bindings, binding) = compiler/bindings,
	(#Frame, #Generator, #Target, #Variant, fresh) = compiler/emit/storage,
	(#Node, part) = compiler/syntax,
	compiler/tables,
)

(
	last_reads,
	callback,
	deferred,
	function,
	entry,
)

// last_reads finds the final references to plain parameters. A branch
// with a guard can retry. A local closure can outlive its caller. In
// either case, keep the original references in the frame.
last_reads = (fn : #Node) -> Option[#Map[Int, ()]] {
	branch = part(fn, 0)
	keys = part(branch, 0)
	simple = (x : #Node) -> Bool {
		x.form != "function" && x.form != "foreign" && x.form != "provide" && options.is_none(x.guard) && options.is_none(x.fallback) && arrays.all(x.parts, simple)
	}
	plain = arrays.length(fn.parts) == 1 && options.is_none(keys.guard) && arrays.all(keys.parts, (k) { k.form == "var" && k.rest == "single" && options.is_none(k.fallback) })
	body = part(branch, 1)
	@if(plain && simple(body), {
		last = tables.table[Int, ()]()
		// Walk against evaluation order. Only one arm runs, so a read in
		// each arm may independently consume the same parameter.
		before = (x : #Node, later : #Map[Int, ()]) -> #Map[Int, ()] {
			x.form
			|> ("var" ? x.binding != 0 && arrays.exists(keys.parts, (k) { k.id == x.binding })) {
				@if(x.id != 0 && not(maps.contains_key(later, x.binding)), last.put(x.id, ()), ())
				maps.insert(later, x.binding, ())
			}
			 & ("macro" ? x.name == "if" && arrays.length(part(x, 0).parts) == 3) {
				args = part(x, 0)
				arms = maps.union(before(part(args, 1), later), before(part(args, 2), later))
				before(part(args, 0), arms)
			 }
			 & (_) { arrays.fold_back(x.parts, later, (live, item) { before(item, live) }) }
		}
		_ = before(body, maps.empty())
		#Some(last.read())
	}, #None())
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
