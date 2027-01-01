// SPDX-License-Identifier: GPL-3.0-or-later

// Source actions and quick fixes use the same edits as completion.

(
	compiler/access,
	(#Bindings) = compiler/bindings,
	compiler/typing,
	(#Context, token) = ilsp/context,
	ilsp/documents,
	ilsp/imports,
	(Object, edit, get, items) = ilsp/protocol,
	(#File, #Index, #Use, line, span) = ilsp/sources,
	(#Workspace) = ilsp/workspace,
	(object) = std/data/json,
)

(
	actions,
)

action = (f : #File, title : String, change : Object, kind : String = "quickfix") <- (w : #Workspace) -> Object {
	uri = documents.uri(w.documents, f.module.file)
	object(title = title, kind = kind, edit = protocol.changes(arrays.of((uri, change))))
}

unused = (f : #File, u : #Use) <- (defs : #Bindings) -> Option[Object] {
	defs.definitions.find(u.target.id)
	|> (#Some(b) ? u.declaration && b.owner != 0 && u.target.form == "var" && not(defs.used.has(u.target.id))) {
		name = "_" <> u.name
		change = edit(span(u.at, strings.length(u.name)), name)
		#Some(action(f, "Write '" <> name <> "', which says that it is not used", change))
	}
	 & (_) { #None() }
}

missing = (c : #Context) -> Array[Object] {
	f = c.file
	start = c.word.start
	text = line(f, start.line)
	word = strings.slice(text, start.column - 1, c.word.end.column - start.column)
	module = strings.slice(text, c.word.end.column - 1, 1) == "."
	@if(c.prose || word == "", arrays.of(), {
		arrays.choose(imports.available(f), (item) {
			found = @if(module, paths.name(item.path) == word, {
				imports.read(item)
				|> (#Some(m)) { access.exported(m, word) }
				 & (#None()) { #False() }
			})
			@if(not(found), #None(), {
				title = @if(module, "Import '" <> item.path <> "'", "Import '" <> word <> "' from '" <> item.path <> "'")
				imports.add(f, item.path, @if(module, "", word))
				|> options.map((change) { action(f, title, change) })
			})
		})
	})
}

// actions observes the client's requested kinds and cursor position.
actions = (f : #File, index : #Index, params : Json) -> Array[Object] {
	at = protocol.place(f.module.id, get(get(params, "range"), "start"))
	only = items(get(params, "context"), "only")
	wanted = (kind : String) { arrays.is_empty(only) || arrays.contains(only, kind) }
	fixes = wanted("quickfix")
	coroutines.collect((emit : (Object) -> ()) {
		options.each(imports.remove(f), (change) {
			@if(wanted("source.organizeImports") || wanted("source"), emit(action(f, "Organize imports", change, "source.organizeImports")), ())
			last = token(f, token(f, 0).close)
			@if(fixes && at.line <= last.at.line, emit(action(f, "Remove the unused import", change)), ())
		})
		@if(fixes, {
			sources.lookup(index, at)
			|> (#Some(use) ? typing.known(use.target)) { options.each(unused(f, use), emit) }
			 & (_) { arrays.each(missing(context.at(f, index, at)), emit) }
		}, ())
	})
}
