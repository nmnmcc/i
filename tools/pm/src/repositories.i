// SPDX-License-Identifier: GPL-3.0-or-later

// Packages of git repositories: their releases, and their files at a commit, which the cache keeps. 'live' runs git;
// tests provide releases and packages of their own.

(
	pm/locks,
	pm/manifests,
	(#Refused) = pm/refusals,
	pm/versions,
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/scopes,
	std/concurrency/states,
	(if, not) = std/core,
	(Bytes) = std/data/bytes,
	binary = std/data/bytes,
	std/data/encoding,
	std/data/hashes,
	std/data/strings,
	(catch) = std/failures,
	(csharp) = std/languages,
	options = (#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	commands = (#Command, #Commands, #NotStarted) = std/system/commands,
	console  = (#Console) = std/system/console,
	(#Files) = std/system/files,
	std/system/paths,
	random = (#Random) = std/system/random,
)

(
	#Package(..),
	#Unusable(..),
	#Repositories(..),
	live,
	directory_in_cache,
	same_repository,
	hash_of,
	portable,
)

// A package at a commit: its name, what it and the packages in its directory ask of git repositories, and the hash of
// its files.
#Package = (name = String, requirements = Array[(String, manifests.#Git)], hash = String)

// A commit whose files are no package that a build can use, and why. Another commit of the repository can be one.
#Unusable = (message = String)

#Repositories = (
	// The releases of the package in a directory of a repository, by the tags of its versions, with their commits.
	releases = (url : String, directory : String) <- (#Fail[#Refused]) -> Array[(versions.#Version, String)],
	// The package in a directory of a repository at a commit, which the cache then keeps.
	package = (url : String, directory : String, commit : String) <- (#Fail[#Refused]) -> #Package | #Unusable,
	// The latest commit of the default branch of a repository.
	head = (url : String) <- (#Fail[#Refused]) -> String,
)

--- csharp
using System;
using System.IO;
using System.Runtime.InteropServices;

// Files of a package of the cache are read-only, so that nothing changes them by mistake.
public static void Protect(string directory)
{
    foreach (var file in Directory.EnumerateFiles(directory, "*", SearchOption.AllDirectories))
        File.SetAttributes(file, File.GetAttributes(file) | FileAttributes.ReadOnly);
}

--- i
// The repositories that git reaches, with the packages in the directory 'cache'. A package that 'locked' records and
// the cache has is read from there, without the repository. What was asked for once is kept, so that a search that
// goes back does not fetch it again.
live = [A, N](cache : String, locked : Array[locks.#Locked], body : () <- (..N, #Repositories) -> A) <- (
	runner  : #Commands,
	disk    : #Files,
	numbers : #Random,
	screen  : #Console,
	foreign : #Foreign,
) -> A {
	states.cell(maps.empty(), (
		listed : () -> #Map[String, #Map[String, String]],
		keep   : (#Map[String, #Map[String, String]]) -> (),
		_      : ((#Map[String, #Map[String, String]]) -> #Map[String, #Map[String, String]]) -> #Map[String, #Map[String, String]],
	) -> A {
		states.cell(maps.empty(), (
			read     : () -> #Map[String, #Package | #Unusable],
			remember : (#Map[String, #Package | #Unusable]) -> (),
			_        : ((#Map[String, #Package | #Unusable]) -> #Map[String, #Package | #Unusable]) -> #Map[String, #Package | #Unusable],
		) -> A {
			tags = (url : String) <- (_ : #Fail[#Refused]) -> #Map[String, String] {
				maps.get(listed(), url)
				|> (#Some(found)) { found }
				 & (#None()) {
					found = tags_of(git(arrays.of("ls-remote", "--tags", "--", url), no_repository()) <- (runner))
					keep(maps.insert(listed(), url, found))
					found
				 }
			}
			body() <- (#Repositories(
				releases = (url : String, directory : String) <- (_ : #Fail[#Refused]) -> Array[(versions.#Version, String)] {
					releases_of(tags(url), directory)
				},
				head = (url : String) <- (_ : #Fail[#Refused]) -> String {
					head_of(url, git(arrays.of("ls-remote", "--", url, "HEAD"), no_repository()) <- (runner))
				},
				package = (url : String, directory : String, commit : String) <- (_ : #Fail[#Refused]) -> #Package | #Unusable {
					key = url <> "\n" <> directory <> "\n" <> commit
					maps.get(read(), key)
					|> (#Some(found)) { found }
					 & (#None()) {
						found = package_of(cache, locked, url, directory, commit) <- (runner, disk, numbers, screen, foreign)
						remember(maps.insert(read(), key, found))
						found
					 }
				},
			))
		})
	})
}

// The commit of each tag, from the lines of 'git ls-remote --tags'. An annotated tag has a second line, ending in
// '^{}', with the commit that it names.
tags_of = (output : String) -> #Map[String, String] {
	arrays.fold(strings.lines(output), maps.empty(), (found : #Map[String, String], line : String) -> #Map[String, String] {
		parts = strings.split(line, "\t")
		(arrays.get(parts, 0), arrays.get(parts, 1))
		|> ((#Some(commit), #Some(reference))) {
			strings.starts_with(reference, "refs/tags/")
			|> (#True()) {
				written = strings.skip(reference, strings.length("refs/tags/"))
				name = @if(strings.ends_with(written, "^{}"), strings.take(written, strings.length(written) - 3), written)
				maps.insert(found, name, commit)
			}
			 & (#False()) { found }
		}
		 & (_) { found }
	})
}

// The commit of 'HEAD', from the output of 'git ls-remote'.
head_of = (url : String, output : String) <- (_ : #Fail[#Refused]) -> String {
	line = options.default_value(arrays.first(strings.lines(output)), "")
	strings.index_of(line, "\t")
	|> (#Some(end)) { strings.take(line, end) }
	 & (#None()) { refusals.refuse(url <> " has no commit on its default branch.") }
}

// The releases that the tags of a repository name: 'v1.2.3' for the package at its root, and 'directory/v1.2.3' for one
// in a directory.
releases_of = (tags : #Map[String, String], directory : String) -> Array[(versions.#Version, String)] {
	prefix = @if(directory == "", "v", directory <> "/v")
	arrays.flat_map(maps.to_array(tags), (tag : (String, String)) -> Array[(versions.#Version, String)] {
		strings.starts_with(tag.0, prefix)
		|> (#True()) {
			versions.version(strings.skip(tag.0, strings.length(prefix)))
			// A release has a semantic version, which has no fourth number.
			|> (#Some(found)) { @if(options.is_none(found.revision), arrays.of((found, tag.1)), arrays.of()) }
			 & (#None()) { arrays.of() }
		}
		 & (#False()) { arrays.of() }
	})
}

package_of = (cache : String, locked : Array[locks.#Locked], url : String, directory : String, commit : String) <- (
	runner  : #Commands,
	disk    : #Files,
	numbers : #Random,
	screen  : #Console,
	foreign : #Foreign,
	_       : #Fail[#Refused],
) -> #Package | #Unusable {
	known = arrays.find(locked, (entry : locks.#Locked) -> Bool {
		same_repository(entry.url, url) && entry.directory == directory && entry.commit == commit
	})
	known
	|> (#Some(entry)) {
		kept = directory_in_cache(cache, entry.name, entry.hash)
		disk.exists(kept <> "/i.toml")
		|> (#True()) { described(kept, entry.hash) <- (disk) }
		 & (#False()) { fetch(cache, url, directory, commit, #Some(entry.hash)) <- (runner, disk, numbers, screen, foreign) }
	}
	 & (#None()) { fetch(cache, url, directory, commit, #None()) <- (runner, disk, numbers, screen, foreign) }
}

// Fetches the files of a package at a commit into the cache. 'expected' is the hash that the lock records.
fetch = (cache : String, url : String, directory : String, commit : String, expected : Option[String]) <- (
	runner  : #Commands,
	disk    : #Files,
	numbers : #Random,
	screen  : #Console,
	foreign : #Foreign,
	_       : #Fail[#Refused],
) -> #Package | #Unusable {
	screen.write_error("Fetching " <> url <> @if(directory == "", "", " (" <> directory <> ")") <> " at " <> strings.take(commit, 12) <> "\n")
	scopes.run(() {
		work = refusals.of_files(() { disk.temporary_directory("i-fetch-") })
		repository = work <> "/repository"
		variables = variables_in(repository)
		format = @if(strings.length(commit) == 64, arrays.of("--object-format=sha256"), arrays.of())
		_ = git(arrays.append(arrays.append(arrays.of("init", "--quiet"), format), arrays.of(repository)), variables) <- (runner)
		// Bytes come out as they were committed: no line endings or filters of the repository or of the computer.
		refusals.of_files(() {
			disk.create_directory(repository <> "/.git/info")
			disk.write(repository <> "/.git/info/attributes", "* -text -eol -filter -ident -working-tree-encoding\n")
		})
		shallow = git_status(arrays.of("-C", repository, "fetch", "--quiet", "--depth", "1", "--", url, commit), variables) <- (runner)
		// A server that does not give a commit by its hash gives its branches and tags.
		@if(shallow.status == 0, (), {
			every = arrays.of("-C", repository, "fetch", "--quiet", "--tags", "--", url, "+refs/heads/*:refs/remotes/origin/*")
			_ = git(every, variables) <- (runner)
			()
		})
		checkout = arrays.of(
			"-C",
			repository,
			"-c",
			"core.autocrlf=false",
			"-c",
			"core.symlinks=false",
			"-c",
			"core.hooksPath=/dev/null",
			"checkout",
			"--quiet",
			"--detach",
			commit,
		)
		_ = git(checkout, variables) <- (runner)
		listing = git(arrays.of("-C", repository, "ls-tree", "-r", "-z", "--full-tree", commit), variables) <- (runner)
		at = url <> @if(directory == "", "", " (" <> directory <> ")") <> " at " <> strings.take(commit, 12)
		root = @if(directory == "", repository, repository <> "/" <> directory)
		found = contents_of(root, package_paths(listing, directory), at) <- (disk)
		found
		|> (#Unusable(message = message)) { #Unusable(message = message) }
		 & (contents : Array[(String, Bytes)]) {
			hash = hash_of(contents)
			expected
			|> (#Some(recorded)) {
				@if(recorded == hash, (), refusals.refuse(at <> " has other files than i.lock records: " <> hash <> " and not " <> recorded <> "."))
			}
			 & (#None()) { () }
			described_by = manifest_of(root <> "/i.toml", at <> ": i.toml") <- (disk)
			described_by
			|> (#Unusable(message = message)) { #Unusable(message = message) }
			 & (manifest : manifests.#Manifest) {
				final = directory_in_cache(cache, manifest.name, hash)
				disk.exists(final <> "/i.toml")
				|> (#True()) { () }
				 & (#False()) { install(cache, final, contents) <- (disk, numbers, foreign) }
				described(final, hash) <- (disk)
			 }
		 }
	})
}

// The files of a package in the directory 'root' of a repository, or why a build cannot use them.
contents_of = (root : String, listed : Array[String], at : String) <- (disk : #Files, _ : #Fail[#Refused]) -> Array[(String, Bytes)] | #Unusable {
	@if(arrays.contains(listed, "i.toml"), {
		portable(listed)
		|> (#Some(problem)) { #Unusable(message = at <> ": " <> problem) }
		 & (#None()) {
			contents = arrays.map(listed, (path : String) -> (String, Bytes) {
				(path, refusals.of_files(() { disk.read_bytes(root <> "/" <> path) }))
			})
			size = arrays.fold(contents, 0, (total : Int, file : (String, Bytes)) -> Int { total + binary.length(file.1) })
			@if(size <= 500 * 1024 * 1024, contents, #Unusable(message = at <> " is larger than 500 MiB."))
		 }
	}, #Unusable(message = at <> " has no i.toml."))
}

manifest_of = (file : String, named : String) <- (disk : #Files, _ : #Fail[#Refused]) -> manifests.#Manifest | #Unusable {
	text = refusals.of_files(() { disk.read(file) })
	catch(() { manifests.manifest(text, named) })
	|> (#Ok(manifest)) { manifest }
	 & (#Error(#Refused(message = message))) { #Unusable(message = message) }
}

// Writes the files of a package into a directory of its own beside 'final', which takes that name when they are all
// there, so that the cache never has a part of a package.
install = (cache : String, final : String, contents : Array[(String, Bytes)]) <- (
	disk    : #Files,
	numbers : #Random,
	foreign : #Foreign,
	_       : #Fail[#Refused],
) -> () {
	staging = cache <> "/.staging-" <> encoding.to_hex(random.bytes(8) <- (numbers))
	refusals.of_files(() {
		disk.create_directory(staging)
		arrays.each(contents, (file : (String, Bytes)) {
			path = staging <> "/" <> file.0
			disk.create_directory(paths.directory(path))
			disk.write_bytes(path, file.1)
		})
	})
	protect(staging) <- (foreign)
	moved = catch(() { disk.rename(staging, final) })
	moved
	|> (#Ok(_)) { () }
	 & (#Error(error)) {
		// Another process can have put the same package there first.
		_ = catch(() { disk.delete_all(staging) })
		@if(disk.exists(final <> "/i.toml"), (), refusals.refuse("The cache could not keep a package in " <> final <> ". " <> refusals.explained(error)))
	 }
}

// The package in a directory of the cache.
described = (directory : String, hash : String) <- (disk : #Files, _ : #Fail[#Refused]) -> #Package | #Unusable {
	read = manifest_of(directory <> "/i.toml", directory <> "/i.toml") <- (disk)
	read
	|> (#Unusable(message = message)) { #Unusable(message = message) }
	 & (root : manifests.#Manifest) {
		catch(() { requirements_of(directory, "", root, arrays.of()) <- (disk) })
		|> (#Ok((requirements, _))) { #Package(name = root.name, requirements = requirements, hash = hash) }
		 & (#Error(#Refused(message = message))) { #Unusable(message = message) }
	 }
}

// What the package in 'inside' of the package in 'directory', and the packages that it depends on by path, ask of git
// repositories, and the directories that are done. Those packages are a part of the package.
requirements_of = (directory : String, inside : String, manifest : manifests.#Manifest, visited : Array[String]) <- (
	disk : #Files,
	_    : #Fail[#Refused],
) -> (Array[(String, manifests.#Git)], Array[String]) {
	arrays.fold(manifest.dependencies, (arrays.of(), visited), (
		(found : Array[(String, manifests.#Git)], done : Array[String]),
		(name : String, asked : manifests.Source),
	) -> (Array[(String, manifests.#Git)], Array[String]) {
		asked
		|> (git : manifests.#Git) { (arrays.append(found, arrays.of((name, git))), done) }
		 & (manifests.#Local(path = path)) {
			manifests.within(inside, path)
			|> (#None()) {
				refusals.refuse("The package '" <> manifest.name <> "' depends on '" <> name <> "' outside its directory, which a repository does not give.")
			}
			 & (#Some(nested)) {
				arrays.contains(done, nested)
				|> (#True()) { (found, done) }
				 & (#False()) {
					file = directory <> "/" <> nested <> "/i.toml"
					child = manifests.manifest(refusals.of_files(() { disk.read(file) }), file)
					(more, after) = requirements_of(directory, nested, child, arrays.append(done, arrays.of(nested)))
					(arrays.append(found, more), after)
				 }
			 }
		 }
		 & (_) { (found, done) }
	})
}

// The paths of the files of the package in 'directory', from the entries of 'git ls-tree -r -z', without symbolic
// links and submodules.
package_paths = (listing : String, directory : String) -> Array[String] {
	entries = arrays.filter(strings.split(listing, "\u{0}"), (entry : String) -> Bool { entry != "" })
	prefix = @if(directory == "", "", directory <> "/")
	arrays.flat_map(entries, (entry : String) -> Array[String] {
		// A tab ends what comes before the path, which can have tabs of its own.
		strings.index_of(entry, "\t")
		|> (#None()) { arrays.of() }
		 & (#Some(at)) {
			path = strings.skip(entry, at + 1)
			regular = strings.starts_with(entry, "100")
			@if(regular && strings.starts_with(path, prefix), arrays.of(strings.skip(path, strings.length(prefix))), arrays.of())
		 }
	})
}

// What keeps a package from being unpacked on every system: names that Windows cannot hold, and paths that differ only in
// case, which macOS and Windows take for one.
portable = (paths : Array[String]) -> Option[String] {
	named = arrays.find(paths, (path : String) -> Bool {
		arrays.exists(strings.split(path, "/"), (segment : String) -> Bool { not(portable_name(segment)) })
	})
	named
	|> (#Some(path)) { #Some("'" <> path <> "' is a name that some systems cannot hold.") }
	 & (#None()) {
		// Every directory and file, each with the spellings of it.
		every = arrays.distinct(arrays.flat_map(paths, (path : String) -> Array[String] {
			segments = strings.split(path, "/")
			arrays.map(arrays.range(0, arrays.length(segments)), (last : Int) -> String {
				strings.join(arrays.take(segments, last + 1), "/")
			})
		}))
		spellings = arrays.group_by(every, (path : String) { strings.to_lower(path) })
		arrays.find(spellings, (group : (String, Array[String])) -> Bool { arrays.length(group.1) > 1 })
		|> (#Some(group)) { #Some("'" <> strings.join(group.1, "' and '") <> "' differ only in case.") }
		 & (#None()) { #None() }
	 }
}

portable_name = (segment : String) -> Bool {
	lower = strings.to_lower(segment)
	stem = options.default_value(arrays.first(strings.split(lower, ".")), "")
	reserved = arrays.of(
		"con",
		"prn",
		"aux",
		"nul",
		"com0",
		"com1",
		"com2",
		"com3",
		"com4",
		"com5",
		"com6",
		"com7",
		"com8",
		"com9",
		"lpt0",
		"lpt1",
		"lpt2",
		"lpt3",
		"lpt4",
		"lpt5",
		"lpt6",
		"lpt7",
		"lpt8",
		"lpt9",
	)
	segment != "" && segment != "." && segment != ".." && lower != ".git"
		&& not(arrays.contains(reserved, stem))
		&& not(strings.ends_with(segment, ".")) && not(strings.ends_with(segment, " "))
		&& arrays.all(strings.chars("<>:\"\\|?*"), (character : String) -> Bool { not(strings.contains(segment, character)) })
		&& arrays.all(strings.codes(segment), (code : Int) -> Bool { code >= 32 })
}

// The hash of the files of a package, as the modules of Go have it: the SHA-256 of the lines 'hash  path' of the files,
// in the order of their paths.
hash_of = (contents : Array[(String, Bytes)]) -> String {
	sorted = arrays.sort_by(contents, (file : (String, Bytes)) { file.0 })
	lines = arrays.map(sorted, (file : (String, Bytes)) -> String {
		encoding.to_hex(hashes.sha256(file.1)) <> "  " <> file.0 <> "\n"
	})
	"sha256:" <> encoding.to_hex(hashes.sha256(strings.join(lines, "")))
}

// Where the cache keeps a package: the loader of projects finds it there by its name and hash.
directory_in_cache = (cache : String, name : String, hash : String) -> String {
	cache <> "/" <> name <> "-" <> strings.skip(hash, strings.length("sha256:"))
}

// Whether two addresses name one repository: '.git' and a '/' at the end make no difference.
same_repository = (first : String, second : String) -> Bool { bare(first) == bare(second) }

bare = (url : String) -> String {
	trimmed = @if(strings.ends_with(url, "/"), strings.take(url, strings.length(url) - 1), url)
	@if(strings.ends_with(trimmed, ".git"), strings.take(trimmed, strings.length(trimmed) - 4), trimmed)
}

// What git writes, or a refusal with what it says when it fails.
git = (arguments : Array[String], variables : Array[(String, String)]) <- (runner : #Commands, _ : #Fail[#Refused]) -> String {
	finished = git_status(arguments, variables) <- (runner)
	@if(
		finished.status == 0,
		finished.output,
		refusals.refuse("git " <> strings.join(arguments, " ") <> " failed:\n" <> strings.trim(finished.errors)),
	)
}

git_status = (arguments : Array[String], variables : Array[(String, String)]) <- (
	runner : #Commands,
	_      : #Fail[#Refused],
) -> commands.#Finished {
	// git never asks for a password here: it has no terminal to ask at, and would wait forever.
	command = #Command(
		program   = "git",
		arguments = arguments,
		directory = "",
		variables = arrays.append(variables, arrays.of(("GIT_TERMINAL_PROMPT", "0"))),
	)
	catch(() { runner.run(command, "") })
	|> (#Ok(finished)) { finished }
	 & (#Error(_ : #NotStarted)) { refusals.refuse("git was not found. Install it and make sure that it is on the path.") }
}

// The variables that make git work in 'repository' and nowhere else. A git hook, for one, has variables that name the
// repository of the user, which fetching a package would otherwise change.
variables_in = (repository : String) -> Array[(String, String)] {
	database = repository <> "/.git"
	arrays.of(
		("GIT_DIR", database),
		("GIT_WORK_TREE", repository),
		("GIT_INDEX_FILE", database <> "/index"),
		("GIT_OBJECT_DIRECTORY", database <> "/objects"),
		("GIT_COMMON_DIR", database),
		("GIT_ALTERNATE_OBJECT_DIRECTORIES", ""),
		("GIT_NAMESPACE", ""),
	)
}

// The variables of a command that reads another repository only, which no repository here configures.
no_repository = () -> Array[(String, String)] { arrays.of(("GIT_DIR", "")) }
