// SPDX-License-Identifier: GPL-3.0-or-later

// Search checked declarations in open projects and parse the remaining
// sources without evaluating macros or fetching a package graph.

(
	(#Place) = compiler/core,
	(#Module) = compiler/modules,
	(#Node, part) = compiler/syntax,
	ilsp/display,
	(Object) = ilsp/protocol,
	(Kind, span) = ilsp/sources,
	ilsp/views,
	(#Workspace) = ilsp/workspace,
	pm/commands/locking,
	(object) = std/data/json,
)

(
	matches,
	path,
	declarations,
	search,
)

// matches uses the same subsequence match in the workspace and in completions.
matches = (name : String, query : String) -> Bool {
	s = strings.to_lower(name)
	q = strings.to_lower(query)
	next = (i : Int, j : Int) -> Bool {
		@if(j == strings.length(q), #True(), {
			@if(i == strings.length(s), #False(), next(i + 1, @if(strings.code_at(s, i) == strings.code_at(q, j), j + 1, j)))
		})
	}
	next(0, 0)
}

// path derives a module path from a package and one of its source files.
path = (name : String, root : String, file : String) -> String {
	relative = paths.relative(paths.join(root, "src"), file)
	name <> "/" <> strings.take(relative, strings.length(relative) - 2)
}

pattern = (target : #Node) -> Array[#Node] {
	target.form
	|> ("keys") { arrays.flat_map(target.parts, pattern) }
	 & ("var" ? target.name != "_") { arrays.of(target) }
	 & (_) { arrays.of() }
}

// declarations reads top-level bindings from the written syntax.
declarations = (m : #Module) -> Array[(#Node, Kind)] {
	arrays.flat_map(m.tree.body.parts, (x) -> Array[(#Node, Kind)] {
		x.form
		|> ("define") { arrays.of((x, "type")) }
		 & ("bind") {
			form = part(x, 1).form
			kind = @if(form == "function" || form == "foreign", "function", "variable")
			arrays.map(pattern(part(x, 0)), (t) { (t, kind) })
		 }
		 & (_) { arrays.of() }
	})
}

item = (m : #Module, name : String, at : #Place, kind : Kind) <- (w : #Workspace) -> Object {
	here = protocol.location(w.documents, m.file, span(at, strings.length(name)))
	object(("containerName", m.path), name = name, kind = display.symbol_kind(kind), location = here)
}

checked = (m : #Module, query : String) -> Array[Object] {
	index = views.index_of(views.file(m))
	arrays.choose(index.uses, (u) {
		@if(display.top(u) && matches(u.name, query), #Some(item(m, u.name, u.at, u.kind)), #None())
	})
}

unopened = (root : String, query : String) -> Array[Object] {
	catch(() { locking.manifest_in(root) })
	|> (#Error(_)) { arrays.of() }
	 & (#Ok(manifest)) {
		arrays.flat_map(workspace.sources_of(root), (file) {
			workspace.read(file, path(manifest.name, root, file))
			|> (#None()) { arrays.of() }
			 & (#Some(m)) {
				arrays.choose(declarations(m), ((x, k)) {
					@if(matches(x.name, query), #Some(item(m, x.name, x.token.at, k)), #None())
				})
			 }
		})
	 }
}

// search includes unsaved documents and other projects in the workspace.
search = (query : String) <- (w : #Workspace) -> Array[Object] {
	opened = arrays.flat_map(maps.values(w.projects.read()), (v) {
		views.run(v, () {
			arrays.flat_map(arrays.filter(modules.order(), views.owned), (m) { checked(m, query) })
		})
	})
	other = arrays.filter(workspace.projects(), (root) { not(w.projects.has(root)) })
	arrays.append(opened, arrays.flat_map(other, (root) { unopened(root, query) }))
}
