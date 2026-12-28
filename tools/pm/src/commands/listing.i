// SPDX-License-Identifier: GPL-3.0-or-later

// 'i list' and 'i why': the packages that a build takes, and why it takes them, from the manifests of its packages,
// 'i.lock', and what NuGet has restored.

(
	pm/commands/listing/graphs,
	pm/commands/locking,
	(#Refused) = pm/refusals,
)

(
	run_list,
	run_why,
)

--- csharp
// The packages of the toolchain lie beside the directory 'pm' of the package manager.
public static string Bundled() => System.IO.Path.GetFullPath(System.IO.Path.Combine(System.AppContext.BaseDirectory, "..", "pkgs"));

--- i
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
