// SPDX-License-Identifier: GPL-3.0-or-later

// Visibility and the uses of a module [3.10, 3.14]. Record a use before expansion so that
// a reference still counts when a macro leaves the corresponding code out of its result.

(
	(#Binding, #Bindings, #Scope, binding, defined, import_name) = compiler/bindings,
	(#Place) = compiler/core,
	(#Fault, #Faults, fail) = compiler/faults,
	(#Module, #Modules) = compiler/modules,
	(#Import, #Node, node, part) = compiler/syntax,
	(#Token) = compiler/tokens,
)

(
	#Context(..),
	implicit,
	exported,
	open,
	alias,
	scope_of,
	imports,
	record,
	check,
	exports,
	missing,
	unused,
)

// A #Context gives each occurrence the scope visible there and the top-level statement
// to which its references belong. A zero statement denotes an entry point or an export.
#Context = (module = #Module, scope = #Scope, statement = Int)

// implicit reports whether a module sees the prelude [4.15].
implicit = (m : #Module) -> Bool { m.path != "%" && not(strings.starts_with(m.path, "std/")) }

// exported tests for a name in the export list.
exported = (m : #Module, name : String) -> Bool { arrays.exists(m.tree.exports, (item) { item.name == name }) }

// open tests whether the constructor was exported with the type.
open = (m : #Module, name : String) -> Bool {
	arrays.exists(m.tree.exports, (item) { item.name == name && item.constructor })
}

// alias is the name before the '=' or the last component of the imported path.
alias = (item : #Import) -> String {
	item.alias |> (#Some(name)) { name } & (#None()) { paths.name(item.path) }
}

// scope_of returns a module's declarations and the names it imported.
scope_of = (m : #Module) <- (defs : #Bindings) -> #Scope { defs.units.get(m.id).scope }

invalid = (at : #Place, name : String) <- (defs : #Bindings) -> Int {
	id = defs.fresh()
	target = #Node(..node("var", #Token(kind = "name", text = name, at = at, close = 0), name), id = id)
	defs.definitions.put(id, #Binding(target = target, owner = 0, statement = 0, value = #None(), global = 0, constructor = 0))
	bindings.invalidate(id)
	id
}

imported = (item : #Import, at : #Place, name : String) <- (_ : #Modules, _ : #Bindings, _ : #Faults, _ : #Fail[#Fault]) -> Int {
	modules.find(item.path)
	|> (#None()) { invalid(at, name) }
	 & (#Some(m)) {
		id = bindings.lookup(scope_of(m), name)
		@if(id != 0 && exported(m, name), id, {
			@if(m.damaged && exported(m, name), (), faults.report("3.14", at, "No export '" <> name <> "' in " <> item.path <> "."))
			invalid(at, name)
		})
	 }
}

// imports adds the unqualified imports outside the layer of local declarations.
imports = (m : #Module, scope : #Scope) <- (_ : #Modules, _ : #Bindings, _ : #Faults, _ : #Fail[#Fault]) -> #Scope {
	from = arrays.fold(m.tree.imports, bindings.empty(), (before, item) {
		arrays.fold(item.names, before, (current, (at, name)) {
			id = imported(item, at, name)
			@if(maps.contains_key(current.names, name), {
				faults.report("3.14", at, "Repeated import of '" <> name <> "'.")
				current
			}, import_name(current, name, id))
		})
	})
	#Scope(..scope, outer = #Cons(from.names, scope.outer))
}

// record remembers a reference to an imported name, including a possible re-export.
record = (r : #Context, target : #Binding, name : String, construct : Bool, site : #Place) <- (
	defs : #Bindings,
	_    : #Modules,
	_    : #Fail[#Fault],
) -> () {
	bindings.mention(r.module.id, r.statement, target)
	options.each(defs.observe, (observe) { observe(site, name, target.target.id) })
	@if(target.target.token.at.file == r.module.id || name != target.target.name, (), {
		arrays.each(r.module.tree.imports, (item) {
			@if(arrays.exists(item.names, (pair) { pair.1 == name }), {
				defs.items.put((item.at, name), ())
				@if(construct, {
					source = options.or_panic(modules.find(item.path))
					@if(open(source, name), (), fail("3.14", site, "The constructor of '" <> name <> "' is private."))
				}, ())
			}, ())
		})
	})
}

// check verifies a resolved occurrence. Only the host can construct the compiler and
// foreign services, even in a module that can name their types.
check = (r : #Context, site : #Node, name : String, construct : Bool, id : Int) <- (
	defs : #Bindings,
	_    : #Modules,
	_    : #Fail[#Fault],
) -> Int {
	at = site.token.at
	@if(id == 0 && site.form == "macro", fail("7.1", at, "Undefined macro '" <> name <> "'."), ())
	@if(id == 0, fail("3.10", at, "The name '" <> name <> "' is not defined."), ())
	@if(defs.invalid.has(id), faults.give_up(at), ())
	target = binding(id)
	@if(construct, {
		from = modules.module(target.target.token.at.file)
		host = r.module.path == "%" || r.module.path == "std/host"
		key = target.target.name
		@if(from.path == "%" && not(host) && { key == "#Compiler" || key == "#Foreign" }, {
			fail(@if(key == "#Compiler", "3.10", "5.1"), at, "Only the host can make " <> key <> ".")
		}, ())
		@if(target.constructor == 0, fail("3.10", at, "'" <> name <> "' is not a constructor."), ())
		@if(from.id != r.module.id && from.path != "%" && not(open(from, key)), fail("3.14", at, "The constructor of '" <> name <> "' is private."), ())
	}, ())
	record(r, target, name, construct, at)
	id
}

// exports checks both direct exports and names imported from other modules.
exports = (m : #Module) <- (defs : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> () {
	unit = defs.units.get(m.id)
	r = #Context(module = m, scope = unit.scope, statement = 0)
	arrays.each(m.tree.exports, (item) {
		id = bindings.lookup(unit.scope, item.name)
		@if(id == 0, {
			@if(m.damaged, (), fail("3.14", unit.body.token.at, "Undefined export '" <> item.name <> "'."))
		}, {
			target = binding(id)
			@if(item.constructor && target.constructor == 0, fail("3.14", target.target.token.at, "Only a nominal type has a constructor to export."), ())
			record(r, target, item.name, item.constructor, unit.body.token.at)
		})
	})
}

// missing points to a service operation when the module exports a type that has it.
missing = (site : #Node, alias : String, m : #Module, name : String) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Never {
	at = site.token.at
	place = @if(site.form == "get" && at.column > 1, #Place(..at, column = at.column - 1), at)
	services = arrays.choose(defined(scope_of(m)), (id) {
		def = binding(id)
		@if(def.constructor == 0 || not(exported(m, def.target.name)), #None(), {
			operation = arrays.find(part(def.target, 0).parts, (item) { item.label == name && item.rest == "single" })
			operation
			|> (#Some(item) ? item.form == "arrow" || item.form == "both") { #Some(def.target.name) }
			 & (_) { #None() }
		})
	})
	hint = arrays.first(services)
		|> (#None()) { "" }
		 & (#Some(first)) {
			all = strings.join(services, "' and of '")
			" It is a function of '" <> all <> "'. Name the service in the function that uses it, as in '<- (" <> alias <> " : " <> first <> ")'."
		 }
	fail("3.14", place, "The module '" <> alias <> "' does not export '" <> name <> "'." <> hint)
}

// Mark from roots instead of counting incoming edges. A cycle of unused functions has no root.
mark = (id : Int, seen : #Set[Int]) <- (defs : #Bindings) -> #Set[Int] {
	@if(id == 0 || sets.contains(seen, id), seen, {
		lists.fold(bindings.references(id), sets.add(seen, id), (before, target) {
			defs.roots.put(target, ())
			mark(binding(target).statement, before)
		})
	})
}

foreign = (b : #Binding) -> Bool { b.value |> (#Some(x)) { x.form == "foreign" } & (#None()) { #False() } }

// unused reports an unused import or a private definition with no path from a root.
unused = (m : #Module) <- (defs : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> () {
	arrays.each(m.tree.imports, (item) {
		used = defs.imports.has(item.at) || arrays.exists(item.names, (pair) { defs.items.has((item.at, pair.1)) })
		@if(used, (), fail("3.14", item.at, "Nothing from '" <> item.path <> "' is used."))
		arrays.each(item.names, ((_, name)) {
			@if(defs.items.has((item.at, name)), (), fail("3.14", item.at, "'" <> name <> "' is imported and never used."))
		})
	})
	@if(m.path == "", (), {
		unit = defs.units.get(m.id)
		items = defined(unit.scope)
		entry = options.map(modules.main(), (main) { main.id }) == #Some(m.id)
		seen = arrays.fold(items, sets.empty[Int](), (before, id) {
			b = binding(id)
			name = b.target.name
			@if(defs.roots.has(id) || { entry && name == "main" } || name == "to_source" || foreign(b), {
				defs.roots.put(id, ())
				mark(b.statement, before)
			}, before)
		})
		_ = arrays.fold(unit.body.parts, seen, (before, s) { @if(defs.binds.has(s.id), before, mark(s.id, before)) })
		arrays.each(items, (id) {
			x = binding(id).target
			@if(defs.roots.has(id) || x.generated, (), fail("3.14", x.token.at, "'" <> x.name <> "' is neither exported nor used."))
		})
	})
}
