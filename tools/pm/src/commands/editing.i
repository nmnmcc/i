// SPDX-License-Identifier: GPL-3.0-or-later

// 'i add', 'i remove', and 'i update': what 'i.toml' asks for changes, and the lock with it. Where the new manifest
// cannot be locked, it goes back to what it was.

(
	pm/commands/editing/dependencies,
	pm/commands/locking,
	pm/nuget,
	(#Refused) = pm/refusals,
	pm/repositories,
	(#Commands) = std/system/commands,
)

(
	run_add,
	run_remove,
	run_update,
)

--- csharp
// Whether the toolchain, which has the package manager in its directory 'pm', has a package of a name.
public static bool Ships(string name) =>
    System.IO.Directory.Exists(System.IO.Path.Combine(System.AppContext.BaseDirectory, "..", "pkgs", name));

--- i
// run_add runs 'dependencies.add' with git and with the NuGet sources of the project that 'path' names.
run_add = (path : String, asked : Array[String], subdirectory : String) <- (
	_ : #Commands,
	_ : #Files,
	_ : #Random,
	_ : #Console,
	_ : #Process,
	_ : #Foreign,
	_ : #Fail[#Refused],
) -> () {
	directory = locking.directory_of(path)
	previous = locking.read_lock(paths.join(directory, "i.lock"))
	repositories.live(locking.cache(), previous, () {
		dependencies.add(directory, asked, subdirectory, ships) <- (nuget.live(directory))
	})
}

// run_remove runs 'dependencies.remove' with git, in the project that 'path' names.
run_remove = (path : String, names : Array[String]) <- (
	_ : #Commands,
	_ : #Files,
	_ : #Random,
	_ : #Console,
	_ : #Process,
	_ : #Foreign,
	_ : #Fail[#Refused],
) -> () {
	directory = locking.directory_of(path)
	previous = locking.read_lock(paths.join(directory, "i.lock"))
	repositories.live(locking.cache(), previous, () { dependencies.remove(directory, names) })
}

// run_update runs 'dependencies.update' with git and with the NuGet sources of the project that 'path' names.
run_update = (path : String, names : Array[String]) <- (
	_ : #Commands,
	_ : #Files,
	_ : #Random,
	_ : #Console,
	_ : #Process,
	_ : #Foreign,
	_ : #Fail[#Refused],
) -> () {
	directory = locking.directory_of(path)
	previous = locking.read_lock(paths.join(directory, "i.lock"))
	repositories.live(locking.cache(), previous, () { dependencies.update(directory, names) <- (nuget.live(directory)) })
}
