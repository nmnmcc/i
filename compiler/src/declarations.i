// SPDX-License-Identifier: GPL-3.0-or-later

// Declare every name in a block before resolving its values [3.10]. The order in which
// a value may be evaluated is checked separately [3.11].

(
	(#Bindings, #Scope, #Unit, declare) = compiler/bindings,
	compiler/externals,
	(#Fault) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(numbered) = compiler/syntax/changes,
)

(
	block,
	loaded,
)

// A local type closes over parameters of the enclosing function. A parameter of its own
// with the same name shadows the outer parameter [4.2].
definition = (scope : #Scope, x : #Node) -> #Node {
	@if(scope.owner == 0, x, {
		written = part(x, 0).parameters
		captured = arrays.filter(scope.parameters, (name) { not(arrays.contains(written, name)) })
		#Node(..x, parameters = captured)
	})
}

statement = (scope : #Scope, x : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> (#Scope, #Node, Array[String]) {
	x.form
	|> ("define") {
		target = definition(scope, x)
		(declare(scope, target, x.id), target, arrays.of())
	}
	 & ("bind") {
		right = part(x, 1)
		external = scope.top && right.form == "macro" && right.name == "extern"
		(item, libraries) = @if(external, externals.declaration(x), (x, arrays.of()))
		target = part(item, 0)
		value = part(item, 1)
		named = target.form == "var" && not(strings.starts_with(target.name, "_"))
		function = named && { value.form == "function" || value.form == "foreign" }
		bound = @if(function, #Node(..value, binding = target.id), value)
		after = declare(scope, target, x.id, @if(named, #Some(bound), #None()))
		(after, @if(function, #Node(..item, parts = arrays.of(target, bound)), item), libraries)
	 }
	 & (_) { (scope, x, arrays.of()) }
}

// block introduces names into 'scope', retaining each requested library just once.
block = (scope : #Scope, body : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> (#Scope, #Node, Array[String]) {
	(after, reversed, libraries) = arrays.fold(body.parts, (scope, #Nil(), arrays.of()), (
		(before : #Scope, items : List[#Node], libraries : Array[String]),
		x,
	) {
		(next, item, required) = statement(before, x)
		all = @if(arrays.is_empty(required), libraries, arrays.distinct(arrays.append(libraries, required)))
		(next, #Cons(item, items), all)
	})
	(after, #Node(..body, parts = lists.to_array(lists.reverse(reversed))), libraries)
}

// loaded adds the declarations of all new modules, including implicit imports. A template in
// std/core can already refer to arrays.of while arrays is waiting for core.
loaded = () <- (defs : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> () {
	arrays.each(modules.order(), (m) {
		@if(defs.units.has(m.id), (), {
			body = numbered(m.tree.body, defs.fresh)
			(scope, declared, libraries) = block(bindings.empty(), body)
			defs.units.put(m.id, #Unit(scope = scope, body = declared, libraries = libraries, state = "declared"))
		})
	})
}
