// SPDX-License-Identifier: GPL-3.0-or-later

// A type checking pass stores its answers by occurrence. Expressions in different
// copies of an overload can then choose different operations on the same source line.

(
	compiler/access,
	compiler/algebra,
	(#Bindings, binding, lookup) = compiler/bindings,
	(#Fault) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part, synthetic) = compiler/syntax,
	(#Table, cell, dense, table) = compiler/tables,
	compiler/types,
)

(
	#Typing(..),
	#Context(..),
	Infer,
	create,
	context,
	inner,
	add,
	none,
	known,
	save,
	inferred,
	specialized,
	foundation,
	position_names,
	unused,
)

// A #Typing owns the type of each occurrence, the specialized branches and the
// decisions the emitter can take directly from type checking.
#Typing = (
	types      = #Table[Int, #Node],
	branches   = #Table[Int, Array[#Node]],
	numeric    = #Table[Int, "int" | "float"],
	exhaustive = #Table[Int, ()],
	// By pattern: the type of the values that come to it.
	subjects  = #Table[Int, #Node],
	checking  = #Table[Int, ()],
	estimated = #Table[Int, ()],
	unused    = #State[Option[#Node]],
	// By file: the interface of a module, and whether only the types of its definitions are known, from an earlier check.
	interfaces = #Table[Int, String],
	recorded   = #Table[Int, ()],
)

// A #Context collects the needs of the innermost function or provision. The inputs
// of enclosing functions determine exclusions on service parameters.
#Context = (file = Int, needs = #State[Array[#Node]], inputs = List[#Node], estimating = Bool)

// Infer checks an expression in context. The last argument gives the expected type.
Infer = (#Context, #Node, #Node) <- (#Bindings, #Modules, #Typing, #Fail[#Fault]) -> #Node

// create starts a pass with no answers.
create = () -> #Typing {
	#Typing(types = dense(), branches = dense(), numeric = dense(), exhaustive = dense(), subjects = dense(), checking = dense(), estimated = dense(), interfaces = table(), recorded = table(), unused = cell(#None()))
}

// context starts a top-level statement.
context = (file : Int) -> #Context { #Context(file = file, needs = cell(arrays.of()), inputs = #Nil(), estimating = #False()) }

// inner starts a function or provision with no needs of its own.
inner = (outer : #Context) -> #Context { #Context(..outer, needs = cell(arrays.of())) }

// add records a service used by an expression.
add = (c : #Context, service : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	c.needs.put(algebra.need(c.needs.get(), service))
}

// none stands for the absence of an expected type or an inapplicable branch.
none = synthetic("hole", "")

// known distinguishes an available type from a hole in the syntax.
known = (type : #Node) -> Bool { type.form != "hole" }

// save records an inferred type and returns it to the caller.
save = (x : #Node, type : #Node) <- (pass : #Typing) -> #Node {
	@if(x.id == 0, (), pass.types.put(x.id, type))
	type
}

// inferred returns a hole for a node that does not carry a type.
inferred = (x : #Node) <- (pass : #Typing) -> #Node {
	options.default_value(pass.types.find(x.id), none)
}

// specialized returns the branches that the emitter should compile.
specialized = (fn : #Node) <- (pass : #Typing) -> #Node {
	pass.branches.find(fn.id) |> (#Some(branches)) { #Node(..fn, parts = branches) } & (#None()) { fn }
}

// foundation names a predefined type by its definition, even in a scope that shadows it.
foundation = (name : String) <- (_ : #Bindings, _ : #Modules) -> #Node {
	m = options.or_panic(modules.find("%"))
	types.reference(binding(lookup(access.scope_of(m), name)).target)
}

positional = (item : #Node) -> Bool { item.rest == "single" && item.label == "" }

parameter = (item : #Node) -> String {
	name = @if(item.form == "var", item.name, item.parameter)
	@if(strings.starts_with(name, "_"), strings.skip(name, 1), name)
}

// position_names keeps an unambiguous name assigned to a position by the branches.
// A remaining-label parameter takes all other names [4.16].
position_names = (x : #Node) -> Array[String] {
	rows = @if(x.form == "function", arrays.map(x.parts, (branch) { part(branch, 0) }), arrays.of(x))
	open = arrays.exists(rows, (row) { arrays.exists(row.parts, (item) { item.rest == "labels" }) })
	@if(open, arrays.of(), {
		values = arrays.map(rows, (row) { arrays.map(arrays.filter(row.parts, positional), parameter) })
		size = arrays.fold(values, 0, (n, row) { @if(arrays.length(row) > n, arrays.length(row), n) })
		names = arrays.init(size, (i) {
			found = arrays.choose(values, (row) { arrays.get(row, i) })
			used = arrays.distinct(arrays.filter(found, (name) { name != "" }))
			@if(arrays.length(used) == 1, arrays.at(used, 0), "")
		})
		arrays.map(names, (name) { @if(arrays.count(names, (other) { name == other }) == 1, name, "") })
	})
}

// unused remembers the first unused local name. Other errors take precedence.
unused = (pat : #Node) <- (pass : #Typing, defs : #Bindings) -> () {
	@if(options.is_some(pass.unused.get()), (), {
		@if(pat.form == "var" && not(strings.starts_with(pat.name, "_")) && not(defs.used.has(pat.id)) && not(pat.generated), {
			pass.unused.put(#Some(pat))
		}, arrays.each(pat.parts, unused))
	})
}
