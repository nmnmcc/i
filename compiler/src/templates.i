// SPDX-License-Identifier: GPL-3.0-or-later

// Turn a template into a value of #Syntax [7.2]. The constructors in this value refer to
// the predefined #Syntax and to arrays.of, even if a local declaration has the same name.

(
	compiler/access,
	(#Binding, #Bindings, binding) = compiler/bindings,
	(#Fault, fail) = compiler/faults,
	(#Module, #Modules) = compiler/modules,
	(#Tree, #Writing, list, names, text, tree) = compiler/quotation,
	(#Node, binary, node, part, synthetic) = compiler/syntax,
	compiler/tables,
	(#Token) = compiler/tokens,
)

(
	qualified,
	type_argument,
	freeze,
)

// qualified returns the spelling of a definition that a template can name from another module.
qualified = (b : #Binding) <- (_ : #Modules) -> Option[String] {
	path = modules.module(b.target.token.at.file).path
	@if(b.owner != 0 || path == "" || path == "%", #None(), #Some(b.target.name <> "~" <> path))
}

type_name = (x : #Node) <- (_ : #Modules, _ : #Bindings) -> Option[String] {
	@if(x.binding == 0, #None(), qualified(binding(x.binding)))
}

// Type syntax includes the definitions visible at the invocation. Record a definition
// before recursing into it so a recursive type appears exactly once.
type_argument = (m : #Module, x : #Node) <- (_ : #Modules, _ : #Bindings, _ : #Fail[#Fault]) -> #Tree {
	w = #Writing(..quotation.plain(), type_name = core.bound(type_name))
	seen = tables.table[Int, ()]()
	definitions = coroutines.collect((emit : (#Tree) -> ()) {
		visit = (t : #Node) -> () {
			@if(t.binding != 0 && not(seen.has(t.binding)), {
				b = binding(t.binding)
				from = modules.module(b.target.token.at.file)
				visible = b.constructor == 0 || from.id == m.id || from.path == "%" || access.open(from, b.target.name)
				@if(b.target.form == "define" && b.owner == 0 && visible, {
					seen.put(t.binding, ())
					body = part(b.target, 0)
					name = options.default_value(type_name(t), t.name)
					emit(tree("TypeDef", text(name), names(body.parameters), quotation.type(w, body, #False())))
					visit(body)
				}, ())
			}, ())
			arrays.each(t.parts, visit)
			arrays.each(t.arguments, visit)
			arrays.each(t.needs, visit)
		}
		visit(x)
	})
	tree("Type", quotation.type(w, x, #True()), list(definitions))
}

reference = (token : #Token, id : Int) <- (_ : #Bindings) -> #Node {
	#Node(..node("var", token, binding(id).target.name), binding = id)
}

string = (token : #Token, value : String) -> #Node {
	literal = show(value)
	node("literal", #Token(..token, kind = "string", text = literal), literal)
}

definition = (path : String, name : String) <- (_ : #Modules, _ : #Bindings) -> Int {
	modules.find(path) |> (#Some(m)) { bindings.lookup(access.scope_of(m), name) } & (#None()) { 0 }
}

// freeze builds the syntax value from calls and literals, retaining the insertions in
// order so the checker can check them against #Syntax.
freeze = (origin : #Node, value : #Tree, resolve : (#Node) -> #Node) <- (defs : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> #Node {
	token = origin.token
	syntax = definition("%", "#Syntax")
	array = definition("std/collections/arrays", "of")
	@if(syntax == 0 || array == 0, fail("7.1", token.at, "Templates require the definitions of #Syntax and arrays.of."), ())
	needs = tables.cell[List[#Node]](#Nil())
	lower = (item : #Tree) -> #Node {
		item.insert
		|> (#Some(x)) {
			result = resolve(x)
			needs.put(#Cons(result, needs.get()))
			result
		}
		 & (#None()) {
			children = node("keys", token, parts = arrays.map(item.children, lower))
			items = binary("call", token, reference(token, array), children)
			value = item.literal |> (#Some(t)) { node("literal", t, t.text) } & (#None()) { string(token, item.text) }
			args = node("keys", token, parts = arrays.of(string(token, item.kind), value, items))
			binary("call", token, reference(token, syntax), args)
		 }
	}
	body = lower(value)
	annotation = #Node(..synthetic("named", "#Syntax"), binding = syntax)
	#Node(
		..node("frozen", token, parts = arrays.of(body)),
		id         = @if(origin.id == 0, defs.fresh(), origin.id),
		annotation = #Some(annotation),
		needs      = lists.to_array(lists.reverse(needs.get())),
	)
}
