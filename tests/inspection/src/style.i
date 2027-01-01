// SPDX-License-Identifier: GPL-3.0-or-later

// Check the documentation and imports of the modules that readers see.

(
	(#Module) = compiler/modules,
	compiler/packages,
	compiler/parser,
	(#Import, #Node, part) = compiler/syntax,
	ilsp/catalog,
	ilsp/comments,
	(#File) = ilsp/sources,
)

(
	run,
)

read = (path : String) <- (disk : #Files) -> #File {
	text = disk.read(path)
	tree = parser.parse(0, text)
	sources.open(#Module(id = 0, path = "", file = path, text = text, tree = tree, damaged = #False()))
}

documented = (f : #File, item : #Node, name : String) -> Bool {
	comment = comments.above(f, item.token.at.line)
	text = regex.replace(comment, "^(An? |The )", "")
	next = strings.slice(text, strings.length(name), 1)
	strings.starts_with(text, name) && { next == "" || strings.contains(" ,:.\n", next) }
}

included = (a : #Import, b : #Import) -> Bool {
	a.path == b.path && arrays.all(a.names, (item) { arrays.exists(b.names, (other) { item.1 == other.1 }) })
}

definition = (m : #Module, names : #Map[String, #Node], name : String) -> Option[#Node] {
	maps.get(names, name)
	|> (#None()) {
		// A defining macro can take the name as its first argument.
		arrays.find(m.tree.body.parts, (x) {
			x.form == "macro" && not(arrays.is_empty(x.parts)) && not(arrays.is_empty(part(x, 0).parts)) &&
				part(part(x, 0), 0).token.text == "\"" <> name <> "\""
		})
	}
	 & (found) { found }
}

check = (f : #File, prelude : #Module) -> Int {
	m = f.module
	names = maps.from_array(arrays.map(catalog.declarations(m), ((x, _)) { (x.name, x) }))
	messages = coroutines.collect((emit : (String) -> ()) {
		error = (line : Int, message : String) { emit(m.file <> ":" <> show(line) <> ": " <> message) }
		@if(comments.header(f) == "", error(1, "Missing module comment."), ())
		arrays.each(m.tree.exports, (entry) {
			name = entry.name
			target = definition(m, names, name)
			own = target |> (#Some(x)) { documented(f, x, name) } & (#None()) { #False() }
			@if(name == "main" || own, (), {
				imported = arrays.exists(m.tree.imports, (item) { arrays.exists(item.names, (pair) { pair.1 == name }) })
				parent = comments.union_of(f, name) |> (#Some(x)) { documented(f, x, x.name) } & (#None()) { #False() }
				@if(imported || parent, (), error(entry.at.line, "Missing comment for " <> name <> "."))
			})
		})
		arrays.each(m.tree.imports, (item) {
			redundant = item.alias
				|> (#Some(alias)) { alias == paths.name(item.path) }
				 & (#None()) {
					not(strings.starts_with(m.file, "pkgs/std/")) && arrays.exists(prelude.tree.imports, (p) { included(item, p) })
				 }
			@if(redundant, error(item.at.line, "Redundant import of " <> item.path <> "."), ())
		})
	})
	arrays.each(messages, print)
	arrays.length(messages)
}

// run checks source modules using the same comment rules as hover.
run = () -> Int {
	prelude = read("pkgs/std/src/prelude.i").module
	roots = arrays.of("compiler", "examples", "pkgs", "tests/frontend", "tests/inspection", "tools")
	paths = arrays.flat_map(roots, (root) { packages.sources(root, #True()) })
	files = arrays.filter(paths, (path) { not(strings.ends_with(path, "_test.i")) })
	errors = arrays.sum(arrays.map(files, (path) { check(read(path), prelude) }))
	print("Checked documentation and imports of " <> show(arrays.length(files)) <> " modules, " <> show(errors) <> " errors")
	@if(errors == 0, 0, 1)
}
