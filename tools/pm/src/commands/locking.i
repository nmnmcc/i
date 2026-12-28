// SPDX-License-Identifier: GPL-3.0-or-later

// 'i lock' and 'i fetch': what a project asks of git repositories, and the lock and the cache that answer it.

(
	pm/locks,
	pm/manifests,
	(#Refused) = pm/refusals,
	(#InvalidPackage, #Package, #Repositories) = pm/repositories,
	pm/resolution,
	(#Commands) = std/system/commands,
)

(
	lock,
	relock,
	fetch,
	read_lock,
	directory_of,
	manifest_in,
	cache,
)

// What a program asks of git repositories: what its manifest and the manifests of the packages that it reaches by path
// name, with '[overrides]' in place of what they say, and what the overrides that are directories ask themselves.
#Project = (
	requirements = Array[resolution.#Requirement],
	overrides    = Array[(String, manifests.Source)],
	replaced     = Array[(String, Array[resolution.#Requirement])],
)

--- csharp
public static string Home() => System.Environment.GetFolderPath(System.Environment.SpecialFolder.UserProfile);

--- i
// lock chooses the versions for the project that 'path' names, records them in its lock, and keeps their files in the
// cache. It raises '#Refused' where no version of a package is what all that ask for it take, or a repository cannot
// give what is asked.
lock = (path : String) <- (
	_ : #Commands,
	_ : #Files,
	_ : #Random,
	_ : #Console,
	_ : #Process,
	_ : #Foreign,
	_ : #Fail[#Refused],
) -> () {
	directory = directory_of(path)
	previous = read_lock(paths.join(directory, "i.lock"))
	repositories.live(cache(), previous, () { relock(directory, previous, previous) })
}

// relock chooses the versions for what the program in 'directory' asks, keeping those of 'previous' where it can,
// records them, and says what changed from 'before'. It raises '#Refused' where the versions cannot be chosen.
relock = (directory : String, previous : Array[locks.#Entry], before : Array[locks.#Entry]) <- (
	_ : #Repositories,
	_ : #Files,
	_ : #Console,
	_ : #Fail[#Refused],
) -> () {
	asked = project(directory)
	chosen = resolution.resolve(asked.requirements, previous, asked.overrides, replaced = asked.replaced)
	entries = arrays.map(chosen, (package) {
		locks.#Entry(
			name      = package.name,
			url       = package.url,
			directory = package.directory,
			version   = options.map(package.version, (version) { version.text }),
			commit    = package.commit,
			hash      = package.hash,
		)
	})
	report(before, entries)
	refusals.or_refuse(() { record(paths.join(directory, "i.lock"), entries) })
}

// Writes the lock, unless it says the same already, and removes it where there is nothing to record.
record = (file : String, entries : Array[locks.#Entry]) <- (files : #Files) -> () {
	text = locks.to_text(entries)
	@if(arrays.is_empty(entries), files.delete(file), {
		@if(files.exists(file) && files.read(file) == text, (), files.write(file, text))
	})
}

// fetch fetches what the lock of the project that 'path' names records, and checks it against its hashes. It raises
// '#Refused' where the project asks for packages of repositories but has no lock, or a repository does not give what
// the lock records.
fetch = (path : String) <- (
	_     : #Commands,
	files : #Files,
	_     : #Random,
	_     : #Console,
	_     : #Process,
	_     : #Foreign,
	_     : #Fail[#Refused],
) -> () {
	directory = directory_of(path)
	asked = project(directory)
	file = paths.join(directory, "i.lock")
	@if(
		files.exists(file) || arrays.is_empty(asked.requirements),
		(),
		refusals.refuse("There is no '" <> file <> "', which would say what to fetch. Run 'i lock'."),
	)
	entries = read_lock(file)
	repositories.live(cache(), entries, () <- (repositories : #Repositories) {
		arrays.each(entries, (entry) {
			repositories.package(entry.url, entry.directory, entry.commit)
			|> (#InvalidPackage(message = message)) { refusals.refuse(message) }
			 & (package : #Package) {
				@if(
					package.name == entry.name,
					(),
					refusals.refuse("'i.lock' names '" <> entry.name <> "', and its repository has '" <> package.name <> "'."),
				)
			 }
		})
	})
}

// Says on standard error what the new lock changes.
report = (before : Array[locks.#Entry], after : Array[locks.#Entry]) <- (console : #Console) -> () {
	arrays.each(after, (entry) {
		arrays.find(before, (other) { other.name == entry.name })
		|> (#None()) { console.write_error("Locked '" <> entry.name <> "' " <> label(entry) <> "\n") }
		 & (#Some(old) ? old.commit != entry.commit) {
			console.write_error("Changed '" <> entry.name <> "' from " <> label(old) <> " to " <> label(entry) <> "\n")
		 }
		 & (#Some(_)) { () }
	})
	arrays.each(before, (entry) {
		kept = arrays.exists(after, (other) { other.name == entry.name })
		@if(kept, (), console.write_error("Removed '" <> entry.name <> "' from i.lock\n"))
	})
}

// What the lock records of a package, as a message names it: its version, or the commit where no release names it.
label = (entry : locks.#Entry) -> String {
	entry.version
	|> (#Some(version)) { "'" <> version <> "'" }
	 & (#None()) { "commit '" <> strings.take(entry.commit, 12) <> "'" }
}

// read_lock returns the packages that the lock in 'file' records, or none where there is no such file. It raises
// '#Refused' where the lock cannot be read.
read_lock = (file : String) <- (files : #Files, _ : #Fail[#Refused]) -> Array[locks.#Entry] {
	@if(files.exists(file), locks.parse(refusals.or_refuse(() { files.read(file) }), file), arrays.of())
}

// directory_of returns the directory of the project that a command names: a directory, or its 'i.toml'.
directory_of = (path : String) -> String {
	@if(paths.name(path) == "i.toml", {
		above = paths.directory(path)
		@if(above == "", ".", above)
	}, path)
}

// What the program in 'directory' asks of repositories.
project = (directory : String) <- (_ : #Files, _ : #Fail[#Refused]) -> #Project {
	root = manifest_in(directory)
	overrides = maps.from_array(root.overrides)
	visited = sets.from_array(arrays.of(paths.normalize(directory)))
	(required, _) = local_requirements(directory, directory, root, overrides, visited)
	replaced = arrays.choose(root.overrides, ((name, source)) {
		source
		|> (manifests.#Directory(path = path)) {
			next = paths.normalize(paths.join(directory, path))
			(theirs, _) = local_requirements(directory, next, manifest_in(next), overrides, sets.from_array(arrays.of(next)))
			#Some((name, theirs))
		}
		 & (_) { #None() }
	})
	#Project(requirements = required, overrides = root.overrides, replaced = replaced)
}

// manifest_in returns the manifest in a directory. It raises '#Refused' where there is none, or it cannot be read.
manifest_in = (directory : String) <- (files : #Files, _ : #Fail[#Refused]) -> manifests.#Manifest {
	file = paths.join(directory, "i.toml")
	@if(files.exists(file), (), refusals.refuse("There is no '" <> file <> "'."))
	manifests.parse(refusals.or_refuse(() { files.read(file) }), file)
}

// What a package in a directory, and the packages that it reaches by path, ask of repositories, and the directories
// that are done, so that each is read once. An override of the root takes the place of a dependency, and its path
// starts at the root.
local_requirements = (
	root      : String,
	directory : String,
	manifest  : manifests.#Manifest,
	overrides : #Map[String, manifests.Source],
	visited   : #Set[String],
) <- (_ : #Files, _ : #Fail[#Refused]) -> (Array[resolution.#Requirement], #Set[String]) {
	arrays.fold(manifest.dependencies, (arrays.of(), visited), (
		(found : Array[resolution.#Requirement], done : #Set[String]),
		(name, declared),
	) {
		(base, asked) = maps.get(overrides, name)
			|> (#Some(replacement)) { (root, replacement) }
			 & (#None()) { (directory, declared) }
		asked
		|> (git : manifests.#Git) {
			requirement = resolution.#Requirement(name = name, git = git, by = manifest.name, from = #None())
			(arrays.append(found, arrays.of(requirement)), done)
		}
		 & (manifests.#Directory(path = path)) {
			next = paths.normalize(paths.join(base, path))
			@if(sets.contains(done, next), (found, done), {
				(more, after) = local_requirements(root, next, manifest_in(next), overrides, sets.add(done, next))
				(arrays.append(found, more), after)
			})
		 }
		 & (_ : manifests.#Toolchain | manifests.#NuGet | manifests.#Assembly) { (found, done) }
	})
}

// cache returns the directory of the cache: that of the variable 'I_PACKAGES', which names an absolute path, or
// '.i/packages' in the home directory. It raises '#Refused' for a path that is not absolute.
cache = () <- (process : #Process, _ : #Foreign, _ : #Fail[#Refused]) -> String {
	process.variable("I_PACKAGES")
	|> options.filter((path) { path != "" })
	|> (#None()) { paths.join(home(), ".i", "packages") }
	 & (#Some(path) ? paths.is_absolute(path)) { path }
	 & (#Some(path)) { refusals.refuse("I_PACKAGES must be an absolute path, and '" <> path <> "' is not one.") }
}
