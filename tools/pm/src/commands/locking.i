// SPDX-License-Identifier: GPL-3.0-or-later

// 'i lock' and 'i fetch': what a project asks of git repositories, and the lock and the cache that answer it.

(
	pm/locks,
	pm/manifests,
	(#Refused) = pm/refusals,
	repositories = (#Repositories) = pm/repositories,
	pm/resolution,
	std/collections/arrays,
	(if) = std/core,
	std/data/strings,
	(csharp) = std/languages,
	(#None, #Some) = std/options,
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
	project,
)

// What a program asks of git repositories: what its manifest and the manifests of the packages that it reaches by path
// name, with '[overrides]' in place of what they say.
#Project = (requirements = Array[resolution.#Requirement], overrides = Array[(String, manifests.Source)])

--- csharp pure
public static string Home() => System.Environment.GetFolderPath(System.Environment.SpecialFolder.UserProfile);

--- i
// Chooses the versions, records them in the lock, and keeps their files in the cache.
lock = (directory : String) <- (
	runner  : #Commands,
	disk    : #Files,
	numbers : #Random,
	screen  : #Console,
	host    : #Process,
	foreign : #Foreign,
	_       : #Fail[#Refused],
) -> () {
	asked = project(directory) <- (disk)
	file = paths.join(directory, "i.lock")
	previous = read_lock(file) <- (disk)
	chosen = repositories.live(cache() <- (host), previous, () {
		resolution.resolve(asked.requirements, previous, asked.overrides)
	}) <- (runner, disk, numbers, screen, foreign)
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
	report(previous, entries) <- (screen)
	refusals.of_files(() { record(file, entries) <- (disk) })
}

// Writes the lock, unless it says the same already, and removes it where there is nothing to record.
record = (file : String, entries : Array[locks.#Locked]) <- (disk : #Files) -> () {
	text = locks.write(entries)
	arrays.is_empty(entries)
	|> (#True()) { disk.delete(file) }
	 & (#False()) { @if(disk.exists(file) && disk.read(file) == text, (), disk.write(file, text)) }
}

// Fetches what the lock records, and checks it against its hashes.
fetch = (directory : String) <- (
	runner  : #Commands,
	disk    : #Files,
	numbers : #Random,
	screen  : #Console,
	host    : #Process,
	foreign : #Foreign,
	_       : #Fail[#Refused],
) -> () {
	entries = read_lock(paths.join(directory, "i.lock")) <- (disk)
	repositories.live(cache() <- (host), entries, () <- (source : #Repositories) {
		arrays.each(entries, (entry : locks.#Locked) {
			package = source.package(entry.url, entry.directory, entry.commit)
			@if(
				package.name == entry.name,
				(),
				refusals.refuse("i.lock names '" <> entry.name <> "', and its repository has '" <> package.name <> "'."),
			)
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
		@if(kept, (), screen.write_error("Removed " <> entry.name <> "\n"))
	})
}

at = (entry : locks.#Locked) -> String {
	@if(entry.version == "", "commit " <> strings.take(entry.commit, 12), entry.version)
}

read_lock = (file : String) <- (disk : #Files, _ : #Fail[#Refused]) -> Array[locks.#Locked] {
	@if(disk.exists(file), locks.read(refusals.of_files(() { disk.read(file) }), file), arrays.of())
}

// What the program in 'directory' asks of repositories.
project = (directory : String) <- (disk : #Files, _ : #Fail[#Refused]) -> #Project {
	root = manifest_in(directory) <- (disk)
	required = local_requirements(directory, directory, root, root.overrides, arrays.of(paths.normalize(directory))) <- (disk)
	#Project(requirements = required, overrides = root.overrides)
}

manifest_in = (directory : String) <- (disk : #Files, _ : #Fail[#Refused]) -> manifests.#Manifest {
	file = paths.join(directory, "i.toml")
	@if(disk.exists(file), (), refusals.refuse("There is no " <> file <> "."))
	manifests.manifest(refusals.of_files(() { disk.read(file) }), file)
}

// What a package in a directory, and the packages that it reaches by path, ask of repositories. An override of the
// root takes the place of a dependency, and its path starts at the root. 'above' are the directories on the way here.
local_requirements = (
	root      : String,
	directory : String,
	manifest  : manifests.#Manifest,
	overrides : Array[(String, manifests.Source)],
	above     : Array[String],
) <- (disk : #Files, _ : #Fail[#Refused]) -> Array[resolution.#Requirement] {
	arrays.flat_map(manifest.dependencies, (dependency : (String, manifests.Source)) -> Array[resolution.#Requirement] {
		replaced = arrays.find(overrides, (entry : (String, manifests.Source)) -> Bool { entry.0 == dependency.0 })
		(base, asked) = replaced |> (#Some(entry)) { (root, entry.1) } & (#None()) { (directory, dependency.1) }
		asked
		|> (git : manifests.#Git) { arrays.of(resolution.#Requirement(name = dependency.0, git = git, by = manifest.name)) }
		 & (manifests.#Local(path = path)) {
			next = paths.normalize(paths.join(base, path))
			arrays.contains(above, next)
			|> (#True()) { arrays.of() }
			 & (#False()) {
				found = manifest_in(next) <- (disk)
				local_requirements(root, next, found, overrides, arrays.append(above, arrays.of(next))) <- (disk)
			 }
		 }
		 & (_) { arrays.of() }
	})
}

// The directory of the cache: that of the variable 'I_PACKAGES', or '.i/packages' in the home directory.
cache = () <- (host : #Process) -> String {
	host.variable("I_PACKAGES")
	|> (#Some(path)) { @if(path == "", paths.join(home(), ".i", "packages"), path) }
	 & (#None()) { paths.join(home(), ".i", "packages") }
}
