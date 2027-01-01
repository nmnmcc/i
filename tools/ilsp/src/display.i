// SPDX-License-Identifier: GPL-3.0-or-later

// Read the checked graph for one file. Ranges refer to the written
// source even if a macro introduced the definition.

(
	(#Bindings) = compiler/bindings,
	(#Place) = compiler/core,
	compiler/modules,
	(#Node, part) = compiler/syntax,
	(inferred, known) = compiler/typing,
	ilsp/comments,
	(Object, get, location, markdown, number, position, range) = ilsp/protocol,
	(#File, #Index, #Span, #Use, Kind, line, span) = ilsp/sources,
	(detail) = ilsp/symbols,
	(#View) = ilsp/views,
	(#Workspace) = ilsp/workspace,
	(#Null, object) = std/data/json,
)

(
	definition,
	hover,
	colors,
	hints,
	outline,
	lenses,
	top,
	symbol_kind,
)

word = (u : #Use) -> #Span { span(u.at, strings.length(u.name)) }

// definition follows an import alias to the start of its module.
definition = (use : Option[#Use]) <- (w : #Workspace) -> Json {
	use
	|> (#Some(u) ? u.kind == "namespace") {
		modules.find(u.target.token.text)
		|> (#Some(m)) { location(w.documents, m.file, span(#Place(file = m.id, line = 1, column = 1), 0)) }
		 & (#None()) { #Null() }
	}
	 & (#Some(u) ? known(u.target) && u.target.token.at.file >= 0) {
		s = sources.definition(u)
		location(w.documents, modules.module(s.start.file).file, s)
	 }
	 & (_) { #Null() }
}

description = (u : #Use) <- (defs : #Bindings) -> Object {
	x = u.expression
	defs.definitions.find(x.binding)
	|> (#Some(b) ? x.form == "foreign") {
		signature = b.target.name <> " : " <> detail(b.target)
		markdown(signature, "Binds the C function `" <> x.name <> "` at compile time.")
	}
	 & (_) {
		shown = @if(u.kind == "property" && known(inferred(x)), symbols.describe(inferred(x)), detail(u.target))
		signature = u.kind
			|> (_ ? shown == "") { u.name }
			 & ("namespace") { shown }
			 & ("type") { u.name <> " = " <> shown }
			 & (_) { u.name <> " : " <> shown }
		markdown(signature, comments.documentation(u.target))
	 }
}

// hover includes the resolved signature and documentation.
hover = (use : Option[#Use]) -> Json {
	use
	|> (#Some(u)) { object(contents = description(u), range = range(word(u))) }
	 & (#None()) { #Null() }
}

category : (Kind) -> Int =
	  ("namespace") { 0 }
	& ("type") { 1 }
	& ("function") { 2 }
	& ("variable") { 3 }
	& ("parameter") { 4 }
	& ("property") { 5 }

// colors encodes positions relative to the preceding token, in the
// order of the legend in the initialize response.
colors = (index : #Index) -> Object {
	data = coroutines.collect((emit : (Int) -> ()) {
		arrays.each_indexed(index.uses, (i, u) {
			p = u.at
			last = @if(i == 0, #Place(file = p.file, line = 1, column = 1), arrays.at(index.uses, i - 1).at)
			emit(p.line - last.line)
			emit(p.column - @if(last.line == p.line, last.column, 1))
			emit(strings.length(u.name))
			emit(category(u.kind))
			emit(@if(u.declaration, 1, 0))
		})
	})
	object(data = data)
}

// hints shows the inferred types of unannotated parameters and variables.
hints = (index : #Index, area : Json) -> Array[Object] {
	first = number(get(area, "start"), "line")
	last = number(get(area, "end"), "line", 2147483647)
	arrays.choose(index.uses, (u) {
		show_type = u.declaration && { u.kind == "variable" || u.kind == "parameter" } && options.is_none(u.target.annotation)
		n = u.at.line - 1
		@if(show_type && n >= first && n <= last && known(inferred(u.target)), {
			name = detail(u.target)
			label = @if(strings.length(name) > 60, strings.take(name, 57) <> "...", name)
			#Some(object(position = position(word(u).end), label = " : " <> label, kind = 1))
		}, #None())
	})
}

// symbol_kind maps a declaration to an LSP SymbolKind.
symbol_kind = (k : Kind) -> Int {
	k |> ("type") { 5 } & ("function") { 12 } & ("property") { 7 } & (_) { 13 }
}

// top excludes local bindings and type parameters.
top = (u : #Use) <- (defs : #Bindings) -> Bool {
	u.declaration && { u.kind == "variable" || u.kind == "type" || u.kind == "function" } && {
		defs.definitions.find(u.target.id) |> (#Some(b)) { b.owner == 0 } & (#None()) { #False() }
	}
}

whole = (f : #File, at : #Place) -> #Span {
	last = (n : Int, end : Int) -> Int {
		s = line(f, n)
		s
		|> (_ ? n > arrays.length(f.lines)) { end }
		 & ("") { last(n + 1, end) }
		 & (_ ? strings.contains(" \t})&", strings.take(s, 1))) { last(n + 1, n) }
		 & (_) { end }
	}
	n = last(at.line + 1, at.line)
	#Span(start = at, end = #Place(file = at.file, line = n, column = strings.length(line(f, n)) + 1))
}

fields = (x : #Node) -> Array[Object] {
	@if(x.form == "define" && part(x, 0).form == "keys", {
		arrays.choose(part(x, 0).parts, (field) {
			field.spelling.key
			|> (#Some(at) ? field.label != "") {
				key = range(span(at, strings.length(field.label)))
				#Some(object(("selectionRange", key), name = field.label, kind = symbol_kind("property"), range = key, detail = symbols.describe(field)))
			}
			 & (_) { #None() }
		})
	}, arrays.of())
}

// outline lists the top-level definitions and the fields of each type.
outline = (f : #File, index : #Index) -> Array[Object] {
	arrays.map(arrays.filter(index.uses, top), (u) {
		entry = object(("selectionRange", range(word(u))), name = u.name, kind = symbol_kind(u.kind), range = range(whole(f, u.at)), detail = detail(u.target))
		children = fields(u.target)
		@if(arrays.is_empty(children), entry, maps.insert(entry, "children", children))
	})
}

// lenses offers commands only when the client enables them.
lenses = (f : #File, index : #Index) <- (w : #Workspace, v : #View) -> Array[Object] {
	path = f.module.path
	test = strings.ends_with(path, "_test") || { path == "" && strings.ends_with(f.module.file, "_test.i") }
	@if(not(w.runs) || { not(test) && path != "" && not(strings.ends_with(path, "/main")) }, arrays.of(), {
		arrays.choose(index.uses, (u) {
			eligible = @if(test, arrays.exists(f.module.tree.exports, (item) { item.name == u.name }), u.name == "main")
			@if(eligible && top(u), {
				name = @if(path == "", "test", path) <> "/" <> u.name
				args = @if(test, arrays.of("test", v.root, "--filter", name), arrays.of("run", v.root))
				command = object(command = "i.run", title = @if(test, "Run test", "Run"), arguments = args)
				#Some(object(command = command, range = range(word(u))))
			}, #None())
		})
	})
}
