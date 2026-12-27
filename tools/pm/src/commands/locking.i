// SPDX-License-Identifier: GPL-3.0-or-later

// 'i lock' and 'i fetch': what a project asks of git repositories, and the lock and the cache that answer it.

(
	pm/locks,
	pm/manifests,
	(#Refused) = pm/refusals,
	repositories = (#Package, #Repositories, #Unusable) = pm/repositories,
	pm/resolution,
	std/collections/arrays,
	(if) = std/core,
	std/data/strings,
	(csharp) = std/languages,
	options = (#None, #Some) = std/options,
	(#Commands) = std/system/commands,
	console = (#Console) = std/system/console,
	(#Files) = std/system/files,
	std/system/paths,
	process = (#Process) = std/system/process,
	(#Random) = std/system/random,
)

(
	lock,
	fetch,
	relock,
	project,
	directory_of,
	manifest_in,
	read_lock,
	cache,
)

// What a program asks of git repositories: what its manifest and the manifests of the packages that it reaches by path
// name, with '[overrides]' in place of what they say, and what the overrides that are directories ask themselves.
#Project = (
	requirements = Array[resolution.#Requirement],
	overrides    = Array[(String, manifests.Source)],
	replaced     = Array[(String, Array[resolution.#Requirement])],
)

--- csharp pure
public static string Home() => System.Environment.GetFolderPath(System.Environment.SpecialFolder.UserProfile);

--- i
// Chooses the versions, records them in the lock, and keeps their files in the cache.
lock = (given : String) <- (
	runner  : #Commands,
	disk    : #Files,
	numbers : #Random,
	screen  : #Console,
	host    : #Process,
	foreign : #Foreign,
	_       : #Fail[#Refused],
) -> () {
	directory = directory_of(given)
	previous = read_lock(paths.join(directory, "i.lock")) <- (disk)
	repositories.live(cache() <- (host), previous, () {
		relock(directory, previous, previous) <- (disk, screen)
	}) <- (runner, disk, numbers, screen, foreign)
}

// Chooses the versions for what the program in 'directory' asks, keeping those of 'previous' where it can, records them,
// and says what changed from 'before'.
relock = (directory : String, previous : Array[locks.#Locked], before : Array[locks.#Locked]) <- (
	_      : #Repositories,
	disk   : #Files,
	screen : #Console,
	_      : #Fail[#Refused],
) -> () {
	asked = project(directory) <- (disk)
	chosen = resolution.resolve(asked.requirements, previous, asked.overrides, asked.replaced)
	entries = arrays.map(chosen, (package : resolution.#Chosen) -> locks.#Locked {
		locks.#Locked(
			name      = package.name,
			url       = package.url,
			directory = package.directory,
			version   = package.version |> (#Some(found)) { found.text } & (#None()) { "" },
			commit    = package.commit,
			hash      = package.hash,
		)
	})
	report(before, entries) <- (screen)
	refusals.of_files(() { record(paths.join(directory, "i.lock"), entries) <- (disk) })
}

// Writes the lock, unless it says the same already, and removes it where there is nothing to record.
record = (file : String, entries : Array[locks.#Locked]) <- (disk : #Files) -> () {
	text = locks.write(entries)
	arrays.is_empty(entries)
	|> (#True()) { disk.delete(file) }
	 & (#False()) { @if(disk.exists(file) && disk.read(file) == text, (), disk.write(file, text)) }
}

// Fetches what the lock records, and checks it against its hashes.
fetch = (given : String) <- (
	runner  : #Commands,
	disk    : #Files,
	numbers : #Random,
	screen  : #Console,
	host    : #Process,
	foreign : #Foreign,
	_       : #Fail[#Refused],
) -> () {
	directory = directory_of(given)
	asked = project(directory) <- (disk)
	file = paths.join(directory, "i.lock")
	@if(
		disk.exists(file) || arrays.is_empty(asked.requirements),
		(),
		refusals.refuse("There is no " <> file <> ", which would say what to fetch. Run 'i lock'."),
	)
	entries = read_lock(file) <- (disk)
	repositories.live(cache() <- (host), entries, () <- (source : #Repositories) {
		arrays.each(entries, (entry : locks.#Locked) {
			source.package(entry.url, entry.directory, entry.commit)
			|> (#Unusable(reason = reason)) { refusals.refuse(reason) }
			 & (package : #Package) {
				@if(
					package.name == entry.name,
					(),
					refusals.refuse("i.lock names '" <> entry.name <> "', and its repository has '" <> package.name <> "'."),
				)
			 }
		})
	}) <- (runner, disk, numbers, screen, foreign)
}

report = (before : Array[locks.#Locked], after : Array[locks.#Locked]) <- (screen : #Console) -> () {
	arrays.each(after, (entry : locks.#Locked) {
		old = arrays.find(before, (other : locks.#Locked) -> Bool { other.name == entry.name })
		old
		|> (#None()) { screen.write_error("Locked " <> entry.name <> " " <> at(entry) <> "\n") }
		 & (#Some(found)) {
			@if(
				found.commit == entry.commit,
				(),
				screen.write_error("Changed " <> entry.name <> " from " <> at(found) <> " to " <> at(entry) <> "\n"),
			)
		 }
	})
	arrays.each(before, (entry : locks.#Locked) {
		kept = arrays.exists(after, (other : locks.#Locked) -> Bool { other.name == entry.name })
		@if(kept, (), screen.write_error("Removed " <> entry.name <> " from i.lock\n"))
	})
}

at = (entry : locks.#Locked) -> String {
	@if(entry.version == "", "commit " <> strings.take(entry.commit, 12), entry.version)
}

read_lock = (file : String) <- (disk : #Files, _ : #Fail[#Refused]) -> Array[locks.#Locked] {
	@if(disk.exists(file), locks.read(refusals.of_files(() { disk.read(file) }), file), arrays.of())
}

// The directory of the project that a command names: a directory, or its 'i.toml'.
directory_of = (given : String) -> String {
	@if(paths.name(given) == "i.toml", {
		above = paths.directory(given)
		@if(above == "", ".", above)
	}, given)
}

// What the program in 'directory' asks of repositories.
project = (directory : String) <- (disk : #Files, _ : #Fail[#Refused]) -> #Project {
	root = manifest_in(directory) <- (disk)
	(required, _) = local_requirements(directory, directory, root, root.overrides, arrays.of(paths.normalize(directory))) <- (disk)
	replaced = arrays.flat_map(root.overrides, (entry : (String, manifests.Source)) -> Array[(String, Array[resolution.#Requirement])] {
		entry.1
		|> (manifests.#Local(path = path)) {
			next = paths.normalize(paths.join(directory, path))
			found = manifest_in(next) <- (disk)
			(theirs, _) = local_requirements(directory, next, found, root.overrides, arrays.of(next)) <- (disk)
			arrays.of((entry.0, theirs))
		}
		 & (_) { arrays.of() }
	})
	#Project(requirements = required, overrides = root.overrides, replaced = replaced)
}

manifest_in = (directory : String) <- (disk : #Files, _ : #Fail[#Refused]) -> manifests.#Manifest {
	file = paths.join(directory, "i.toml")
	@if(disk.exists(file), (), refusals.refuse("There is no " <> file <> "."))
	manifests.manifest(refusals.of_files(() { disk.read(file) }), file)
}

// What a package in a directory, and the packages that it reaches by path, ask of repositories, and the directories that
// are done, so that each is read once. An override of the root takes the place of a dependency, and its path starts at
// the root.
local_requirements = (
	root      : String,
	directory : String,
	manifest  : manifests.#Manifest,
	overrides : Array[(String, manifests.Source)],
	visited   : Array[String],
) <- (disk : #Files, _ : #Fail[#Refused]) -> (Array[resolution.#Requirement], Array[String]) {
	arrays.fold(manifest.dependencies, (arrays.of(), visited), (
		(found : Array[resolution.#Requirement], done : Array[String]),
		(name : String, declared : manifests.Source),
	) -> (Array[resolution.#Requirement], Array[String]) {
		replaced = arrays.find(overrides, (entry : (String, manifests.Source)) -> Bool { entry.0 == name })
		(base, asked) = replaced |> (#Some(entry)) { (root, entry.1) } & (#None()) { (directory, declared) }
		asked
		|> (git : manifests.#Git) {
			requirement = resolution.#Requirement(name = name, git = git, by = manifest.name, from = "")
			(arrays.append(found, arrays.of(requirement)), done)
		}
		 & (manifests.#Local(path = path)) {
			next = paths.normalize(paths.join(base, path))
			arrays.contains(done, next)
			|> (#True()) { (found, done) }
			 & (#False()) {
				child = manifest_in(next) <- (disk)
				(more, after) = local_requirements(root, next, child, overrides, arrays.append(done, arrays.of(next))) <- (disk)
				(arrays.append(found, more), after)
			 }
		 }
		 & (_) { (found, done) }
	})
}

// The directory of the cache: that of the variable 'I_PACKAGES', which names an absolute path, or '.i/packages' in the
// home directory.
cache = () <- (host : #Process, _ : #Fail[#Refused]) -> String {
	given = options.default_value(host.variable("I_PACKAGES"), "")
	@if(given == "", paths.join(home(), ".i", "packages"), {
		@if(paths.is_absolute(given), (), refusals.refuse("I_PACKAGES must be an absolute path, and '" <> given <> "' is not one."))
		given
	})
}
