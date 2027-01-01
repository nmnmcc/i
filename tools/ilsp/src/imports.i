// SPDX-License-Identifier: GPL-3.0-or-later

// Discover direct dependencies and prepare source edits. A completion
// can inspect an unopened module's exports without running its macros.

(
	compiler/access,
	(#Bindings) = compiler/bindings,
	(#Place) = compiler/core,
	(#Module) = compiler/modules,
	(#Import) = compiler/syntax,
	ilsp/catalog,
	(token) = ilsp/context,
	(Object, edit) = ilsp/protocol,
	(#File, #Span, line, move, span) = ilsp/sources,
	ilsp/workspace,
)

(
	#Candidate(..),
	available,
	read,
	visible,
	imported,
	add,
	remove,
)

// A #Candidate identifies a module by its import path and file name.
#Candidate = (path = String, file = String)

// available lists the modules accessible from this package [3.13].
available = (f : #File) -> Array[#Candidate] {
	layout = modules.layout()
	dependencies = layout.project
		|> (#Some(p)) { arrays.append(p.dependencies, arrays.of(p.name, "std")) }
		 & (#None()) { arrays.of("std") }
	arrays.flat_map(arrays.distinct(dependencies), (name) {
		maps.get(layout.packages, name)
		|> (#None()) { arrays.of() }
		 & (#Some(pkg)) {
			arrays.choose(workspace.sources_of(pkg.root), (file) {
				path = catalog.path(name, pkg.root, file)
				skip = strings.ends_with(path, "_test") || path == name <> "/main" || path == f.module.path
				@if(skip, #None(), #Some(#Candidate(path = path, file = file)))
			})
		 }
	})
}

// read prefers the checked module to a fresh parse.
read = (item : #Candidate) -> Option[#Module] {
	modules.find(item.path)
	|> (#None()) { workspace.read(item.file, item.path) }
	 & (loaded) { loaded }
}

// visible includes the prelude after the module's own imports.
visible = (m : #Module) -> Array[#Import] {
	modules.find("std/prelude")
	|> (#Some(p) ? access.implicit(m)) { arrays.append(m.tree.imports, p.tree.imports) }
	 & (_) { m.tree.imports }
}

// imported resolves an alias, or finds a module to import automatically.
imported = (f : #File, alias : String) -> Option[(#Module, Bool)] {
	declared = arrays.find(visible(f.module), (item) { access.alias(item) == alias })
	find = (test : (#Candidate) -> Bool) {
		arrays.find(available(f), test) |> options.flat_map(read)
	}
	declared
	|> (#Some(item)) {
		m = modules.find(item.path)
			|> (#None()) { find((candidate) { candidate.path == item.path }) }
			 & (loaded) { loaded }
		options.map(m, (source) { (source, #False()) })
	}
	 & (#None()) {
		find((item) { paths.name(item.path) == alias }) |> options.map((source) { (source, #True()) })
	 }
}

start = (f : #File) -> #Place {
	after = (n : Int, comments : Bool) -> Int {
		text = line(f, n)
		@if(comments && strings.starts_with(text, "//"), after(n + 1, #True()), {
			@if(n < arrays.length(f.lines) && text == "", after(n + 1, #False()), n)
		})
	}
	license = strings.contains(line(f, 1), "SPDX-License-Identifier")
	#Place(file = f.module.id, line = @if(license, after(1, #True()), 1), column = 1)
}

group = (f : #File) -> #Span {
	first = token(f, 0)
	last = token(f, first.close)
	#Span(start = first.at, end = move(last.at, 1))
}

// Insert at a name boundary to retain comments, aliases and whitespace.
extend = (item : #Import, name : String) -> Option[Object] {
	@if(name == "" || arrays.exists(item.names, (entry) { entry.1 == name }), #None(), {
		arrays.find(item.names, (entry) { compare(entry.1, name) > 0 })
		|> (#Some((at, _))) { #Some(edit(span(at, 0), name <> ", ")) }
		 & (#None()) {
			arrays.last(item.names)
			|> (#Some((at, last))) { #Some(edit(span(move(at, strings.length(last)), 0), ", " <> name)) }
			 & (#None()) { #Some(edit(span(item.path_at, 0), "(" <> name <> ") = ")) }
		 }
	})
}

// add imports a module or a single unqualified name from it.
add = (f : #File, path : String, name : String = "") -> Option[Object] {
	items = f.module.tree.imports
	entry = @if(name == "", path, "(" <> name <> ") = " <> path)
	arrays.find(items, (item) { item.path == path })
	|> (#Some(item)) { extend(item, name) }
	 & (#None() ? arrays.is_empty(items)) { #Some(edit(span(start(f), 0), "(\n\t" <> entry <> ",\n)\n\n")) }
	 & (#None()) {
		area = group(f)
		last = move(area.end, -1)
		before = arrays.find(items, (item) { compare(item.path, path) > 0 })
			|> (#Some(item)) { item.at }
			 & (#None()) { last }
		@if(area.start.line == area.end.line, {
			comma = token(f, token(f, 0).close - 1).text == ","
			value = @if(before == last, @if(comma, " ", ", ") <> entry, entry <> ", ")
			#Some(edit(span(before, 0), value))
		}, #Some(edit(span(#Place(..before, column = 1), 0), "\t" <> entry <> ",\n")))
	 }
}

kept = (item : #Import) <- (defs : #Bindings) -> (Bool, String) {
	used = defs.imports.has(item.at)
	names = arrays.choose(item.names, ((_, name)) { @if(defs.items.has((item.at, name)), #Some(name), #None()) })
	@if(not(used) && arrays.is_empty(names), (#True(), ""), {
		alias = @if(used && options.is_some(item.alias), access.alias(item) <> " = ", "")
		values = @if(arrays.is_empty(names), "", "(" <> strings.join(arrays.sort(names), ", ") <> ") = ")
		changed = { not(used) && options.is_some(item.alias) } || arrays.length(names) < arrays.length(item.names)
		(changed, "\t" <> alias <> values <> item.path <> ",\n")
	})
}

including_gap = (f : #File, area : #Span) -> #Span {
	after = (n : Int) -> Int {
		@if(n < arrays.length(f.lines) && line(f, n) == "", after(n + 1), n)
	}
	end = area.end
	@if(end.line < arrays.length(f.lines) && end.column > strings.length(line(f, end.line)), {
		#Span(..area, end = #Place(..end, line = after(end.line + 1), column = 1))
	}, area)
}

// remove never discards a comment or rewrites an incomplete import group.
remove = (f : #File) <- (defs : #Bindings) -> Option[Object] {
	m = f.module
	@if(m.damaged || arrays.is_empty(m.tree.imports) || not(defs.units.has(m.id)), #None(), {
		area = group(f)
		lines = arrays.slice(f.lines, area.start.line - 1, area.end.line - area.start.line + 1)
		entries = arrays.map(m.tree.imports, kept)
		@if(arrays.exists(lines, (s) { strings.contains(s, "//") }) || not(arrays.exists(entries, (entry) { entry.0 })), #None(), {
			body = strings.concat(arrays.map(entries, (entry) { entry.1 }))
			@if(body == "", #Some(edit(including_gap(f, area), "")), #Some(edit(area, "(\n" <> body <> ")")))
		})
	})
}
