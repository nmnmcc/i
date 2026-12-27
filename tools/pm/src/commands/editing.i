// SPDX-License-Identifier: GPL-3.0-or-later

// 'i add', 'i remove', and 'i update': what i.toml asks for changes, and the lock with it. Where the new manifest cannot
// be locked, it goes back to what it was.

(
	pm/commands/locking,
	pm/edits,
	pm/locks,
	pm/manifests,
	nuget = (#Found, #Sources) = pm/nuget,
	(#Refused) = pm/refusals,
	repositories = (#Package, #Repositories, #Unusable) = pm/repositories,
	specs        = (#Directory, #Named, #NuGet, #Repository, #Toolchain, Spec) = pm/specs,
	pm/versions,
	std/collections/arrays,
	(if, not) = std/core,
	std/data/strings,
	(catch) = std/failures,
	(csharp) = std/languages,
	options = (#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Commands) = std/system/commands,
	(#Console) = std/system/console,
	(#Files) = std/system/files,
	std/system/paths,
	(#Process) = std/system/process,
	(#Random) = std/system/random,
)

(
	add,
	remove,
	update,
	run_add,
	run_remove,
	run_update,
)

// A dependency as it goes into a manifest, and what is said once it is there.
#Entry = (key = String, value = String, said = String)

--- csharp pure
// Whether the toolchain, which has the package manager in its directory 'pm', has a package of a name.
public static bool Ships(string name) =>
    System.IO.Directory.Exists(System.IO.Path.Combine(System.AppContext.BaseDirectory, "..", "pkgs", name));

--- i
// Runs 'add' with git and with the NuGet sources of the project that 'given' names.
run_add = (given : String, asked : Array[String], subdirectory : String) <- (
	runner  : #Commands,
	disk    : #Files,
	numbers : #Random,
	screen  : #Console,
	host    : #Process,
	foreign : #Foreign,
	_       : #Fail[#Refused],
) -> () {
	directory = locking.directory_of(given)
	previous = locked(directory) <- (disk)
	repositories.live(locking.cache() <- (host), previous, () {
		nuget.live(directory, () {
			add(directory, asked, subdirectory, (name : String) -> Bool { ships(name) })
		}) <- (runner)
	}) <- (runner, disk, numbers, screen, foreign)
}

run_remove = (given : String, names : Array[String]) <- (
	runner  : #Commands,
	disk    : #Files,
	numbers : #Random,
	screen  : #Console,
	host    : #Process,
	foreign : #Foreign,
	_       : #Fail[#Refused],
) -> () {
	directory = locking.directory_of(given)
	previous = locked(directory) <- (disk)
	repositories.live(locking.cache() <- (host), previous, () {
		remove(directory, names)
	}) <- (runner, disk, numbers, screen, foreign)
}

run_update = (given : String, names : Array[String]) <- (
	runner  : #Commands,
	disk    : #Files,
	numbers : #Random,
	screen  : #Console,
	host    : #Process,
	foreign : #Foreign,
	_       : #Fail[#Refused],
) -> () {
	directory = locking.directory_of(given)
	previous = locked(directory) <- (disk)
	repositories.live(locking.cache() <- (host), previous, () {
		nuget.live(directory, () { update(directory, names) }) <- (runner)
	}) <- (runner, disk, numbers, screen, foreign)
}

// Adds what 'asked' names to the manifest, or changes what it has of them. 'subdirectory' is the directory of the
// package of a repository in it, and 'shipped' says whether the toolchain has a package of a name.
add = (directory : String, asked : Array[String], subdirectory : String, shipped : (String) -> Bool) <- (
	_source  : #Repositories,
	_sources : #Sources,
	disk     : #Files,
	screen   : #Console,
	_        : #Fail[#Refused],
) -> () {
	before = manifest_text(directory) <- (disk)
	(after, said) = arrays.fold(asked, (before, arrays.of()), (
		(text : String, said : Array[String]),
		written : String,
	) -> (String, Array[String]) {
		manifest = manifests.manifest(text, paths.join(directory, "i.toml"))
		entry = entry_of(directory, manifest, specs.spec(written, shipped), subdirectory) <- (disk)
		(edits.set(text, entry.key, entry.value), arrays.append(said, arrays.of(entry.said)))
	})
	change(directory, before, after, locked(directory) <- (disk)) <- (disk, screen)
	arrays.each(said, (line : String) { screen.write_error(line <> "\n") })
}

// Takes the dependencies of these names from the manifest.
remove = (directory : String, names : Array[String]) <- (
	_source : #Repositories,
	disk    : #Files,
	screen  : #Console,
	_       : #Fail[#Refused],
) -> () {
	before = manifest_text(directory) <- (disk)
	manifest = manifests.manifest(before, paths.join(directory, "i.toml"))
	keys = arrays.map(names, (name : String) -> String {
		key_of(manifest, name)
		|> (#Some(key)) { key }
		 & (#None()) { refusals.refuse("'" <> manifest.name <> "' has no dependency '" <> name <> "'.") }
	})
	after = arrays.fold(keys, before, (text : String, key : String) -> String { edits.remove(text, key) })
	change(directory, before, after, locked(directory) <- (disk)) <- (disk, screen)
	arrays.each(keys, (key : String) { screen.write_error("Removed " <> key <> " from i.toml\n") })
}

// Takes the newest versions that i.toml allows, of the named packages or of all. The lock takes those of git
// repositories, and the manifest, which NuGet takes the oldest version of each range from, those of NuGet.
update = (directory : String, names : Array[String]) <- (
	_source : #Repositories,
	sources : #Sources,
	disk    : #Files,
	screen  : #Console,
	_       : #Fail[#Refused],
) -> () {
	before = manifest_text(directory) <- (disk)
	manifest = manifests.manifest(before, paths.join(directory, "i.toml"))
	previous = locked(directory) <- (disk)
	arrays.each(names, (name : String) {
		known = options.is_some(key_of(manifest, name)) || arrays.exists(previous, (entry : locks.#Locked) -> Bool { entry.name == name })
		@if(known, (), refusals.refuse("'" <> name <> "' is neither a dependency of '" <> manifest.name <> "' nor in i.lock."))
	})
	named = (key : String) -> Bool {
		arrays.is_empty(names) || arrays.exists(names, (name : String) -> Bool { strings.to_lower(name) == strings.to_lower(key) })
	}
	(after, said) = arrays.fold(manifest.dependencies, (before, arrays.of()), (
		(text : String, said : Array[String]),
		(key : String, source : manifests.Source),
	) -> (String, Array[String]) {
		source
		|> (manifests.#NuGet(range = written)) {
			@if(not(named(key)), (text, said), {
				found = sources.versions(key)
				taken = newest(found, #Some(range_of(written)))
				raised = taken |> (#Some(version)) { versions.raised(written, version) } & (#None()) { written }
				@if(
					raised == written,
					(text, said),
					(
						edits.set(text, key, quoted(raised)),
						arrays.append(said, arrays.of("Changed " <> key <> " from " <> written <> " to " <> raised)),
					),
				)
			})
		}
		 & (_) { (text, said) }
	})
	// Without what the lock has of them, the resolver takes the newest versions of those that are named.
	kept = arrays.filter(previous, (entry : locks.#Locked) -> Bool {
		not(arrays.is_empty(names) || arrays.contains(names, entry.name))
	})
	change(directory, before, after, previous, kept) <- (disk, screen)
	arrays.each(said, (line : String) { screen.write_error(line <> "\n") })
}

// Writes the new manifest and locks it, or restores the old one where it cannot be locked. 'previous' is the lock, and
// 'kept' are those of its packages whose versions stay where they can.
change = (
	directory : String,
	before    : String,
	after     : String,
	previous  : Array[locks.#Locked],
	kept      : Array[locks.#Locked] = previous,
) <- (_source : #Repositories, disk : #Files, screen : #Console, _ : #Fail[#Refused]) -> () {
	file = paths.join(directory, "i.toml")
	@if(after == before, (), refusals.of_files(() { disk.write(file, after) }))
	catch(() { locking.relock(directory, kept, previous) <- (disk, screen) })
	|> (#Ok(_)) { () }
	 & (#Error(#Refused(message = message))) {
		@if(after == before, (), refusals.of_files(() { disk.write(file, before) }))
		refusals.refuse(message)
	 }
}

// The text of the manifest of a project, which can be edited.
manifest_text = (directory : String) <- (disk : #Files, _ : #Fail[#Refused]) -> String {
	file = paths.join(directory, "i.toml")
	@if(disk.exists(file), (), refusals.refuse("There is no " <> file <> "."))
	text = refusals.of_files(() { disk.read(file) })
	_ = manifests.manifest(text, file)
	@if(edits.is_inline(text), refusals.refuse(file <> ": Write [dependencies] as a table, so that i can edit it."), ())
	text
}

locked = (directory : String) <- (disk : #Files, _ : #Fail[#Refused]) -> Array[locks.#Locked] {
	locking.read_lock(paths.join(directory, "i.lock")) <- (disk)
}

// What the manifest gets for a spec.
entry_of = (directory : String, manifest : manifests.#Manifest, spec : Spec, subdirectory : String) <- (
	_source  : #Repositories,
	_sources : #Sources,
	disk     : #Files,
	_        : #Fail[#Refused],
) -> #Entry {
	in_repository = spec |> (#Repository(..)) { #True() } & (_) { #False() }
	@if(subdirectory == "" || in_repository, (), refusals.refuse("'--directory' names a directory of a git repository."))
	spec
	|> (#Directory(path = path)) { of_directory(directory, path) <- (disk) }
	 & (#Toolchain(name = name)) { of_toolchain(name) }
	 & (#NuGet(id = id, range = range)) { of_nuget(manifest, id, range) }
	 & (#Named(name = name, range = range)) { of_named(manifest, name, range) }
	 & (#Repository(url = url, range = range, commit = commit)) { of_repository(url, subdirectory, range, commit) }
}

of_directory = (directory : String, path : String) <- (disk : #Files, _ : #Fail[#Refused]) -> #Entry {
	found = locking.manifest_in(path) <- (disk)
	// The manifest names the path from its own directory, and the command from the current one.
	relative = paths.relative(directory, path)
	@if(relative == ".", refusals.refuse("A program cannot depend on itself."), ())
	#Entry(key = found.name, value = "{ path = " <> quoted(relative) <> " }", said = "Added " <> found.name <> " from " <> relative)
}

of_toolchain = (name : String) <- (_ : #Fail[#Refused]) -> #Entry {
	@if(name == "std", refusals.refuse("'std' is a part of every program."), ())
	#Entry(key = name, value = "{ toolchain = true }", said = "Added " <> name <> " of the toolchain")
}

// A name that the manifest has from a repository keeps its source; any other is that of a NuGet package.
of_named = (manifest : manifests.#Manifest, name : String, range : Option[String]) <- (
	_source  : #Repositories,
	_sources : #Sources,
	_        : #Fail[#Refused],
) -> #Entry {
	held = arrays.find(manifest.dependencies, (entry : (String, manifests.Source)) -> Bool { entry.0 == name })
	held
	|> (#Some((_, manifests.#Git(url = url, directory = directory, ..)))) { of_repository(url, directory, range, #None()) }
	 & (#Some((_, manifests.#NuGet(..)))) { of_nuget(manifest, name, range) }
	 & (#Some(_)) {
		refusals.refuse("'" <> name <> "' is a dependency already, from elsewhere. Remove it, or write 'nuget:" <> name <> "' for a NuGet package.")
	 }
	 & (#None()) { of_nuget(manifest, name, range) }
}

of_nuget = (manifest : manifests.#Manifest, id : String, range : Option[String]) <- (
	sources : #Sources,
	_       : #Fail[#Refused],
) -> #Entry {
	parsed = options.map(range, (written : String) -> versions.#Range { range_of(written) })
	@if(
		options.map(range, (written : String) -> Bool { strings.contains(written, "||") }) == #Some(#True()),
		refusals.refuse("A version of a NuGet package is one range, without '||'."),
		(),
	)
	found = sources.versions(id)
	taken = newest(found, parsed)
		|> (#Some(version)) { version }
		 & (#None()) { none_taken(found.id, found.versions, range) }
	written = range |> (#None()) { "^" <> taken.text } & (#Some(asked)) { versions.raised(asked, taken) }
	key = options.default_value(key_of(manifest, found.id), found.id)
	#Entry(key = key, value = quoted(written), said = "Added " <> key <> " " <> written)
}

of_repository = (url : String, subdirectory : String, range : Option[String], commit : Option[String]) <- (
	source : #Repositories,
	_      : #Fail[#Refused],
) -> #Entry {
	commit
	|> (#Some(hash)) { at_commit(url, subdirectory, hash, "") }
	 & (#None()) {
		releases = source.releases(url, subdirectory)
		@if(arrays.is_empty(releases) && options.is_none(range), {
			at_commit(url, subdirectory, source.head(url), ", which has no release")
		}, {
			parsed = options.map(range, (written : String) -> versions.#Range { range_of(written) })
			found = #Found(id = url, versions = arrays.map(releases, (release : (versions.#Version, String)) { release.0.text }))
			taken = newest(found, parsed)
				|> (#Some(version)) { version }
				 & (#None()) { none_taken(url, found.versions, range) }
			release = arrays.find(releases, (release : (versions.#Version, String)) -> Bool { release.0.text == taken.text })
				|> (#Some(release)) { release.1 }
				 & (#None()) { panic("editing: a release has gone.") }
			package = package_at(url, subdirectory, release)
			written = options.default_value(range, "^" <> taken.text)
			value = git_value(url, subdirectory, "version", written)
			#Entry(key = package.name, value = value, said = "Added " <> package.name <> " " <> written <> " from " <> url)
		})
	 }
}

at_commit = (url : String, subdirectory : String, commit : String, note : String) <- (
	_source : #Repositories,
	_       : #Fail[#Refused],
) -> #Entry {
	package = package_at(url, subdirectory, commit)
	said = "Added " <> package.name <> " at commit " <> strings.take(commit, 12) <> " from " <> url <> note
	#Entry(key = package.name, value = git_value(url, subdirectory, "commit", commit), said = said)
}

package_at = (url : String, subdirectory : String, commit : String) <- (source : #Repositories, _ : #Fail[#Refused]) -> #Package {
	source.package(url, subdirectory, commit)
	|> (#Unusable(reason = reason)) { refusals.refuse(reason) }
	 & (package : #Package) { package }
}

// The newest version that the range takes, or without one the newest release.
newest = (found : #Found, range : Option[versions.#Range]) -> Option[versions.#Version] {
	parsed = arrays.flat_map(found.versions, (text : String) { options.to_array(versions.version(text)) })
	taken = arrays.filter(parsed, (version : versions.#Version) -> Bool {
		range |> (#Some(given)) { versions.matches(given, version) } & (#None()) { arrays.is_empty(version.pre) }
	})
	arrays.last(arrays.sort_with(taken, (left : versions.#Version, right : versions.#Version) -> Int { versions.order(left, right) }))
}

none_taken = (name : String, found : Array[String], range : Option[String]) <- (_ : #Fail[#Refused]) -> Never {
	range
	|> (#Some(written)) { refusals.refuse("No version of " <> name <> " is in " <> written <> ".") }
	 & (#None()) {
		options.default_value(arrays.last(found), "")
		|> ("") { refusals.refuse(name <> " has no version.") }
		 & (one) { refusals.refuse(name <> " has only pre-releases. Ask for one, as in '" <> name <> "@^" <> one <> "'.") }
	 }
}

range_of = (written : String) <- (_ : #Fail[#Refused]) -> versions.#Range {
	versions.range(written)
	|> (#Some(range)) { range }
	 & (#None()) { refusals.refuse("'" <> written <> "' is not a range of versions.") }
}

// The key of the dependency of a name. NuGet takes a name whatever its case.
key_of = (manifest : manifests.#Manifest, name : String) -> Option[String] {
	found = arrays.find(manifest.dependencies, (entry : (String, manifests.Source)) -> Bool {
		entry.0 == name
			|| { entry.1 |> (manifests.#NuGet(..)) { strings.to_lower(entry.0) == strings.to_lower(name) } & (_) { #False() } }
	})
	options.map(found, (entry : (String, manifests.Source)) -> String { entry.0 })
}

git_value = (url : String, subdirectory : String, kind : String, version : String) -> String {
	inside = @if(subdirectory == "", "", ", directory = " <> quoted(subdirectory))
	"{ git = " <> quoted(url) <> inside <> ", " <> kind <> " = " <> quoted(version) <> " }"
}

// A string of TOML.
quoted = (text : String) -> String {
	"\"" <> strings.replace(strings.replace(text, "\\", "\\\\"), "\"", "\\\"") <> "\""
}
