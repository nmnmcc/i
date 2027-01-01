// SPDX-License-Identifier: GPL-3.0-or-later

// Check a proposed rename without changing the live workspace. A rename
// can capture another binding even when both programs type-check.

(
	(#Place) = compiler/core,
	(#Module) = compiler/modules,
	(known) = compiler/typing,
	(#Document) = ilsp/documents,
	(#Problem) = ilsp/protocol,
	(#Site, site) = ilsp/references,
	(#File, #Span, #Use) = ilsp/sources,
	(#View) = ilsp/views,
	(#Workspace) = ilsp/workspace,
)

(
	#Change(..),
	check,
	refuse,
)

// A #Change replaces part of a line. A rename never changes line breaks.
#Change = (where = #Span, value = String)
Lines = #Map[Int, Array[#Change]]
Edits = #Map[String, Lines]

// refuse explains why the editor cannot make this change.
refuse = (message : String) <- (_ : #Fail[#Problem]) -> Never { raise(#Problem(code = -32602, message = message)) }

replace = (text : String, changes : Array[#Change]) -> String {
	parts = coroutines.collect((emit : (String) -> ()) {
		next = (i : Int, from : Int) -> () {
			arrays.get(changes, i)
			|> (#None()) { emit(strings.skip(text, from)) }
			 & (#Some(edit)) {
				first = edit.where.start.column - 1
				last = edit.where.end.column - 1
				@if(first < from, refuse("Two changes would overlap."), ())
				@if(last > strings.length(text), refuse("A source location is no longer available."), ())
				emit(strings.slice(text, from, first - from))
				emit(edit.value)
				next(i + 1, last)
			 }
		}
		next(0, 0)
	})
	strings.concat(parts)
}

apply = (source : #File, changes : Lines) -> #Document {
	lines = strings.split(source.module.text, "\n")
	after = arrays.map_indexed(lines, (i, line) {
		maps.get(changes, i + 1)
		|> (#Some(items)) { replace(line, items) }
		 & (#None()) { line }
	})
	#Document(uri = "", version = -1, text = strings.join(after, "\n"))
}

// Translate both the reference and its definition. A change before
// either one can move it, possibly in a different project.
translated = (p : #Place, edits : Edits) -> #Site {
	before = site(p)
	changes = maps.get(edits, before.path) |> options.flat_map((lines) { maps.get(lines, p.line) })
	items = options.default_value(changes, arrays.of())
	column = arrays.fold(items, p.column, (n, edit) {
		range = edit.where
		@if(range.end.column <= p.column, n + strings.length(edit.value) - { range.end.column - range.start.column }, n)
	})
	#Site(..before, column = column)
}

#Reference = (at = #Site, definition = #Site)

expected = (m : #Module, edits : Edits, old : String, name : String) -> Array[#Reference] {
	arrays.choose(views.index_of(views.file(m)).uses, (u : #Use) {
		relevant = u.name == old || u.name == name
		@if(relevant && known(u.target) && not(u.declaration) && u.kind != "namespace" && u.target.token.at.file >= 0, {
			#Some(#Reference(at = translated(u.at, edits), definition = translated(sources.definition(u).start, edits)))
		}, #None())
	})
}

unchanged = (m : #Module, refs : Array[#Reference]) -> Bool {
	index = views.index_of(views.file(m))
	arrays.all(refs, (r) {
		p = #Place(file = m.id, line = r.at.line, column = r.at.column)
		sources.lookup(index, p)
		|> (#Some(u) ? u.at == p && known(u.target) && u.target.token.at.file >= 0) {
			site(sources.definition(u).start) == r.definition
		}
		 & (_) { #False() }
	})
}

project = (v : #View, edits : Edits, old : String, name : String) <- (w : #Workspace) -> () {
	affected = arrays.filter(modules.order() <- (v.modules), (m) { maps.contains_key(edits, paths.normalize(m.file)) })
	@if(arrays.is_empty(affected), (), {
		trial = views.open(w.toolchain, v.root)
		arrays.first(trial.errors)
		|> (#Some(fault) ? arrays.is_empty(v.errors)) {
			refuse("With the name '" <> name <> "', the program would have an error. " <> fault.message)
		}
		 & (_) { () }
		arrays.each(affected, (m) {
			refs = views.run(v, () { expected(m, edits, old, name) })
			same = views.run(trial, () {
				modules.find(m.path)
				|> (#Some(fresh)) { unchanged(fresh, refs) }
				 & (#None()) { #False() }
			})
			@if(same, (), refuse("A reference would change its meaning because '" <> name <> "' is already defined."))
		})
	})
}

// check overlays the proposed edits on top of unsaved documents. Each
// affected project is rechecked in its original dependency graph.
check = (changes : Array[(#File, Array[#Change])], old : String, name : String) <- (w : #Workspace) -> () {
	edits = maps.from_array(arrays.map(changes, ((f, items)) {
		lines = maps.from_array(arrays.group_by(items, (edit) { edit.where.start.line }))
		(paths.normalize(f.module.file), lines)
	}))
	docs = maps.from_array(arrays.map(changes, ((f, _)) {
		key = paths.normalize(f.module.file)
		(key, apply(f, options.or_panic(maps.get(edits, key))))
	}))
	arrays.each(maps.values(w.projects.read()), (v) {
		project(v, edits, old, name) <- (documents.overlay(docs))
	})
}
