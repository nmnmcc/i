// SPDX-License-Identifier: GPL-3.0-or-later

// Use the same references for navigation and for renaming. An implicit
// module alias becomes explicit, leaving the path of its import intact.

(
	compiler/access,
	(#Bindings) = compiler/bindings,
	(#Module) = compiler/modules,
	compiler/typing,
	ilsp/documents,
	(Object, changes, edit) = ilsp/protocol,
	(#Change, refuse) = ilsp/recheck,
	(#DocumentUses) = ilsp/references,
	(#File, #Use, span) = ilsp/sources,
	ilsp/views,
	(#Workspace) = ilsp/workspace,
	(#Null, object) = std/data/json,
)

(
	rename,
)

valid = (old : String, name : String) -> Bool {
	rule = old
		|> (_ ? strings.starts_with(old, "#")) { "^#[A-Z][A-Za-z0-9]*$" }
		 & (_ ? regex.is_match(old, "^[A-Z]")) { "^[A-Z][A-Za-z0-9]*$" }
		 & (_) { "^[a-z][a-z0-9_]*$" }
	not(strings.contains(name, "\n")) && regex.is_match(name, rule)
}

conflict = (m : #Module, chosen : #Use, name : String) <- (defs : #Bindings) -> Bool {
	owner = defs.definitions.find(chosen.target.id)
	@if(chosen.kind == "property" || options.is_none(owner), #False(), {
		arrays.exists(views.index_of(views.file(m)).uses, (other) {
			other.declaration && other.kind != "property" && other.name == name && {
				defs.definitions.find(other.target.id)
				|> (#Some(b)) { options.or_panic(owner).owner == b.owner }
				 & (#None()) { #False() }
			}
		})
	})
}

change = (m : #Module, use : #Use, name : String) -> #Change {
	original = span(use.at, strings.length(use.name))
	@if(use.declaration && use.kind == "namespace", {
		arrays.find(m.tree.imports, (item) { access.alias(item) == use.name && options.is_none(item.alias) })
		|> (#Some(item)) { #Change(where = span(item.path_at, 0), value = name <> " = ") }
		 & (#None()) { #Change(where = original, value = name) }
	}, #Change(where = original, value = name))
}

file_changes = (found : #DocumentUses, name : String) -> (#File, Array[#Change]) {
	@if(found.readonly, refuse("A reference comes from a git repository or the installed toolchain."), ())
	edits = arrays.map(found.uses, (u) { change(found.source.module, u, name) })
	(found.source, edits)
}

replace = (f : #File, source : #Module, u : #Use, name : String) <- (w : #Workspace) -> Object {
	@if(not(valid(u.name, name)), refuse("'" <> name <> "' is not a valid replacement for '" <> u.name <> "'."), ())
	@if(name == u.name, changes(arrays.of()), {
		@if(conflict(source, u, name), refuse("'" <> name <> "' would be defined more than once."), ())
		files = arrays.map(references.collect(f, u), (found) { file_changes(found, name) })
		recheck.check(files, u.name, name)
		changes(arrays.flat_map(files, ((file, edits)) {
			uri = documents.uri(w.documents, file.module.file)
			arrays.map(edits, (item) { (uri, edit(item.where, item.value)) })
		}))
	})
}

// rename prepares or performs a rename. The absence of a new name is
// the editor's request for the original range and placeholder.
rename = (f : #File, use : Option[#Use], name : Option[String]) -> Json {
	use
	|> (#Some(u) ? typing.known(u.target) && u.target.token.at.file >= 0) {
		source = modules.module(sources.definition(u).start.file)
		@if(source.path == "%" || workspace.readonly(source), refuse("The definition comes from a git repository or the installed toolchain."), ())
		@if(u.kind == "namespace" && source.file != f.module.file, refuse("Add an explicit import before renaming this module."), ())
		name
		|> (#None()) { object(range = protocol.range(span(u.at, strings.length(u.name))), placeholder = u.name) }
		 & (#Some(value)) { replace(f, source, u, value) }
	}
	 & (_ ? options.is_some(name)) { refuse("Choose a name with a definition.") }
	 & (_) { #Null() }
}
