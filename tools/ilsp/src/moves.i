// SPDX-License-Identifier: GPL-3.0-or-later

// Moving a file or a source directory changes its import path. Only
// uses of an implicit alias follow a change of the final path component.

(
	compiler/access,
	(#Module) = compiler/modules,
	compiler/packages,
	(#Import) = compiler/syntax,
	compiler/tables,
	ilsp/catalog,
	ilsp/documents,
	(Object, edit, text) = ilsp/protocol,
	(span) = ilsp/sources,
	ilsp/views,
	(#Workspace) = ilsp/workspace,
)

(
	will_rename,
)

#Move = (from = String, to = String)

below = (path : String, prefix : String) -> Bool { path == prefix || strings.starts_with(path, prefix <> "/") }

move = (item : Json) -> Option[#Move] {
	(documents.path(text(item, "oldUri")), documents.path(text(item, "newUri")))
	|> ((#Some(from), #Some(to))) { #Some(#Move(from = from, to = to)) }
	 & (_) { #None() }
}

target = (path : String, moves : Array[#Move]) -> Option[String] {
	layout = modules.layout()
	(packages.package(layout, path), modules.find(path))
	|> ((#Some(pkg), #Some(m)) ? not(pkg.cached)) {
		old = paths.normalize(m.file)
		root = paths.join(pkg.root, "src")
		arrays.find(moves, (entry) { below(old, entry.from) })
		|> options.flat_map((entry) {
			file = entry.to <> strings.skip(old, strings.length(entry.from))
			@if(below(file, root) && strings.ends_with(file, ".i"), #Some(catalog.path(pkg.name, pkg.root, file)), #None())
		})
	}
	 & (_) { #None() }
}

update = (m : #Module, item : #Import, path : String) -> Array[Object] {
	change = edit(span(item.path_at, strings.length(item.path)), path)
	alias = access.alias(item)
	name = paths.name(path)
	@if(options.is_some(item.alias) || name == alias, arrays.of(change), {
		uses = views.index_of(views.file(m)).uses
		others = arrays.choose(uses, (u) {
			@if(
				not(u.declaration) && u.kind == "namespace" && u.name == alias,
				#Some(edit(span(u.at, strings.length(alias)), name)),
				#None(),
			)
		})
		arrays.append(arrays.of(change), others)
	})
}

// will_rename also updates imports in other local packages in the workspace.
will_rename = (files : Array[Json]) <- (w : #Workspace) -> Object {
	moves = arrays.choose(files, move)
	arrays.each(maps.values(w.projects.read()), (v) {
		views.run(v, () {
			arrays.each(modules.order(), (m) {
				@if(not(workspace.readonly(m)) && arrays.exists(moves, (entry) { below(paths.normalize(m.file), entry.from) }), workspace.clients(m.path), ())
			})
		})
	})
	seen = tables.table[String, ()]()
	changes = coroutines.collect((emit : ((String, Object)) -> ()) {
		arrays.each(maps.values(w.projects.read()), (v) {
			views.run(v, () {
				arrays.each(modules.order(), (m) {
					path = paths.normalize(m.file)
					@if(seen.has(path) || workspace.readonly(m), (), {
						seen.put(path, ())
						arrays.each(m.tree.imports, (item) {
							options.each(target(item.path, moves), (next) {
								uri = documents.uri(w.documents, path)
								arrays.each(update(m, item, next), (change) { emit((uri, change)) })
							})
						})
					})
				})
			})
		})
	})
	protocol.changes(changes)
}
