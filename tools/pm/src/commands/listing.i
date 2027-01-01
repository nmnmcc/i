// SPDX-License-Identifier: GPL-3.0-or-later

// List the dependencies of a project and show the paths from it to each one.

(
	pm/commands/listing/graphs,
	pm/commands/locking,
	(#Refused) = pm/refusals,
)

(
	packages,
	run_list,
	run_why,
)

bundled = () <- (process : #Process) -> String { paths.join(options.or_panic(process.variable("I_TOOLCHAIN")), "pkgs") }

// run_list writes a line for each package of the build of the project that 'path' names.
run_list = (path : String) <- (
	_       : #Files,
	console : #Console,
	_       : #Process,
	_       : #Foreign,
	_       : #Fail[#Refused],
) -> () {
	build = graphs.graph(locking.directory_of(path), locking.cache(), bundled())
	arrays.each(graphs.listed(build), (line) { console.write(line <> "\n") })
}

// run_why writes how each direct dependency of the project that 'path' names leads to the package 'name'. It raises
// '#Refused' where the build takes no package of the name.
run_why = (path : String, name : String) <- (
	_       : #Files,
	console : #Console,
	_       : #Process,
	_       : #Foreign,
	_       : #Fail[#Refused],
) -> () {
	build = graphs.graph(locking.directory_of(path), locking.cache(), bundled())
	lines = graphs.chains(build, name)
	@if(arrays.is_empty(lines), refusals.refuse("The build takes no package '" <> name <> "'."), ())
	arrays.each(lines, (line) { console.write(line <> "\n") })
}

// packages writes the roots and direct dependencies that the compiler may load.
// Each path is a TOML string so that spaces, quotes and line breaks survive the pipe.
packages = (directory : String) <- (console : #Console) -> () {
	build = graphs.graph(directory, locking.cache(), bundled(), (_) { locking.fetch(directory) })
	arrays.each(maps.values(build.nodes), (node) {
		console.write(
			"[[package]]\nname = " <> json.stringify(node.name) <> "\npath = " <> json.stringify(node.directory)
				<> "\ncached = " <> json.stringify(node.cached) <> "\ndependencies = " <> json.stringify(node.dependencies) <> "\n",
		)
	})
}
