// SPDX-License-Identifier: GPL-3.0-or-later

// Load a dependency before its importer, once per module path [3.13]. A path receives
// its file number before reading its imports. An import of a module still being loaded
// makes a cycle. The prelude can request additional modules during name resolution.

(
	(#Place) = compiler/core,
	(#Fault, #Faults, fail) = compiler/faults,
	(#Layout, #Package) = compiler/packages,
	compiler/parser,
	compiler/parser/recovery,
	compiler/source,
	(#Import, #SourceFile) = compiler/syntax,
)

(
	#Module(..),
	#Modules,
	run,
	layout,
	find,
	module,
	replace,
	main,
	tests,
	order,
	load,
	prelude,
	runner,
)

// A #Module keeps its original source even after recovering from an error or expanding a macro.
#Module = (id = Int, path = String, file = String, text = String, tree = #SourceFile, damaged = Bool)

#Graph = (
	index    = #Map[String, (id = Int, ready = Bool)],
	modules  = #Map[Int, #Module],
	standard = List[Int],
	user     = List[Int],
	main     = Option[Int],
	tests    = Array[Int],
)

// A #Modules service holds the graph of one compilation.
#Modules = (layout = #Layout, get = () -> #Graph, put = (#Graph) -> ())

// run gives 'body' an empty module graph.
run = [A, N](layout : #Layout, body : () <- (..N, #Modules) -> A) -> A {
	start = #Graph(index = maps.empty(), modules = maps.empty(), standard = #Nil(), user = #Nil(), main = #None(), tests = arrays.of())
	states.cell(start, (get, put, _) { body() <- (#Modules(layout = layout, get = get, put = put)) })
}

// layout returns the packages of the compilation.
layout = () <- (modules : #Modules) -> #Layout { modules.layout }

// find looks up a previously loaded path.
find = (path : String) <- (modules : #Modules) -> Option[#Module] {
	graph = modules.get()
	maps.get(graph.index, path) |> options.filter((entry) { entry.ready }) |> options.map((entry) { module(entry.id) })
}

// module reads the module of a source position by file number.
module = (id : Int) <- (modules : #Modules) -> #Module {
	options.or_panic(maps.get(modules.get().modules, id))
}

// replace updates a loaded module while retaining its identity and dependency order.
replace = (m : #Module) <- (modules : #Modules) -> () {
	before = modules.get()
	modules.put(#Graph(..before, modules = maps.insert(before.modules, m.id, m)))
}

// main returns the entry module of a program, if there is one.
main = () <- (modules : #Modules) -> Option[#Module] { options.map(modules.get().main, module) }

// tests returns the test modules in file name order.
tests = () <- (modules : #Modules) -> Array[#Module] { arrays.map(modules.get().tests, module) }

// order lists the modules in dependency order. A standard module found through the prelude
// can still go before every user module.
order = () <- (modules : #Modules) -> Array[#Module] {
	graph = modules.get()
	standard = lists.to_array(lists.reverse(graph.standard))
	user = lists.to_array(lists.reverse(graph.user))
	arrays.map(arrays.append(standard, user), module)
}

// Save the file before descending into its imports. Even if loading stops here,
// a diagnostic with this file number can still show the source.
reserve = (m : #Module) <- (modules : #Modules) -> () {
	before = modules.get()
	index = maps.insert(before.index, m.path, (id = m.id, ready = #False()))
	modules.put(#Graph(..before, index = index, modules = maps.insert(before.modules, m.id, m)))
}

complete = (m : #Module) <- (modules : #Modules) -> () {
	before = modules.get()
	after = #Graph(..before, index = maps.insert(before.index, m.path, (id = m.id, ready = #True())))
	standard = m.path == "%" || { strings.starts_with(m.path, "std/") && m.path != "std/$runner" }
	modules.put(@if(standard, #Graph(..after, standard = #Cons(m.id, after.standard)), #Graph(..after, user = #Cons(m.id, after.user))))
}

standard_project = () <- (_ : #Modules) -> Bool {
	layout().project |> (#Some(pkg)) { pkg.name == "std" } & (#None()) { #False() }
}

imported = (from : String, item : #Import) <- (_ : #Modules, _ : #Files, _ : #Faults, _ : #Fail[#Fault]) -> #Module {
	path = item.path
	file = packages.locate(layout(), from, path, item.at)
	visit(path, file)
}

visit = (path : String, file : String) <- (modules : #Modules, files : #Files, _ : #Faults, _ : #Fail[#Fault]) -> #Module {
	graph = modules.get()
	maps.get(graph.index, path)
	|> (#Some(entry) ? entry.ready) { module(entry.id) }
	 & (#Some(entry)) { fail("3.13", #Place(file = entry.id, line = 1, column = 1), "Cyclic import of '" <> path <> "'.") }
	 & (#None()) {
		id = maps.size(graph.index)
		data = packages.file(() { files.read_bytes(file) })
		(text, tree, damaged) = catch(() { source.decode(id, data) })
			|> (#Ok(text)) {
				(tree, damaged) = recovery.parse(id, text)
				(text, tree, damaged)
			}
			 & (#Error(fault)) {
				faults.add(fault)
				("", recovery.empty(options.or_panic(fault.at)), #True())
			 }
		result = #Module(id = id, path = path, file = file, text = text, tree = tree, damaged = damaged)
		reserve(result)
		@if(path == "std/prelude" && not(standard_project()), (), {
			arrays.each(tree.imports, (item) {
				@if(strings.ends_with(item.path, "_test") && not(strings.ends_with(path, "_test")), {
					fail("5.7", item.at, "A test module can only be imported by a test module.")
				}, ())
				faults.attempt(() {
					_ = imported(path, item)
					()
				}, () { () })
			})
		})
		complete(result)
		result
	 }
}

// prelude loads a standard module when a name from it is first used [4.15].
prelude = (item : #Import) <- (_ : #Modules, _ : #Files, _ : #Faults, _ : #Fail[#Fault]) -> #Module {
	imported("std/prelude", item)
}

project = (pkg : #Package, all : Bool) <- (
	files : #Files,
	_     : #Foreign,
	_     : #Modules,
	_     : #Faults,
	_     : #Fail[#Fault],
) -> (Option[Int], Array[Int]) {
	src = pkg.root <> "/src"
	entry = src <> "/main.i"
	main = @if(files.exists(entry), #Some(visit(pkg.name <> "/main", entry).id), #None())
	@if(all || options.is_none(main), {
		paths = packages.sources(src, #False())
		@if(arrays.is_empty(paths), fail("3.13", #Place(file = -1, line = 1, column = 1), src <> " has no .i files."), ())
		tests = arrays.choose(paths, (file) {
			test = strings.ends_with(file, "_test.i")
			@if(test && not(all), #None(), {
				path = pkg.name <> strings.slice(file, strings.length(src), strings.length(file) - strings.length(src) - 2)
				found = visit(path, file)
				@if(test, #Some(found.id), #None())
			})
		})
		(main, tests)
	}, (main, arrays.of()))
}

// load reads the predefined declarations, the host, and the entry module. A check or a test
// includes every module of the project, even when a main module exists.
load = (input : String, all : Bool) <- (modules : #Modules, _ : #Files, _ : #Foreign, _ : #Faults, _ : #Fail[#Fault]) -> () {
	standard = options.or_panic(maps.get(layout().packages, "std")).root <> "/src/"
	_ = visit("%", layout().library <> "/../compiler/foundation.i")
	_ = visit("std/host", standard <> "host.i")
	_ = visit("std/prelude", standard <> "prelude.i")
	(entry, tests) = layout().project
		|> (#Some(pkg)) { project(pkg, all) }
		 & (#None()) {
			file = visit("", input)
			(#Some(file.id), @if(all && strings.ends_with(input, "_test.i"), arrays.of(file.id), arrays.of()))
		 }
	@if(arrays.is_empty(tests), (), {
		_ = visit("std/testing", standard <> "testing.i")
		()
	})
	modules.put(#Graph(..modules.get(), main = entry, tests = tests))
}

// runner builds the test entry module [5.7]. Only the generated aliases depend on file order.
// Test names come from the source module path and the order of its exports.
runner = () <- (modules : #Modules, _ : #Files, _ : #Faults, _ : #Fail[#Fault]) -> #Module {
	items = tests()
	names = arrays.map_indexed(items, (i, _) { " t" <> show(i) <> " = test/module," })
	cases = arrays.map_indexed(items, (i, m) {
		path = @if(m.path == "", "test", m.path)
		@if(regex.is_match(path, "^[a-zA-Z0-9_/]+\\z"), (), fail("3.13", m.tree.body.token.at, "Invalid test module name '" <> path <> "'."))
		strings.concat(arrays.map(m.tree.exports, (item) {
			"testing.case(\"" <> path <> "/" <> item.name <> "\", \"\", t" <> show(i) <> "." <> item.name <> "),\n"
		}))
	})
	intro = "(std/collections/arrays, std/testing," <> strings.concat(names) <> ")\nmain = () { testing.main(arrays.of(\n"
	text = intro <> strings.concat(cases) <> ")) }\n"
	path = "std/$runner"
	id = maps.size(modules.get().index)
	tree = parser.parse(id, text)
	imports = arrays.map_indexed(tree.imports, (i, item) {
		@if(i < 2, item, #Import(..item, path = arrays.at(items, i - 2).path))
	})
	result = #Module(id = id, path = path, file = "<test runner>", text = text, tree = #SourceFile(..tree, imports = imports), damaged = #False())
	reserve(result)
	arrays.each(arrays.take(imports, 2), (item) {
		_ = imported(path, item)
		()
	})
	complete(result)
	result
}
