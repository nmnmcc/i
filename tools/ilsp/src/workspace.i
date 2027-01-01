// SPDX-License-Identifier: GPL-3.0-or-later

// A workspace contains a view for each open project. Only a query for
// references needs to check other packages that import the module.

(
	(#Place) = compiler/core,
	(#Toolchain) = compiler/driver/toolchain,
	(#Watch) = compiler/driver/watch,
	compiler/faults,
	(#Module, #Modules) = compiler/modules,
	compiler/packages,
	compiler/parser/recovery,
	compiler/platform,
	(#Table, table) = compiler/tables,
	(#Document, Documents) = ilsp/documents,
	(#File) = ilsp/sources,
	(#View) = ilsp/views,
)

(
	#Workspace(..),
	create,
	load,
	find,
	readonly,
	projects,
	sources_of,
	read,
	clients,
)

// A #Workspace belongs to one version of the open documents.
#Workspace = (
	toolchain = #Toolchain,
	folders   = Array[String],
	runs      = Bool,
	documents = Documents,
	projects  = #Table[String, #View],
	files     = #Table[String, (#View, #File)],
	inputs    = #Table[String, ()],
	parsed    = #Table[String, #Module],
)

// create allocates empty caches. A new set of documents gets a new workspace.
create = (tc : #Toolchain, folders : Array[String], runs : Bool, docs : Documents) -> #Workspace {
	#Workspace(toolchain = tc, folders = folders, runs = runs, documents = docs, projects = table(), files = table(), inputs = table(), parsed = table())
}

open = (root : String) <- (w : #Workspace) -> #View {
	w.projects.find(root)
	|> (#Some(v)) { v }
	 & (#None()) {
		watch = #Watch(input = (path) { w.inputs.put(path, ()) }, package = (_) { () }, ready = () { () })
		v = views.open(w.toolchain, root, #Some(watch))
		w.projects.put(root, v)
		v
	 }
}

// load checks the open projects. When a manifest is broken the editor
// can still format and scan each document that the client has sent.
load = () <- (w : #Workspace) -> () {
	arrays.each_indexed(maps.to_array(w.documents), (i, (path, doc : #Document)) {
		@if(strings.ends_with(path, ".i"), {
			v = open(documents.project(path))
			f = views.run(v, () {
				arrays.find(modules.order(), (m) { paths.normalize(m.file) == path })
				|> (#Some(m)) { views.file(m) }
				 & (#None()) {
					at = #Place(file = -1 - i, line = 1, column = 1)
					m = #Module(id = at.file, path = "", file = path, text = doc.text, tree = recovery.empty(at), damaged = #True())
					views.file(m)
				 }
			})
			w.files.put(path, (v, f))
		}, ())
	})
}

// find prefers the view where a document belongs to the project.
find = (path : String) <- (w : #Workspace) -> Option[(#View, #File)] {
	w.files.find(path)
	|> (#None()) {
		all = maps.values(w.projects.read())
		arrays.first(arrays.choose(all, (v) {
			items = modules.order() <- (v.modules)
			arrays.find(items, (m) { paths.normalize(m.file) == path })
			|> options.map((m) { (v, views.file(m) <- (v)) })
		}))
	}
	 & (item) { item }
}

// readonly excludes dependencies from the package cache and the toolchain.
readonly = (m : #Module) <- (_ : #Modules) -> Bool {
	layout = modules.layout()
	packages.package(layout, m.path)
	|> (#Some(owner)) { owner.cached || { owner.name == "std" && not(views.owned(m)) } }
	 & (#None()) { m.path == "%" }
}

// projects searches for manifests below workspace folders, skipping
// generated files, hidden directories and symbolic links.
projects = () <- (w : #Workspace, disk : #Files, _ : #Foreign) -> Array[String] {
	roots = table[String, ()]()
	visit = (dir : String) -> () {
		@if(disk.exists(paths.join(dir, "i.toml")), roots.put(dir, ()), ())
		names = catch(() { disk.list(dir) }) |> (#Ok(all)) { all } & (#Error(_)) { arrays.of() }
		arrays.each(names, (name) {
			ignore = strings.starts_with(name, ".") || name == "node_modules" || name == "bin" || name == "obj"
			child = paths.join(dir, name)
			@if(ignore || platform.is_link(child) || not(packages.is_directory(child)), (), visit(child))
		})
	}
	arrays.each(w.folders, visit)
	maps.keys(roots.read())
}

// sources_of lists a package's modules without fetching dependencies.
sources_of = (root : String) <- (_ : #Files, _ : #Foreign) -> Array[String] {
	catch(() { packages.sources(paths.join(root, "src"), #False()) }) |> (#Ok(files)) { files } & (#Error(_)) { arrays.of() }
}

// read only parses an unopened file. Searching declarations cannot run macros.
read = (path : String, name : String) <- (w : #Workspace, disk : #Files) -> Option[#Module] {
	w.parsed.find(path)
	|> (#Some(m)) { #Some(#Module(..m, path = name)) }
	 & (#None()) {
		catch(() { disk.read(path) })
		|> (#Error(_)) { #None() }
		 & (#Ok(text)) {
			id = -1 - maps.size(w.documents) - maps.size(w.parsed.read())
			((tree, damaged), _) = faults.run(() { recovery.parse(id, text) })
			m = #Module(id = id, file = path, path = name, text = text, tree = tree, damaged = damaged)
			w.parsed.put(path, m)
			#Some(m)
		 }
	 }
}

// clients adds views for packages that import the selected module.
clients = (path : String) <- (w : #Workspace) -> () {
	@if(path == "" || path == "%" || strings.starts_with(path, "std/"), (), {
		arrays.each(projects(), (root) {
			@if(not(w.projects.has(root)) && arrays.exists(sources_of(root), (file) {
				read(file, "")
				|> (#Some(m)) { arrays.exists(m.tree.imports, (item) { item.path == path }) }
				 & (#None()) { #False() }
			}), {
				_ = open(root)
				()
			}, ())
		})
	})
}
