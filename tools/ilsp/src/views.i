// SPDX-License-Identifier: GPL-3.0-or-later

// A view owns the checked graph of one project. Requests can build the
// index of any file in the graph without resolving its imports again.

(
	compiler/analysis,
	(#Bindings) = compiler/bindings,
	compiler/checking,
	(#Place) = compiler/core,
	compiler/driver/cache,
	(#Toolchain) = compiler/driver/toolchain,
	(#Watch) = compiler/driver/watch,
	compiler/expansion,
	(#Fault) = compiler/faults,
	(#Module, #Modules) = compiler/modules,
	compiler/packages,
	(#Table, table) = compiler/tables,
	(#Typing) = compiler/typing,
	(Mentions) = ilsp/index,
	(#File, #Index) = ilsp/sources,
)

(
	#View(..),
	open,
	run,
	file,
	index_of,
	owned,
)

// A #View includes the errors for this version of the sources.
#View = (
	root     = String,
	files    = #Table[Int, #File],
	indexes  = #Table[Int, #Index],
	mentions = Mentions,
	modules  = #Modules,
	bindings = #Bindings,
	typing   = #Typing,
	errors   = Array[#Fault],
)

// open loads the entire project, including tests and modules that no
// entry point imports. The file service can supply unsaved buffers.
open = (tc : #Toolchain, root : String, watch : Option[#Watch] = #None()) -> #View {
	library = paths.join(tc.root, "pkgs")
	loaded = catch(() { packages.open(root, library) })
	layout = loaded |> (#Ok(value)) { value } & (#Error(_)) { packages.#Layout(library = library, project = #None(), packages = maps.empty()) }
	sites = table[Int, List[(#Place, String, Int)]]()
	observe = (p : #Place, name : String, id : Int) {
		before = options.default_value(sites.find(p.file), #Nil())
		sites.put(p.file, #Cons((p, name, id), before))
	}
	defs = bindings.create(#Some(observe))
	pass = typing.create()
	entries = cache.create(tc, options.is_some(watch), watch)
	modules.run(layout, () <- (graph : #Modules) {
		(_, errors) = faults.run(() {
			catch(() {
				loaded |> (#Error(error)) { raise(error) } & (#Ok(_)) { () }
				scopes.run(() {
					call = expansion.evaluator(tc, #None()) <- (defs, entries)
					analysis.analyze(root, #True(), #False(), call, store = cache.store() <- (entries)) <- (defs, pass)
				})
			}) |> (#Ok(_)) { () } & (#Error(fault)) { faults.add(fault) }
		})
		#View(root = root, files = table(), indexes = table(), mentions = sites, modules = graph, bindings = defs, typing = pass, errors = errors)
	})
}

// run supplies the services of one view to a query.
run = [A, N](v : #View, query : () <- (..N, #View, #Modules, #Bindings, #Typing) -> A) -> A {
	query() <- (v, v.modules, v.bindings, v.typing)
}

// file scans a source file the first time a request looks at it.
file = (m : #Module) <- (view : #View) -> #File {
	view.files.find(m.id)
	|> (#Some(f)) { f }
	 & (#None()) {
		f = sources.open(m)
		view.files.put(m.id, f)
		f
	 }
}

// index_of builds a file's index only once in this view.
index_of = (f : #File) <- (view : #View, _ : #Bindings, _ : #Modules, _ : #Typing) -> #Index {
	view.indexes.find(f.module.id)
	|> (#Some(found)) { found }
	 & (#None()) {
		checking.complete(f.module)
		result = index.collect(f, view.mentions)
		view.indexes.put(f.module.id, result)
		result
	 }
}

// owned distinguishes project sources from those of dependencies.
owned = (m : #Module) <- (_ : #Modules) -> Bool {
	layout = modules.layout()
	layout.project
	|> (#Some(project)) { strings.starts_with(m.path, project.name <> "/") }
	 & (#None()) { options.map(modules.main(), (main) { main.id }) == #Some(m.id) }
}
