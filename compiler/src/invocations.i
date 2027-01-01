// SPDX-License-Identifier: GPL-3.0-or-later

// Prepare compile-time calls [7.1]. A call keeps its lexical scope until the compiler
// has resolved the definitions on which it depends. The evaluator returns a tree.

(
	(#Context) = compiler/access,
	(#Binding, #Bindings, binding) = compiler/bindings,
	(#Fault, fail) = compiler/faults,
	(#Module, #Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	compiler/syntax/changes,
	(#Table, table) = compiler/tables,
	compiler/templates,
)

(
	Evaluate,
	#Call(..),
	#Calls(..),
	create,
	earlier,
	prepare,
	queue,
	replaced,
)

// Evaluate runs a checked invocation in its defining program. The Boolean selects
// a list of definitions instead of one expression.
Evaluate = ((#Module, #Node, Bool)) -> Result[#Node, #Fault]

// A #Call remembers where the result must be resolved.
#Call = (context = #Context, node = #Node, definitions = Bool)

// A #Calls records expansion order, active calls and completed replacements by node number.
#Calls = (
	evaluate = Evaluate,
	pending  = #Table[Int, #Call],
	order    = #Table[Int, List[Int]],
	active   = #Table[Int, ()],
	results  = #Table[Int, #Node],
)

// create starts a new expansion queue.
create = (evaluate : Evaluate) -> #Calls {
	#Calls(evaluate = evaluate, pending = table(), order = table(), active = table(), results = table())
}

// queue schedules an expression macro after the module's declarations have been resolved.
queue = (r : #Context, x : #Node) <- (calls : #Calls) -> () {
	calls.pending.put(x.id, #Call(context = r, node = x, definitions = #False()))
	before = options.default_value(calls.order.find(r.module.id), #Nil())
	calls.order.put(r.module.id, #Cons(x.id, before))
}

// earlier requires an invocation that adds definitions to use only earlier values.
earlier = (call : #Call, target : #Binding) <- (_ : #Fail[#Fault]) -> () {
	at = call.node.token.at
	site = target.target.token.at
	later = site.line > at.line || { site.line == at.line && site.column >= at.column }
	@if(call.definitions && site.file == at.file && options.is_some(target.value) && later, {
		fail("7.1", at, "'" <> target.target.name <> "' is defined after the compile-time call.")
	}, ())
}

takes_syntax = (item : #Node) -> Bool {
	annotation = @if(item.form == "var", item.annotation, #Some(item))
	annotation |> (#Some(t)) { { t.form == "named" || t.form == "keys" } && t.name == "#Syntax" } & (#None()) { #False() }
}

static_type = (t : #Node, parameters : Array[String]) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	local = arrays.contains(parameters, t.name) || { t.binding != 0 && binding(t.binding).owner != 0 }
	@if(t.form == "named" && local, fail("7.1", t.token.at, "The type '" <> t.name <> "' is not known at compile time."), ())
	check = (item : #Node) { static_type(item, parameters) }
	arrays.each(t.arguments, check)
	arrays.each(t.parts, check)
	arrays.each(t.needs, check)
}

parameter = (items : Array[#Node], position : Int, label : String) -> Option[#Node] {
	name = (item : #Node) -> String {
		key = item.label
			|> ("" ? item.parameter != "") { item.parameter }
			 & ("" ? item.form == "var") { item.name }
			 & (value) { value }
		@if(strings.starts_with(key, "_"), strings.skip(key, 1), key)
	}
	at = (i : Int, n : Int) -> Option[#Node] {
		arrays.get(items, i)
		|> (#None()) { #None() }
		 & (#Some(item) ? label != "") { @if(item.rest == "labels" || name(item) == label, #Some(item), at(i + 1, n)) }
		 & (#Some(item) ? item.label != "") { at(i + 1, n) }
		 & (#Some(item)) { @if(item.rest == "positions" || n == position, #Some(item), at(i + 1, n + 1)) }
	}
	at(0, 0)
}

// prepare quotes arguments according to the parameter they occupy, before resolving
// the remaining arguments in the caller's scope.
prepare = (call : #Call, quote : (#Node) -> #Node) <- (_ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> #Node {
	x = call.node
	target = binding(x.binding)
	fn = target.value
		|> (#Some(value) ? target.global != 0 && { value.form == "function" || value.form == "foreign" }) { value }
		 & (_) { fail("7.1", x.token.at, "A compile-time call requires a top-level function.") }
	earlier(call, target)
	annotation = target.target.annotation
	params = annotation
		|> (#Some(t) ? t.form == "arrow") { part(t, 0).parts }
		 & (_ ? fn.form == "function") { part(part(fn, 0), 0).parts }
		 & (_) { arrays.of() }
	generic = not(arrays.is_empty(fn.parameters)) || {
		annotation |> (#Some(t)) { not(arrays.is_empty(t.parameters)) } & (#None()) { #False() }
	}
	args = part(x, 0)
	(types, values) = @if(not(generic) && not(arrays.is_empty(x.arguments)), {
		@if(arrays.is_empty(params) || not(takes_syntax(arrays.at(params, 0))), {
			fail("7.1", x.token.at, "'" <> target.target.name <> "' does not take type syntax.")
		}, ())
		quoted = arrays.map(x.arguments, (t) {
			@if(t.form == "hole", fail("7.1", x.token.at, "Expected the syntax of a type."), ())
			templates.freeze(t, templates.type_argument(call.context.module, t), (item) { item })
		})
		(arrays.of(), arrays.append(quoted, args.parts))
	}, {
		arrays.each(x.arguments, (t) { static_type(t, call.context.scope.parameters) })
		(x.arguments, args.parts)
	})
	(_, reversed) = arrays.fold(values, (0, #Nil()), ((i : Int, before : List[#Node]), arg) {
		@if(arg.rest != "single", fail("7.1", arg.token.at, "A compile-time argument cannot be spread."), ())
		value = parameter(params, i, arg.label)
			|> (#Some(p) ? arg.form != "frozen" && takes_syntax(p)) { #Node(..quote(arg), label = arg.label) }
			 & (_) { arg }
		(@if(arg.label == "", i + 1, i), #Cons(value, before))
	})
	arguments = #Node(..args, parts = lists.to_array(lists.reverse(reversed)))
	#Node(..x, arguments = types, parts = arrays.of(arguments))
}

// replaced substitutes completed calls into a resolved tree. Also refresh the syntax
// held by definitions so a later compile-time call sees its predecessors' results.
replaced = (x : #Node) <- (calls : #Calls, _ : #Bindings) -> #Node {
	calls.results.find(x.id)
	|> (#Some(value)) { replaced(value) }
	 & (#None()) {
		after = changes.children(x, replaced)
		@if(after.form == "bind" && part(after, 0).form == "var", bindings.update(part(after, 0), #Some(part(after, 1))), ())
		after
	 }
}
