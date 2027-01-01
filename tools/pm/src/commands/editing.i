// SPDX-License-Identifier: GPL-3.0-or-later

// 'i add', 'i remove', and 'i update': what 'i.toml' asks for changes, and the lock with it. Where the new manifest
// cannot be locked, it goes back to what it was.

(
	pm/commands/editing/dependencies,
	pm/commands/locking,
	(#Refused) = pm/refusals,
	pm/repositories,
	(#Commands) = std/system/commands,
)

(
	run_add,
	run_remove,
	run_update,
)

// run_add adds the dependencies and locks the versions that the project can use.
run_add = (path : String, asked : Array[String], subdirectory : String) <- (
	_       : #Commands,
	files   : #Files,
	_       : #Random,
	_       : #Console,
	process : #Process,
	_       : #Foreign,
	_       : #Fail[#Refused],
) -> () {
	directory = locking.directory_of(path)
	previous = locking.read_lock(paths.join(directory, "i.lock"))
	repositories.live(locking.cache(), previous, () {
		root = options.or_panic(process.variable("I_TOOLCHAIN"))
		dependencies.add(directory, asked, subdirectory, (name) {
			files.exists(paths.join(root, "pkgs", name, "i.toml"))
		})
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

// run_update asks the repositories for newer releases of the dependencies.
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
	repositories.live(locking.cache(), previous, () { dependencies.update(directory, names) })
}
