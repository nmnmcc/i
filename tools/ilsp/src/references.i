// SPDX-License-Identifier: GPL-3.0-or-later

// A binding number is local to a view. Its source file and position
// identify the same definition in separately compiled projects.

(
	(#Bindings) = compiler/bindings,
	(#Place) = compiler/core,
	(#Module) = compiler/modules,
	(known) = compiler/typing,
	(Object, location, range) = ilsp/protocol,
	(#File, #Use, span) = ilsp/sources,
	(#View) = ilsp/views,
	(#Workspace) = ilsp/workspace,
	(object) = std/data/json,
)

(
	#Site(..),
	#DocumentUses(..),
	site,
	collect,
	references,
	highlights,
)

// A #Site is independent of the numbering of a view.
#Site = (path = String, line = Int, column = Int)

// A #DocumentUses holds references to a single declaration in one file.
#DocumentUses = (source = #File, uses = Array[#Use], readonly = Bool)

// site gives the definition in physical source coordinates.
site = (p : #Place) -> #Site {
	#Site(path = paths.normalize(modules.module(p.file).file), line = p.line, column = p.column)
}

same = (u : #Use, where : #Site) -> Bool {
	known(u.target) && u.target.token.at.file >= 0 && site(sources.definition(u).start) == where
}

matching = (file : #File, where : #Site) -> #DocumentUses {
	uses = arrays.filter(views.index_of(file).uses, (u) { same(u, where) })
	#DocumentUses(source = file, uses = uses, readonly = workspace.readonly(file.module))
}

local = (u : #Use) <- (defs : #Bindings) -> Bool {
	u.kind == "namespace" || { u.target.form == "named" && u.kind == "type" && u.target.id == 0 } || {
		defs.definitions.find(u.target.id)
		|> (#Some(b)) { b.owner != 0 && b.global == 0 }
		 & (#None()) { #False() }
	}
}

in_view = (view : #View, where : #Site, name : String) -> Array[#DocumentUses] {
	views.run(view, () {
		arrays.choose(modules.order(), (m : #Module) {
			@if(strings.contains(m.text, name), {
				found = matching(views.file(m), where)
				@if(arrays.is_empty(found.uses), #None(), #Some(found))
			}, #None())
		})
	})
}

// collect checks other packages only for a declaration they can reference.
collect = (file : #File, u : #Use) <- (w : #Workspace) -> Array[#DocumentUses] {
	at = sources.definition(u).start
	where = site(at)
	@if(local(u), arrays.of(matching(file, where)), {
		source = modules.module(at.file)
		@if(workspace.readonly(source), (), workspace.clients(source.path))
		all = arrays.flat_map(maps.values(w.projects.read()), (view) { in_view(view, where, u.name) })
		maps.values(maps.from_array(arrays.map(all, (found) { (found.source.module.file, found) })))
	})
}

// references lists each source location once across the workspace.
references = (file : #File, use : Option[#Use], include : Bool) <- (w : #Workspace) -> Array[Object] {
	use
	|> (#Some(u) ? known(u.target) && u.target.token.at.file >= 0) {
		arrays.flat_map(collect(file, u), (found) {
			arrays.choose(found.uses, (v) {
				@if(include || not(v.declaration), #Some(location(w.documents, found.source.module.file, span(v.at, strings.length(v.name)))), #None())
			})
		})
	}
	 & (_) { arrays.of() }
}

// highlights distinguishes reads from declarations in the current file.
highlights = (file : #File, use : Option[#Use]) -> Array[Object] {
	use
	|> (#Some(u) ? known(u.target) && u.target.token.at.file >= 0) {
		found = matching(file, site(sources.definition(u).start))
		arrays.map(found.uses, (v) {
			object(range = range(span(v.at, strings.length(v.name))), kind = @if(v.declaration, 3, 2))
		})
	}
	 & (_) { arrays.of() }
}
