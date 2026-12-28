// SPDX-License-Identifier: GPL-3.0-or-later

// Changes of what a manifest depends on, each followed by the lock. Where the new manifest cannot be locked, it goes
// back to what it was.

(
	pm/commands/locking,
	pm/edits,
	pm/locks,
	pm/manifests,
	(#Sources) = pm/nuget,
	(#Refused) = pm/refusals,
	(#InvalidPackage, #Package, #Repositories) = pm/repositories,
	(Spec) = pm/specs,
	pm/versions,
)

(
	add,
	remove,
	update,
)

// A dependency as it goes into a manifest, and what is said once it is there.
#Entry = (key = String, value = String, message = String)

// add adds what 'asked' names to the manifest, or changes what it has of them, and locks the project. 'subdirectory' is
// the directory of the package of a repository in it, and 'is_shipped' reports whether the toolchain has a package of a
// name. It raises '#Refused', and leaves the manifest as it was, where a package cannot be added or the project cannot
// be locked.
add = [N](directory : String, asked : Array[String], subdirectory : String, is_shipped : (String) <- (..N) -> Bool) <- (
	_       : #Repositories,
	_       : #Sources,
	_       : #Files,
	console : #Console,
	_       : #Fail[#Refused],
) -> () {
	before = manifest_text(directory)
	(after, messages) = arrays.fold(asked, (before, arrays.of()), (
		(text : String, messages : Array[String]),
		written,
	) {
		manifest = manifests.parse(text, paths.join(directory, "i.toml"))
		entry = entry_of(directory, manifest, specs.parse(written, is_shipped), subdirectory)
		(edits.set(text, entry.key, entry.value), arrays.append(messages, arrays.of(entry.message)))
	})
	change(directory, before, after, locked_packages(directory))
	arrays.each(messages, (message) { console.write_error(message <> "\n") })
}

// remove takes the dependencies of these names from the manifest, and locks the project. It raises '#Refused' where the
// manifest has no dependency of a name, or what is left cannot be locked.
remove = (directory : String, names : Array[String]) <- (
	_       : #Repositories,
	_       : #Files,
	console : #Console,
	_       : #Fail[#Refused],
) -> () {
	before = manifest_text(directory)
	manifest = manifests.parse(before, paths.join(directory, "i.toml"))
	keys = arrays.map(names, (name) {
		key_of(manifest, name)
		|> (#Some(key)) { key }
		 & (#None()) { refusals.refuse("'" <> manifest.name <> "' has no dependency '" <> name <> "'.") }
	})
	after = arrays.fold(keys, before, edits.remove)
	change(directory, before, after, locked_packages(directory))
	arrays.each(keys, (key) { console.write_error("Removed '" <> key <> "' from i.toml\n") })
}

// update takes the newest versions that 'i.toml' allows, of the named packages or of all. The lock takes those of git
// repositories, and the manifest those of NuGet packages, whose ranges NuGet takes the oldest version of. It raises
// '#Refused' for a name that the project does not have, and where the project cannot be locked.
update = (directory : String, names : Array[String]) <- (
	_       : #Repositories,
	sources : #Sources,
	_       : #Files,
	console : #Console,
	_       : #Fail[#Refused],
) -> () {
	before = manifest_text(directory)
	manifest = manifests.parse(before, paths.join(directory, "i.toml"))
	previous = locked_packages(directory)
	arrays.each(names, (name) {
		is_known = options.is_some(key_of(manifest, name)) || arrays.exists(previous, (entry) { entry.name == name })
		@if(is_known, (), refusals.refuse("'" <> name <> "' is neither a dependency of '" <> manifest.name <> "' nor in i.lock."))
	})
	is_named = (key : String) -> Bool {
		arrays.is_empty(names) || arrays.exists(names, (name) { strings.to_lower(name) == strings.to_lower(key) })
	}
	(after, messages) = arrays.fold(manifest.dependencies, (before, arrays.of()), (
		(text : String, messages : Array[String]),
		(key, source),
	) {
		source
		|> (manifests.#NuGet(range = written) ? is_named(key)) {
			raised = newest(arrays.choose(sources.versions(key).versions, versions.parse), #Some(parse_range(written)))
				|> (#Some(version)) { versions.raised(written, version) }
				 & (#None()) { written }
			@if(raised == written, (text, messages), {
				message = "Changed '" <> key <> "' from '" <> written <> "' to '" <> raised <> "'"
				(edits.set(text, key, quoted(raised)), arrays.append(messages, arrays.of(message)))
			})
		}
		 & (_) { (text, messages) }
	})
	// Without what the lock has of them, the resolver takes the newest versions of those that are named.
	kept = arrays.filter(previous, (entry) { not(arrays.is_empty(names) || arrays.contains(names, entry.name)) })
	change(directory, before, after, previous, kept = kept)
	arrays.each(messages, (message) { console.write_error(message <> "\n") })
}

// Writes the new manifest and locks it, or restores the old one where it cannot be locked. 'previous' is the lock, and
// 'kept' are those of its packages whose versions stay where they can.
change = (
	directory : String,
	before    : String,
	after     : String,
	previous  : Array[locks.#Entry],
	kept      : Array[locks.#Entry] = previous,
) <- (_ : #Repositories, files : #Files, _ : #Console, _ : #Fail[#Refused]) -> () {
	file = paths.join(directory, "i.toml")
	@if(after == before, (), refusals.or_refuse(() { files.write(file, after) }))
	catch(() { locking.relock(directory, kept, previous) })
	|> (#Ok(_)) { () }
	 & (#Error(#Refused(message = message))) {
		@if(after == before, (), refusals.or_refuse(() { files.write(file, before) }))
		refusals.refuse(message)
	 }
}

// The text of the manifest of a project, which can be edited.
manifest_text = (directory : String) <- (files : #Files, _ : #Fail[#Refused]) -> String {
	file = paths.join(directory, "i.toml")
	@if(files.exists(file), (), refusals.refuse("There is no '" <> file <> "'."))
	text = refusals.or_refuse(() { files.read(file) })
	_ = manifests.parse(text, file)
	@if(edits.is_inline(text), refusals.refuse("Write [dependencies] in '" <> file <> "' as a table, so that i can edit it."), ())
	text
}

// The packages of the lock of a project, or none where it has no lock.
locked_packages = (directory : String) <- (_ : #Files, _ : #Fail[#Refused]) -> Array[locks.#Entry] {
	locking.read_lock(paths.join(directory, "i.lock"))
}

// What the manifest gets for a spec.
entry_of = (directory : String, manifest : manifests.#Manifest, spec : Spec, subdirectory : String) <- (
	_ : #Repositories,
	_ : #Sources,
	_ : #Files,
	_ : #Fail[#Refused],
) -> #Entry {
	in_repository = spec |> (specs.#Repository(..)) { #True() } & (_) { #False() }
	@if(subdirectory == "" || in_repository, (), refusals.refuse("'--directory' names a directory of a git repository."))
	spec
	|> (specs.#Directory(path = path)) { directory_entry(directory, path) }
	 & (specs.#Toolchain(name = name)) { toolchain_entry(name) }
	 & (specs.#NuGet(id = id, range = range)) { nuget_entry(manifest, id, range) }
	 & (specs.#Package(name = name, range = range)) { named_entry(manifest, name, range) }
	 & (specs.#Repository(url = url, constraint = constraint)) { repository_entry(url, subdirectory, constraint) }
}

directory_entry = (directory : String, path : String) <- (_ : #Files, _ : #Fail[#Refused]) -> #Entry {
	package = locking.manifest_in(path)
	// The manifest names the path from its own directory, and the command from the current one.
	relative = paths.relative(directory, path)
	@if(relative == ".", refusals.refuse("A program cannot depend on itself."), ())
	message = "Added '" <> package.name <> "' from '" <> relative <> "'"
	#Entry(key = package.name, value = "{ path = " <> quoted(relative) <> " }", message = message)
}

toolchain_entry = (name : String) <- (_ : #Fail[#Refused]) -> #Entry {
	@if(name == "std", refusals.refuse("'std' is a part of every program."), ())
	#Entry(key = name, value = "{ toolchain = true }", message = "Added '" <> name <> "' of the toolchain")
}

// A name that the manifest has from a repository keeps its source; any other is that of a NuGet package.
named_entry = (manifest : manifests.#Manifest, name : String, range : Option[String]) <- (
	_ : #Repositories,
	_ : #Sources,
	_ : #Fail[#Refused],
) -> #Entry {
	arrays.find(manifest.dependencies, ((other, _)) { other == name })
	|> (#Some((_, manifests.#Git(url = url, directory = directory, ..)))) {
		repository_entry(url, directory, options.map(range, (text) { manifests.#Range(text = text) }))
	}
	 & (#Some((_, manifests.#NuGet(..)))) { nuget_entry(manifest, name, range) }
	 & (#Some((_, _ : manifests.#Directory | manifests.#Toolchain | manifests.#Assembly))) {
		refusals.refuse(
			"'" <> name <> "' is a dependency already, from elsewhere. Remove it, or write 'nuget:" <> name
				<> "' for a NuGet package.",
		)
	 }
	 & (#None()) { nuget_entry(manifest, name, range) }
}

nuget_entry = (manifest : manifests.#Manifest, id : String, range : Option[String]) <- (
	sources : #Sources,
	_       : #Fail[#Refused],
) -> #Entry {
	parsed = options.map(range, parse_range)
	range
	|> (#Some(written) ? strings.contains(written, "||")) {
		refusals.refuse("A version of a NuGet package is one range, without '||'.")
	}
	 & (_) { () }
	listing = sources.versions(id)
	taken = newest(arrays.choose(listing.versions, versions.parse), parsed)
		|> (#Some(version)) { version }
		 & (#None()) { refuse_none(listing.id, listing.versions, range) }
	written = range |> (#None()) { "^" <> taken.text } & (#Some(asked)) { versions.raised(asked, taken) }
	key = options.default_value(key_of(manifest, listing.id), listing.id)
	#Entry(key = key, value = quoted(written), message = "Added '" <> key <> "' '" <> written <> "'")
}

repository_entry = (url : String, subdirectory : String, constraint : Option[manifests.Constraint]) <- (
	_ : #Repositories,
	_ : #Fail[#Refused],
) -> #Entry {
	constraint
	|> (#Some(manifests.#Commit(hash))) { commit_entry(url, subdirectory, hash) }
	 & (#Some(manifests.#Range(text))) { release_entry(url, subdirectory, #Some(text)) }
	 & (#None()) { release_entry(url, subdirectory, #None()) }
}

// What the manifest gets for a repository at the newest release that the range takes, or without a range at the newest
// release. A repository that has no release is then taken at its latest commit.
release_entry = (url : String, subdirectory : String, range : Option[String]) <- (
	repositories : #Repositories,
	_            : #Fail[#Refused],
) -> #Entry {
	releases = repositories.releases(url, subdirectory)
	@if(arrays.is_empty(releases) && options.is_none(range), {
		commit_entry(url, subdirectory, repositories.head(url), note = ", which has no release")
	}, {
		tagged = arrays.map(releases, ((version, _)) { version })
		taken = newest(tagged, options.map(range, parse_range))
			|> (#Some(version)) { version }
			 & (#None()) { refuse_none(url, arrays.map(tagged, (version) { version.text }), range) }
		release = arrays.find(releases, ((version, _)) { version.text == taken.text })
			|> (#Some((_, hash))) { hash }
			 & (#None()) { panic("dependencies.release_entry: a release that was listed has gone.") }
		package = usable_package(url, subdirectory, release)
		written = options.default_value(range, "^" <> taken.text)
		value = git_value(url, subdirectory, "version", written)
		message = "Added '" <> package.name <> "' '" <> written <> "' from '" <> url <> "'"
		#Entry(key = package.name, value = value, message = message)
	})
}

commit_entry = (url : String, subdirectory : String, commit : String, note : String = "") <- (
	_ : #Repositories,
	_ : #Fail[#Refused],
) -> #Entry {
	package = usable_package(url, subdirectory, commit)
	message = "Added '" <> package.name <> "' at commit '" <> strings.take(commit, 12) <> "' from '" <> url <> "'"
		<> note
	#Entry(key = package.name, value = git_value(url, subdirectory, "commit", commit), message = message)
}

// The package at a commit of a repository, which a build can use.
usable_package = (url : String, subdirectory : String, commit : String) <- (
	repositories : #Repositories,
	_            : #Fail[#Refused],
) -> #Package {
	repositories.package(url, subdirectory, commit)
	|> (#InvalidPackage(message = message)) { refusals.refuse(message) }
	 & (package : #Package) { package }
}

// The newest of the versions that the range takes, or without one the newest release.
newest = (candidates : Array[versions.#Version], range : Option[versions.#Range]) -> Option[versions.#Version] {
	taken = arrays.filter(candidates, (version) {
		range |> (#Some(range)) { versions.matches(range, version) } & (#None()) { arrays.is_empty(version.pre) }
	})
	arrays.last(arrays.sort_with(taken, versions.order))
}

// Refuses where no version of a package is taken. 'texts' are the versions that it has.
refuse_none = (name : String, texts : Array[String], range : Option[String]) <- (_ : #Fail[#Refused]) -> Never {
	range
	|> (#Some(written)) { refusals.refuse("No version of '" <> name <> "' is in '" <> written <> "'.") }
	 & (#None()) {
		arrays.last(texts)
		|> (#None()) { refusals.refuse("'" <> name <> "' has no version.") }
		 & (#Some(one)) {
			refusals.refuse("'" <> name <> "' has only pre-releases. Ask for one, as in '" <> name <> "@^" <> one <> "'.")
		 }
	 }
}

parse_range = (written : String) <- (_ : #Fail[#Refused]) -> versions.#Range {
	versions.parse_range(written)
	|> (#Some(range)) { range }
	 & (#None()) { refusals.refuse("'" <> written <> "' is not a range of versions.") }
}

// The key of the dependency of a name. NuGet takes a name whatever its case.
key_of = (manifest : manifests.#Manifest, name : String) -> Option[String] {
	arrays.find(manifest.dependencies, ((key, source)) {
		key == name
			|| { source |> (manifests.#NuGet(..)) { strings.to_lower(key) == strings.to_lower(name) } & (_) { #False() } }
	})
	|> options.map(((key, _)) { key })
}

git_value = (url : String, subdirectory : String, kind : "version" | "commit", value : String) -> String {
	inside = @if(subdirectory == "", "", ", directory = " <> quoted(subdirectory))
	"{ git = " <> quoted(url) <> inside <> ", " <> kind <> " = " <> quoted(value) <> " }"
}

// A string of TOML.
quoted = (text : String) -> String {
	"\"" <> strings.replace(strings.replace(text, "\\", "\\\\"), "\"", "\\\"") <> "\""
}
