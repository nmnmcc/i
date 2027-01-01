// SPDX-License-Identifier: GPL-3.0-or-later

// Definitions and references in one compilation. A recursive reference stores the number
// of the declaration. It never embeds the value being defined in its own syntax tree.

(
	(#Place) = compiler/core,
	(#Fault, fail) = compiler/faults,
	(#Node) = compiler/syntax,
	(#Table, cell, counter, dense, table) = compiler/tables,
)

(
	#Binding(..),
	#Scope(..),
	#Unit(..),
	#Bindings(..),
	create,
	empty,
	nested,
	parameters,
	lookup,
	defined,
	binding,
	declare,
	import_name,
	update,
	mention,
	references,
	invalid,
	invalidate,
	globals,
)

// A #Binding describes one definition. A zero owner means that no function encloses it.
// Global and constructor numbers are assigned in declaration order [3.10, 4.2].
#Binding = (target = #Node, owner = Int, statement = Int, value = Option[#Node], global = Int, constructor = Int)

// A #Scope keeps type parameters separate from value names. Inner scopes share the maps
// of their parents. Keep the definition order as well for diagnostics and code generation.
#Scope = (
	names      = #Map[String, Int],
	order      = List[Int],
	outer      = List[#Map[String, Int]],
	parameters = Array[String],
	owner      = Int,
	top        = Bool,
)

// A #Unit has the top-level scope and body of a module after its declarations are known.
#Unit = (scope = #Scope, body = #Node, libraries = Array[String], state = "declared" | "active" | "done")

// A #Bindings service owns the definitions and the graph of references between statements.
// Keep separate records of an imported module and of each name imported without its alias.
#Bindings = (
	fresh            = () -> Int,
	observe          = Option[(#Place, String, Int) -> ()],
	next_global      = () -> Int,
	next_constructor = () -> Int,
	globals          = #State[List[Int]],
	definitions      = #Table[Int, #Binding],
	units            = #Table[Int, #Unit],
	empty_types      = #Table[Int, Bool],
	models           = #Table[Int, (Array[#Node], Array[Int])],
	exposed          = #Table[Int, Option[Array[String]]],
	groups           = #Table[Int, Array[Int]],
	used             = #Table[Int, ()],
	roots            = #Table[Int, ()],
	edges            = #Table[Int, List[Int]],
	binds            = #Table[Int, ()],
	imports          = #Table[#Place, ()],
	items            = #Table[(#Place, String), ()],
	invalid          = #Table[Int, ()],
	// By file: the files of the definitions that it refers to, and digests of the results of its compile-time calls.
	mentions = #Table[Int, #Set[Int]],
	expanded = #Table[Int, List[String]],
)

// create allocates independent definition tables and counters for a program.
create = (observe : Option[(#Place, String, Int) -> ()] = #None()) -> #Bindings {
	#Bindings(
		fresh            = counter(),
		observe          = observe,
		next_global      = counter(),
		next_constructor = counter(),
		globals          = cell[List[Int]](#Nil()),
		definitions      = dense(),
		units            = dense(),
		empty_types      = dense(),
		models           = dense(),
		exposed          = dense(),
		groups           = table(),
		used             = dense(),
		roots            = dense(),
		edges            = dense(),
		binds            = dense(),
		imports          = table(),
		items            = table(),
		invalid          = dense(),
		mentions         = table(),
		expanded         = table(),
	)
}

// empty is the top-level scope of a module before importing or declaring any names.
empty = () -> #Scope {
	#Scope(names = maps.empty(), order = #Nil(), outer = #Nil(), parameters = arrays.of(), owner = 0, top = #True())
}

// nested starts a local scope. A function supplies a new owner. A block inherits the old one.
nested = (scope : #Scope, owner : Int = 0) -> #Scope {
	#Scope(
		names      = maps.empty(),
		order      = #Nil(),
		outer      = #Cons(scope.names, scope.outer),
		parameters = scope.parameters,
		owner      = @if(owner == 0, scope.owner, owner),
		top        = #False(),
	)
}

// parameters introduces the type parameters of a function or a type.
parameters = (scope : #Scope, names : Array[String]) -> #Scope {
	@if(arrays.is_empty(names), scope, #Scope(..scope, parameters = arrays.distinct(arrays.append(names, scope.parameters))))
}

// lookup checks the innermost scope first. The caller supplies the implicit names.
lookup = (scope : #Scope, name : String) -> Int {
	search = (outer : List[#Map[String, Int]]) -> Int {
		outer
		|> (#Nil()) { 0 }
		 & (#Cons(names, rest)) { maps.get(names, name) |> (#Some(id)) { id } & (#None()) { search(rest) } }
	}
	maps.get(scope.names, name) |> (#Some(id)) { id } & (#None()) { search(scope.outer) }
}

// defined lists the declarations in this scope in source order.
defined = (scope : #Scope) -> Array[Int] { lists.to_array(lists.reverse(scope.order)) }

// binding reads the definition of a resolved reference.
binding = (id : Int) <- (defs : #Bindings) -> #Binding { defs.definitions.get(id) }

// import_name adds an existing definition to the scope of imports.
import_name = (scope : #Scope, name : String, id : Int) -> #Scope {
	#Scope(..scope, names = maps.insert(scope.names, name, id), order = #Cons(id, scope.order))
}

// declare adds the names bound by a pattern, a service, or a type definition.
declare = (scope : #Scope, x : #Node, statement : Int, value : Option[#Node] = #None()) <- (defs : #Bindings, _ : #Fail[#Fault]) -> #Scope {
	x.form
	|> ("keys") { arrays.fold(x.parts, scope, (before, item) { declare(before, item, statement) }) }
	 & (_ ? { x.form != "var" && x.form != "define" } || strings.starts_with(x.name, "_")) { scope }
	 & (_ ? maps.contains_key(scope.names, x.name)) { fail("3.10", x.token.at, "Repeated definition of '" <> x.name <> "'.") }
	 & (_) {
		nominal = x.form == "define" && strings.starts_with(x.name, "#")
		@if(nominal && arrays.at(x.parts, 0).form != "keys", fail("4.2", x.token.at, "A nominal type requires a set."), ())
		constructor = @if(nominal, defs.next_constructor(), 0)
		global = @if(nominal || { scope.top && x.form == "var" }, defs.next_global(), 0)
		@if(global == 0, (), defs.globals.put(#Cons(x.id, defs.globals.get())))
		@if(scope.top, defs.binds.put(statement, ()), ())
		defs.definitions.put(x.id, #Binding(
			target      = x,
			owner       = scope.owner,
			statement   = @if(scope.top, statement, 0),
			value       = value,
			global      = global,
			constructor = constructor,
		))
		import_name(scope, x.name, x.id)
	 }
}

// update replaces the unresolved syntax of an existing declaration.
update = (target : #Node, value : Option[#Node]) <- (defs : #Bindings) -> () {
	@if(defs.definitions.has(target.id), defs.definitions.put(target.id, #Binding(..binding(target.id), target = target, value = value)), ())
}

// mention records even a reference that a macro later discards.
mention = (file : Int, statement : Int, target : #Binding) <- (defs : #Bindings) -> () {
	id = target.target.id
	defs.used.put(id, ())
	files = options.default_value(defs.mentions.find(file), sets.empty())
	other = target.target.token.at.file
	@if(sets.contains(files, other), (), defs.mentions.put(file, sets.add(files, other)))
	@if(target.statement != 0 && statement != 0, defs.edges.put(statement, #Cons(id, references(statement))), ())
	@if(target.statement != 0 && statement == 0 && target.target.token.at.file == file, defs.roots.put(id, ()), ())
}

// references returns the targets mentioned by a top-level statement.
references = (statement : Int) <- (defs : #Bindings) -> List[Int] {
	options.default_value(defs.edges.find(statement), #Nil())
}

// invalid reports whether the statement or a definition it needs failed.
invalid = (statement : Int) <- (defs : #Bindings) -> Bool {
	defs.invalid.has(statement) || lists.exists(references(statement), (id) { defs.invalid.has(binding(id).statement) })
}

// invalidate suppresses follow-on errors in a definition that depends on a failed one.
invalidate = (statement : Int) <- (defs : #Bindings) -> () { defs.invalid.put(statement, ()) }

// globals lists the global variables and constructors in order of their numbers.
globals = () <- (defs : #Bindings) -> Array[Int] { lists.to_array(lists.reverse(defs.globals.get())) }
