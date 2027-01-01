// SPDX-License-Identifier: GPL-3.0-or-later

// Small in-memory projects exercise loading without relying on the installed packages.

(
	compiler/faults,
	compiler/modules,
	compiler/packages,
	std/system/commands,
)

(
	late_standard_import,
	recover_a_module,
	repeated_and_cyclic_imports,
	check_every_import,
	test_entry,
)

base = arrays.of[(String, files.Contents)](
	("compiler/foundation.i", ""),
	("pkgs/std/src/host.i", ""),
	("pkgs/std/src/prelude.i", "(std/lists)"),
	("pkgs/std/src/lists.i", "(std/names)"),
	("pkgs/std/src/names.i", ""),
	("app/i.toml", "name = \"app\""),
)

paths_of = () <- (_ : modules.#Modules) -> Array[String] { arrays.map(modules.order(), (m) { m.path }) }

in_project = [N](input : Array[(String, files.Contents)], body : () <- (..N, #Files, modules.#Modules) -> (), path : String = "app") -> () {
	unused = (_ : commands.#Command, _ : String) -> commands.#Finished { panic("A local project needs no external commands.") }
	_ = files.memory(arrays.append(base, input), () {
		layout = commands.fixed(unused, () { packages.open(path, "pkgs") })
		modules.run(layout, body)
	})
	()
}

late_standard_import = () {
	input = arrays.of(("app/src/main.i", "main = () { () }"))
	in_project(input, () {
		(_, errors) = faults.run(() {
			modules.load("app", #False())
			testing.equal(paths_of(), arrays.of("%", "std/host", "std/prelude", "app/main"))
			prelude = options.or_panic(modules.find("std/prelude"))
			first = modules.prelude(arrays.at(prelude.tree.imports, 0))
			again = modules.prelude(arrays.at(prelude.tree.imports, 0))
			testing.equal(first.id, again.id)
			testing.equal(paths_of(), arrays.of("%", "std/host", "std/prelude", "std/names", "std/lists", "app/main"))
		})
		testing.equal(errors, arrays.of())
	})
}

recover_a_module = () {
	text = "x = 3\nbad = ;\ny = 4\nother = (\nz = 5\n"
	input = arrays.of(("app/src/main.i", text))
	in_project(input, () {
		(_, errors) = faults.run(() { modules.load("app", #False()) })
		testing.equal(arrays.map(errors, (e) { options.or_panic(e.at).line }), arrays.of(2, 4))
		m = options.or_panic(modules.main())
		testing.equal(m.damaged, #True())
		testing.equal(m.text, text)
		testing.equal(arrays.map(m.tree.body.parts, (s) { s.token.at.line }), arrays.of(1, 3, 5))
	})
}

repeated_and_cyclic_imports = () {
	input = arrays.of(
		("app/src/main.i", "(app/a, app/b)"),
		("app/src/a.i", "(app/b)"),
		("app/src/b.i", "(app/a)"),
	)
	in_project(input, () {
		(_, errors) = faults.run(() { modules.load("app/i.toml", #True()) })
		testing.equal(arrays.map(errors, (e) { e.message }), arrays.of("Cyclic import of 'app/a'."))
		testing.equal(paths_of(), arrays.of("%", "std/host", "std/prelude", "app/b", "app/a", "app/main"))
	}, path = "app/i.toml")
}

check_every_import = () {
	input = arrays.of(("app/src/main.i", "(app/absent, other/numbers)"))
	in_project(input, () {
		(_, errors) = faults.run(() { modules.load("app", #False()) })
		testing.equal(arrays.map(errors, (e) { e.message }), arrays.of("Missing module 'app/absent'.", "Unknown package 'other'."))
	})
}

test_entry = () {
	input = arrays.of(
		("pkgs/std/src/testing.i", ""),
		("pkgs/std/src/collections/arrays.i", ""),
		("app/src/main.i", "main = () { () }"),
		("app/src/extra_test.i", "(second, first)\nfirst = () { () }\nsecond = () { () }"),
	)
	in_project(input, () {
		(_, errors) = faults.run(() {
			modules.load("app", #True())
			entry = modules.runner()
			testing.equal(arrays.map(entry.tree.imports, (item) { item.path }), arrays.of("std/collections/arrays", "std/testing", "app/extra_test"))
			testing.equal(strings.contains(entry.text, "app/extra_test/second\", \"\", t0.second),\ntesting.case(\"app/extra_test/first"), #True())
			testing.equal(modules.module(entry.id).path, "std/$runner")
		})
		testing.equal(errors, arrays.of())
	})
}
