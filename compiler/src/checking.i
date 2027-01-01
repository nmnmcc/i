// SPDX-License-Identifier: GPL-3.0-or-later

// Check a resolved project. Keep errors at top-level declarations independent,
// then verify the entry points against the signatures of their service providers.

(
	compiler/access,
	(fits) = compiler/algebra,
	(#Bindings, binding, defined, lookup) = compiler/bindings,
	(#Fault, #Faults, fail) = compiler/faults,
	compiler/inference,
	(#Store) = compiler/interfaces,
	(#Module, #Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(atom, combine, describe, expand, keys, named) = compiler/types,
	(#Typing, context, inferred, none) = compiler/typing,
	compiler/validation,
)

(
	check,
	complete,
	top,
	call,
	types_of,
)

services = (target : #Node, fn : #Node, path : String, name : String, index : Int, rule : String) <- (_ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> () {
	id = modules.find(path) |> (#Some(m)) { lookup(access.scope_of(m), name) } & (#None()) { 0 }
	provider = @if(id == 0, #None(), binding(id).value)
	input = provider
		|> (#Some(value) ? value.form == "function") { part(part(value, 0), 0) }
		 & (_) { fail(rule, target.token.at, "Missing service provider '" <> name <> "'.") }
	t = arrays.get(input.parts, index) |> options.flat_map((item) { item.annotation })
	body = expand(options.default_value(t, none))
	@if(body.form != "arrow", fail(rule, binding(id).target.token.at, "Invalid provider '" <> name <> "'."), ())
	arrays.each(fn.needs, (service) {
		supplied = arrays.exists(body.needs, (have) { service.binding != 0 && have.binding == service.binding })
		@if(supplied, (), fail(rule, target.token.at, "'" <> target.name <> "' cannot need " <> describe(service) <> "."))
	})
}

tests = () <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> () {
	arrays.each(modules.tests(), (m) {
		arrays.each(m.tree.exports, (item) {
			target = binding(lookup(access.scope_of(m), item.name)).target
			fn = expand(inferred(target))
			@if(fn.form != "arrow" || not(arrays.is_empty(part(fn, 0).parts)) || not(fits(part(fn, 1), keys())), {
				fail("5.7", target.token.at, "A test must be a function from () to ().")
			}, ())
			services(target, fn, "std/testing", "case", 2, "5.7")
		})
	})
}

entry = () <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> () {
	options.each(modules.main(), (m) {
		id = lookup(access.scope_of(m), "main")
		@if(id == 0, (), {
			target = binding(id).target
			fn = expand(inferred(target))
			@if(fn.form != "arrow" || not(arrays.is_empty(part(fn, 0).parts)), {
				fail("5.1", target.token.at, "'main' must be a function without parameters.")
			}, ())
			result = part(fn, 1)
			@if(fits(result, combine("choice", keys(), named("Int"))), (), {
				fail("5.1", target.token.at, "'main' must return () or Int, found " <> describe(result) <> ".")
			})
			services(target, fn, "std/host", "run", 0, "5.1")
		})
	})
}

// top checks a top-level statement, including a definition required during expansion.
top = (file : Int, s : #Node) <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> () {
	c = context(file)
	inference.statement(c, s, #True())
	options.each(arrays.first(c.needs.get()), (t) {
		fail("4.14", s.token.at, "A top-level binding cannot need " <> describe(t) <> ".")
	})
}

unit = (m : #Module) <- (defs : #Bindings, _ : #Modules, _ : #Typing, _ : #Faults, _ : #Fail[#Fault]) -> () {
	u = defs.units.get(m.id)
	validation.unit(m.id, u)
	arrays.each(u.body.parts, (s) {
		@if(faults.count() != 0 && bindings.invalid(s.id), bindings.invalidate(s.id), {
			faults.attempt(() { top(m.id, s) }, () { bindings.invalidate(s.id) })
		})
	})
}

// A fault in any module keeps the later ones out of the store: it could be theirs.
reuse = (store : #Store, m : #Module) <- (_ : #Bindings, _ : #Modules, pass : #Typing, _ : #Faults, _ : #Fail[#Fault]) -> () {
	key = interfaces.key(m)
	@if(key == "", #None(), store.find(key))
	|> (#Some(record)) {
		interfaces.load(record, m)
		pass.recorded.put(m.id, ())
	}
	 & (#None()) {
		unit(m)
		sound = key != "" && faults.count() == 0 && options.is_none(pass.unused.get())
		@if(sound, interfaces.save(store, key, m), ())
	 }
}

// complete checks the bodies of a module if only the types of its definitions are known.
complete = (m : #Module) <- (_ : #Bindings, _ : #Modules, pass : #Typing) -> () {
	@if(pass.recorded.has(m.id), {
		pass.recorded.remove(m.id)
		_ = faults.run(() { catch(() { unit(m) }) })
		()
	}, ())
}

// check records types and lowering decisions for all resolved modules. With a store, it skips the bodies of the modules
// that it knows to be valid. The emitter needs them, so only a caller that emits nothing can supply a store.
check = (store : Option[#Store] = #None()) <- (defs : #Bindings, _ : #Modules, pass : #Typing, _ : #Faults, _ : #Fail[#Fault]) -> () {
	arrays.each(modules.order(), (m) {
		@if(defs.units.get(m.id).state != "declared", {
			store |> (#Some(known)) { reuse(known, m) } & (#None()) { unit(m) }
		}, ())
	})
	@if(faults.count() == 0, {
		tests()
		entry()
		options.each(pass.unused.get(), (pat) { fail("3.10", pat.token.at, "Unused name '" <> pat.name <> "'.") })
		arrays.each(modules.order(), (m) {
			special = m.path == "std/prelude" || m.path == "%" || m.path == "std/$runner"
			@if(not(special) && defs.units.get(m.id).state != "declared", access.unused(m), ())
		})
	}, ())
}

// call checks the invocation of a macro with just the services available during expansion.
call = (file : Int, x : #Node) <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> #Node {
	c = context(file)
	t = inference.infer(c, x, none)
	arrays.each(c.needs.get(), (item) {
		@if(atom(item, "#Files") || atom(item, "#Fail") || atom(item, "#Compiler"), (), {
			fail("7.1", x.token.at, "A compile-time call cannot need " <> describe(item) <> ".")
		})
	})
	t
}

// types_of lists the types of user definitions in the order used by 'i types'.
types_of = () <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> Array[String] {
	arrays.flat_map(modules.order(), (m) {
		@if(not(access.implicit(m)), arrays.of(), {
			prefix = @if(m.path == "", "", m.path <> ".")
			arrays.choose(defined(access.scope_of(m)), (id) {
				target = binding(id).target
				@if(target.form == "var", #Some(prefix <> target.name <> " : " <> describe(inferred(target))), #None())
			})
		})
	})
}
