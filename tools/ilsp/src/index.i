// SPDX-License-Identifier: GPL-3.0-or-later

// An occurrence may be in the written tree, the result of expansion, or
// both. Keep the most precise binding for each position in the document.

(
	compiler/access,
	(#Bindings, binding) = compiler/bindings,
	(#Place) = compiler/core,
	(#Module, #Modules) = compiler/modules,
	(#Import, #Node, node, part) = compiler/syntax,
	(#Table, cell, table) = compiler/tables,
	(#Token) = compiler/tokens,
	(#Typing, inferred, known, none) = compiler/typing,
	(#File, #Index, #Use, Kind, compare, line, move) = ilsp/sources,
	(kind, local, member) = ilsp/symbols,
)

(
	Mentions,
	collect,
)

// Mentions includes references in a template or a macro argument that
// no longer occurs in the checked program.
Mentions = #Table[Int, List[(#Place, String, Int)]]

#Writer = (
	file    = #File,
	aliases = #Table[String, #Node],
	owners  = #Table[Int, #Place],
	uses    = #State[List[#Use]],
	calls   = #State[List[#Node]],
)

word = (u : Int) -> Bool {
	{ u >= 48 && u <= 57 } || u == 95 || { u >= 65 && u <= 90 } || { u >= 97 && u <= 122 }
}

// Skip the @ of a macro and discard names invented by an expansion.
record = (p : #Place, name : String, target : #Node, category : Kind, declaration : Bool, expression : #Node = none) <- (w : #Writer) -> () {
	@if(p.file != w.file.module.id || p.line < 1 || p.column < 1 || name == "", (), {
		text = line(w.file, p.line)
		at = @if(strings.slice(text, p.column - 1, 1) == "@", move(p, 1), p)
		n = strings.length(name)
		last = at.column - 1 + n
		@if(strings.slice(text, at.column - 1, n) == name && { last >= strings.length(text) || not(word(strings.code_at(text, last))) }, {
			u = #Use(at = at, name = name, target = target, expression = expression, kind = category, declaration = declaration)
			w.uses.put(#Cons(u, w.uses.get()))
		}, ())
	})
}

imports = (m : #Module, implicit : Bool) <- (w : #Writer, _ : #Bindings, _ : #Modules, _ : #Typing) -> () {
	arrays.each(m.tree.imports, (item : #Import) {
		source = modules.find(item.path)
		@if(implicit, (), options.each(source, (owner) {
			arrays.each(item.names, ((at, name)) {
				target = local(owner, name)
				@if(known(target), record(at, name, target, kind(target), #False()), ())
			})
		}))
		alias = access.alias(item)
		@if(w.aliases.has(alias), (), {
			place = @if(options.is_some(item.alias), item.at, move(item.path_at, strings.length(item.path) - strings.length(alias)))
			token = #Token(kind = "name", at = place, text = item.path, close = 0)
			target = node("input", token, alias)
			w.aliases.put(alias, target)
			@if(implicit, (), record(place, alias, target, "namespace", #True()))
		})
	})
}

mention = (site : #Place, full : String, target : #Node) <- (w : #Writer, _ : #Bindings, _ : #Typing) -> () {
	text = line(w.file, site.line)
	at = @if(strings.slice(text, site.column - 1, 1) == "@", move(site, 1), site)
	name = strings.index_of(full, "~") |> (#Some(end)) { strings.take(full, end) } & (#None()) { full }
	strings.index_of(name, ".")
	|> (#Some(dot)) {
		prefix = strings.take(name, dot)
		start = @if(strings.slice(text, at.column - 1, dot + 1) == prefix <> ".", at, move(at, -dot - 1))
		options.each(w.aliases.find(prefix), (alias) { record(start, prefix, alias, "namespace", #False()) })
		record(move(start, dot + 1), strings.skip(name, dot + 1), target, kind(target), #False())
	}
	 & (#None()) { record(at, name, target, kind(target), #False()) }
}

fields = (x : #Node) <- (_ : #Writer, _ : #Bindings) -> () {
	constructor = @if(x.binding != 0, part(binding(x.binding).target, 0), none)
	arrays.each(x.parts, (item) {
		options.each(item.spelling.key, (at) {
			name = @if(item.label == "", item.parameter, item.label)
			target = @if(known(constructor), member(constructor, name), item)
			record(at, name, target, "property", not(known(constructor)), item)
		})
	})
}

call = (x : #Node) <- (w : #Writer, _ : #Bindings, _ : #Typing) -> () {
	w.calls.put(#Cons(x, w.calls.get()))
	fn = part(x, 0)
	args = part(x, 1)
	@if(arrays.exists(args.parts, (item) { item.label != "" }), {
		f = symbols.expand(inferred(fn))
		input = f.form
			|> (_ ? fn.binding != 0 && binding(fn.binding).constructor != 0) { part(binding(fn.binding).target, 0) }
			 & ("arrow") { part(f, 0) }
			 & (_) { none }
		arrays.each(args.parts, (item) {
			options.each(item.spelling.key, (at) {
				name = item.label
				field = member(input, name)
				target = @if(known(field) || fn.binding == 0, field, {
					binding(fn.binding).value
					|> (#Some(value) ? value.form == "function") {
						pattern = part(part(value, 0), 0)
						options.default_value(arrays.find(pattern.parts, (p) { p.name == name || p.label == name }), none)
					}
					 & (_) { none }
				})
				@if(known(target), record(at, name, target, "property", #False(), item), ())
			})
		})
	}, ())
}

walk = (x : #Node, outer : #Map[String, #Node]) <- (w : #Writer, defs : #Bindings, _ : #Typing) -> () {
	at = x.token.at
	variables = arrays.fold(x.spelling.variables, outer, (before, t) {
		target = node("named", t, t.text)
		record(t.at, t.text, target, "type", #True())
		maps.insert(before, t.text, target)
	})
	child = (item : #Node) { walk(item, variables) }
	options.each(x.spelling.applied, child)
	x.form
	|> ("frozen") { arrays.each(x.needs, child) }
	 & (_) {
		x.form
		|> (_ : "var" | "define" ? x.binding == 0 && defs.definitions.has(x.id)) {
			target = binding(x.id).target
			record(at, x.name, target, kind(target), #True(), x)
		}
		 & ("var" ? strings.starts_with(x.name, "_") && x.name != "_") { record(at, x.name, x, "parameter", #True(), x) }
		 & ("var" ? x.binding == 0 && x.name != "_") {
			target = local(w.file.module, x.name)
			declared = target.generated && target.token.at.line == at.line
			record(at, x.name, @if(declared, target, none), "variable", declared, x)
		 }
		 & ("foreign") { record(at, "extern", none, "function", #False(), x) }
		 & ("named" ? x.binding == 0) {
			name = @if(x.token.text == "ByteSequence", x.token.text, x.name)
			record(at, name, maps.get_or(variables, name, none), "type", #False(), x)
		 }
		 & ("function" ? x.id != 0) { w.owners.put(x.id, at) }
		 & ("call") { call(x) }
		 & ("get" ? x.binding == 0 && x.token.kind != "int" && not(arrays.is_empty(x.parts))) {
			record(at, x.name, member(inferred(part(x, 0)), x.name), "property", #False(), x)
		 }
		 & ("keys") { fields(x) }
		 & (_) { () }
		options.each(x.guard, child)
		options.each(x.fallback, child)
		options.each(x.annotation, child)
		arrays.each(x.needs, child)
		arrays.each(x.arguments, child)
		arrays.each(x.parts, child)
	 }
}

order = (x : #Use, y : #Use) -> Int {
	c = compare(x.at, y.at)
	c
	|> (_ ? c != 0) { c }
	 & (_ ? known(x.target) != known(y.target)) { @if(known(x.target), -1, 1) }
	 & (_ ? x.declaration == y.declaration) { 0 }
	 & (_ ? x.kind == "property" && y.kind == "property") { @if(x.declaration, 1, -1) }
	 & (_) { @if(x.declaration, -1, 1) }
}

build = (m : #Module, mentions : Mentions) <- (w : #Writer, defs : #Bindings, _ : #Modules, _ : #Typing) -> #Index {
	imports(m, #False())
	options.each(modules.find("std/prelude"), (prelude) { @if(prelude.id == m.id, (), imports(prelude, #True())) })
	arrays.each(m.tree.exports, (item) {
		target = local(m, item.name)
		@if(known(target), record(item.at, item.name, target, kind(target), #False()), ())
	})
	lists.each(options.default_value(mentions.find(m.id), #Nil()), ((at, name, id)) {
		options.each(defs.definitions.find(id), (b) { mention(at, name, b.target) })
	})
	walk(m.tree.body, maps.empty())
	options.each(defs.units.find(m.id), (unit) { walk(unit.body, maps.empty()) })
	sorted = arrays.sort_with(lists.to_array(w.uses.get()), order)
	uses = arrays.choose(arrays.indexed(sorted), ((i, u)) {
		@if(i > 0 && arrays.at(sorted, i - 1).at == u.at, #None(), #Some(u))
	})
	#Index(uses = uses, calls = lists.to_array(w.calls.get()), aliases = w.aliases.read(), owners = w.owners.read())
}

// collect combines the written and resolved names of one file.
collect = (f : #File, mentions : Mentions) <- (_ : #Bindings, _ : #Modules, _ : #Typing) -> #Index {
	writer = #Writer(file = f, aliases = table(), owners = table(), uses = cell(#Nil()), calls = cell(#Nil()))
	build(f.module, mentions) <- (writer)
}
