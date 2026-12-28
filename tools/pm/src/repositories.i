// SPDX-License-Identifier: GPL-3.0-or-later

// Packages of git repositories: their releases, and their files at a commit, which the cache keeps. 'live' runs git;
// tests provide releases and packages of their own.

(
	pm/locks,
	pm/manifests,
	(#Refused) = pm/refusals,
	pm/repositories/package_files,
	pm/versions,
	(#Commands) = std/system/commands,
)

(
	#Package(..),
	#InvalidPackage(..),
	#Repositories(..),
	live,
	directory_in_cache,
	is_same_repository,
)

// A #Package is a package at a commit: its name, what it and the packages in its directory ask of git repositories, and
// the hash of its files.
#Package = (name = String, requirements = Array[(String, manifests.#Git)], hash = String)

// An #InvalidPackage says why the files of a commit are no package that a build can use. Another commit of the
// repository can be one.
#InvalidPackage = (message = String)

// #Repositories are git repositories of packages.
#Repositories = (
	// The releases of the package in a directory of a repository, by the tags of its versions, with their commits.
	releases = (url : String, directory : String) <- (#Fail[#Refused]) -> Array[(versions.#Version, String)],
	// The package in a directory of a repository at a commit, which the cache then keeps.
	package = (url : String, directory : String, commit : String) <- (#Fail[#Refused]) -> #Package | #InvalidPackage,
	// The latest commit of the default branch of a repository.
	head = (url : String) <- (#Fail[#Refused]) -> String,
)

// The commit of each tag of a repository.
TagIndex = #Map[String, String]

--- csharp
using System.IO;

// Files of a package of the cache are read-only, so that nothing changes them by mistake.
public static void Protect(string directory)
{
    foreach (var file in Directory.EnumerateFiles(directory, "*", SearchOption.AllDirectories))
        File.SetAttributes(file, File.GetAttributes(file) | FileAttributes.ReadOnly);
}

--- i
// live runs 'body' with the repositories that git reaches, with the packages in the directory 'cache'. A package that
// 'locked' records and the cache has is read from there, without the repository. What was asked for once is kept, so
// that a search that goes back does not fetch it again.
live = [A, N](cache : String, locked : Array[locks.#Entry], body : () <- (..N, #Repositories) -> A) <- (
	runner  : #Commands,
	files   : #Files,
	numbers : #Random,
	console : #Console,
	foreign : #Foreign,
) -> A {
	states.cell(maps.empty[String, TagIndex](), (listed, keep, _) {
		states.cell(maps.empty[(String, String, String), #Package | #InvalidPackage](), (read, remember, _) {
			tags = (url : String) <- (_ : #Fail[#Refused]) -> TagIndex {
				maps.get(listed(), url)
				|> (#Some(tags)) { tags }
				 & (#None()) {
					found = tags_of(git(arrays.of("ls-remote", "--tags", "--", url), no_repository) <- (runner))
					keep(maps.insert(listed(), url, found))
					found
				 }
			}
			body() <- (#Repositories(
				releases = (url, directory) { releases_of(tags(url), directory) },
				head     = (url) { head_of(url, git(arrays.of("ls-remote", "--", url, "HEAD"), no_repository) <- (runner)) },
				package = (url, directory, commit) {
					key = (url, directory, commit)
					maps.get(read(), key)
					|> (#Some(package)) { package }
					 & (#None()) {
						found = package_of(cache, locked, url, directory, commit) <- (runner, files, numbers, console, foreign)
						remember(maps.insert(read(), key, found))
						found
					 }
				},
			))
		})
	})
}

// ---- Releases ----

// The commit of each tag, from the lines of 'git ls-remote --tags'. An annotated tag has a second line, ending in
// '^{}', with the commit that it names.
tags_of = (output : String) -> TagIndex {
	arrays.fold(strings.lines(output), maps.empty(), (tags : TagIndex, line) {
		parts = strings.split(line, "\t")
		(arrays.get(parts, 0), arrays.get(parts, 1))
		|> ((#Some(commit), #Some(reference)) ? strings.starts_with(reference, "refs/tags/")) {
			written = strings.skip(reference, strings.length("refs/tags/"))
			name = @if(strings.ends_with(written, "^{}"), strings.take(written, strings.length(written) - 3), written)
			maps.insert(tags, name, commit)
		}
		 & (_) { tags }
	})
}

// The commit of 'HEAD', from the output of 'git ls-remote'.
head_of = (url : String, output : String) <- (_ : #Fail[#Refused]) -> String {
	line = options.default_value(arrays.first(strings.lines(output)), "")
	strings.index_of(line, "\t")
	|> (#Some(end)) { strings.take(line, end) }
	 & (#None()) { refusals.refuse("'" <> url <> "' has no commit on its default branch.") }
}

// The releases that the tags of a repository name: 'v1.2.3' for the package at its root, and 'directory/v1.2.3' for one
// in a directory.
releases_of = (tags : TagIndex, directory : String) -> Array[(versions.#Version, String)] {
	prefix = @if(directory == "", "v", directory <> "/v")
	arrays.choose(maps.to_array(tags), ((tag, commit)) {
		@if(strings.starts_with(tag, prefix), versions.parse(strings.skip(tag, strings.length(prefix))), #None())
		// A release has a semantic version, which has no fourth number.
		|> options.filter((version) { options.is_none(version.revision) })
		|> options.map((version) { (version, commit) })
	})
}

// ---- Packages ----

// The package at a commit, from the cache where the lock says that it is there.
package_of = (cache : String, locked : Array[locks.#Entry], url : String, directory : String, commit : String) <- (
	_     : #Commands,
	files : #Files,
	_     : #Random,
	_     : #Console,
	_     : #Foreign,
	_     : #Fail[#Refused],
) -> #Package | #InvalidPackage {
	arrays.find(locked, (entry) {
		is_same_repository(entry.url, url) && entry.directory == directory && entry.commit == commit
	})
	|> (#Some(entry)) {
		kept = directory_in_cache(cache, entry.name, entry.hash)
		@if(
			files.exists(kept <> "/i.toml"),
			package_in(kept, entry.hash),
			fetch(cache, url, directory, commit, expected = #Some(entry.hash)),
		)
	}
	 & (#None()) { fetch(cache, url, directory, commit) }
}

// Fetches the files of a package at a commit into the cache. 'expected' is the hash that the lock records.
fetch = (cache : String, url : String, directory : String, commit : String, expected : Option[String] = #None()) <- (
	_       : #Commands,
	files   : #Files,
	_       : #Random,
	console : #Console,
	_       : #Foreign,
	_       : #Fail[#Refused],
) -> #Package | #InvalidPackage {
	in_directory = @if(directory == "", "", " (" <> directory <> ")")
	short = strings.take(commit, 12)
	// The package, as the messages name it.
	at = "'" <> url <> "'" <> @if(directory == "", "", " ('" <> directory <> "')") <> " at '" <> short <> "'"
	console.write_error("Fetching " <> at <> "\n")
	scopes.run(() {
		work = refusals.or_refuse(() { files.temporary_directory("i-fetch-") })
		repository = work <> "/repository"
		variables = variables_in(repository)
		format = @if(strings.length(commit) == 64, arrays.of("--object-format=sha256"), arrays.of())
		_ = git(arrays.of("init", "--quiet", ..format, repository), variables)
		// Bytes come out as they were committed: no line endings or filters of the repository or of the computer.
		refusals.or_refuse(() {
			files.create_directory(repository <> "/.git/info")
			files.write(repository <> "/.git/info/attributes", "* -text -eol -filter -ident -working-tree-encoding\n")
		})
		shallow = git_status(arrays.of("-C", repository, "fetch", "--quiet", "--depth", "1", "--", url, commit), variables)
		// A server that does not give a commit by its hash gives its branches and tags.
		@if(shallow.status == 0, (), {
			every = arrays.of("-C", repository, "fetch", "--quiet", "--tags", "--", url, "+refs/heads/*:refs/remotes/origin/*")
			_ = git(every, variables)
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
		_ = git(checkout, variables)
		listing = git(arrays.of("-C", repository, "ls-tree", "-r", "-z", "--full-tree", commit), variables)
		root = @if(directory == "", repository, repository <> "/" <> directory)
		contents_of(root, package_paths(listing, directory), at)
		|> (invalid : #InvalidPackage) { invalid }
		 & (contents : Array[(String, Bytes)]) {
			hash = package_files.hash_of(contents)
			options.each(expected, (recorded) {
				@if(
					recorded == hash,
					(),
					refusals.refuse(at <> " has other files than i.lock records: '" <> hash <> "' and not '" <> recorded <> "'."),
				)
			})
			manifest_of(root <> "/i.toml", "i.toml of " <> url <> in_directory <> " at " <> short)
			|> (invalid : #InvalidPackage) { invalid }
			 & (manifest : manifests.#Manifest) {
				final = directory_in_cache(cache, manifest.name, hash)
				@if(files.exists(final <> "/i.toml"), (), install(cache, final, contents))
				package_in(final, hash)
			 }
		 }
	})
}

// The files of a package in the directory 'root' of a repository, or why a build cannot use them.
contents_of = (root : String, listed : Array[String], at : String) <- (
	files : #Files,
	_     : #Fail[#Refused],
) -> Array[(String, Bytes)] | #InvalidPackage {
	@if(arrays.contains(listed, "i.toml"), {
		package_files.portability_problem(listed)
		|> (#Some(problem)) { #InvalidPackage(message = at <> " cannot be used. " <> problem) }
		 & (#None()) {
			contents = arrays.map(listed, (path) { (path, refusals.or_refuse(() { files.read_bytes(root <> "/" <> path) })) })
			size = arrays.sum(arrays.map(contents, ((_, data)) { bytes.length(data) }))
			@if(size <= max_package_size, contents, #InvalidPackage(message = at <> " is larger than 500 MiB."))
		 }
	}, #InvalidPackage(message = at <> " has no i.toml."))
}

// The bytes of the files of the largest package that the cache keeps.
max_package_size = 500 * 1024 * 1024

manifest_of = (file : String, named : String) <- (
	files : #Files,
	_     : #Fail[#Refused],
) -> manifests.#Manifest | #InvalidPackage {
	text = refusals.or_refuse(() { files.read(file) })
	catch(() { manifests.parse(text, named) })
	|> (#Ok(manifest)) { manifest }
	 & (#Error(#Refused(message = message))) { #InvalidPackage(message = message) }
}

// Writes the files of a package into a directory of its own beside 'final', which takes that name when they are all
// there, so that the cache never has a part of a package.
install = (cache : String, final : String, contents : Array[(String, Bytes)]) <- (
	files : #Files,
	_     : #Random,
	_     : #Foreign,
	_     : #Fail[#Refused],
) -> () {
	staging = cache <> "/.staging-" <> encoding.to_hex(random.bytes(8))
	scopes.ensure(() {
		refusals.or_refuse(() {
			files.create_directory(staging)
			arrays.each(contents, ((name, data)) {
				path = staging <> "/" <> name
				files.create_directory(paths.directory(path))
				files.write_bytes(path, data)
			})
		})
		protect(staging)
		catch(() { files.rename(staging, final) })
		|> (#Ok(_)) { () }
		 & (#Error(error)) {
			// Another process can have put the same package there first.
			@if(
				files.exists(final <> "/i.toml"),
				(),
				refusals.refuse("The cache could not keep a package in '" <> final <> "'. " <> refusals.explained(error)),
			)
		 }
	}, () {
		// The directory is gone once it has the name 'final'. A failure to remove what is left of it would hide how the
		// writing ended, and the cache never reads a directory of this name.
		_ = catch(() { files.delete_all(staging) })
		()
	})
}

// The package in a directory of the cache.
package_in = (directory : String, hash : String) <- (_ : #Files, _ : #Fail[#Refused]) -> #Package | #InvalidPackage {
	manifest_of(directory <> "/i.toml", directory <> "/i.toml")
	|> (invalid : #InvalidPackage) { invalid }
	 & (root : manifests.#Manifest) {
		catch(() { requirements_of(directory, "", root, sets.empty()) })
		|> (#Ok((requirements, _))) { #Package(name = root.name, requirements = requirements, hash = hash) }
		 & (#Error(#Refused(message = message))) { #InvalidPackage(message = message) }
	 }
}

// What the package in 'inside' of the package in 'directory', and the packages that it depends on by path, ask of git
// repositories, and the directories that are done. Those packages are a part of the package.
requirements_of = (directory : String, inside : String, manifest : manifests.#Manifest, visited : #Set[String]) <- (
	files : #Files,
	_     : #Fail[#Refused],
) -> (Array[(String, manifests.#Git)], #Set[String]) {
	arrays.fold(manifest.dependencies, (arrays.of(), visited), (
		(found : Array[(String, manifests.#Git)], done : #Set[String]),
		(name, asked),
	) {
		asked
		|> (git : manifests.#Git) { (arrays.append(found, arrays.of((name, git))), done) }
		 & (manifests.#Directory(path = path)) {
			manifests.within(inside, path)
			|> (#None()) {
				refusals.refuse(
					"The package '" <> manifest.name <> "' depends on '" <> name
						<> "' outside its directory, which a repository does not give.",
				)
			}
			 & (#Some(nested) ? sets.contains(done, nested)) { (found, done) }
			 & (#Some(nested)) {
				file = directory <> "/" <> nested <> "/i.toml"
				child = manifests.parse(refusals.or_refuse(() { files.read(file) }), file)
				(more, after) = requirements_of(directory, nested, child, sets.add(done, nested))
				(arrays.append(found, more), after)
			 }
		 }
		 & (_ : manifests.#Toolchain | manifests.#NuGet | manifests.#Assembly) { (found, done) }
	})
}

// The paths of the files of the package in 'directory', from the entries of 'git ls-tree -r -z', without symbolic
// links and submodules.
package_paths = (listing : String, directory : String) -> Array[String] {
	prefix = @if(directory == "", "", directory <> "/")
	arrays.choose(strings.split(listing, "\u{0}"), (entry) {
		// A tab ends what comes before the path, which can have tabs of its own. Only a mode that starts with 100 is
		// that of a regular file.
		strings.index_of(entry, "\t")
		|> options.map((tab) { strings.skip(entry, tab + 1) })
		|> options.filter((path) { strings.starts_with(entry, "100") && strings.starts_with(path, prefix) })
		|> options.map((path) { strings.skip(path, strings.length(prefix)) })
	})
}

// ---- Addresses and the cache ----

// directory_in_cache returns where the cache keeps a package: the loader of projects finds it there by its name and
// hash.
directory_in_cache = (cache : String, name : String, hash : String) -> String {
	cache <> "/" <> name <> "-" <> strings.skip(hash, strings.length("sha256:"))
}

// is_same_repository reports whether two addresses name one repository: '.git' and a '/' at the end make no difference.
is_same_repository = (first : String, second : String) -> Bool { bare(first) == bare(second) }

bare = (url : String) -> String {
	trimmed = @if(strings.ends_with(url, "/"), strings.take(url, strings.length(url) - 1), url)
	@if(strings.ends_with(trimmed, ".git"), strings.take(trimmed, strings.length(trimmed) - 4), trimmed)
}

// ---- git ----

// What git writes, or a refusal with what it says when it fails.
git = (arguments : Array[String], variables : Array[(String, String)]) <- (_ : #Commands, _ : #Fail[#Refused]) -> String {
	finished = git_status(arguments, variables)
	@if(
		finished.status == 0,
		finished.output,
		refusals.refuse("'git " <> strings.join(arguments, " ") <> "' failed:\n" <> strings.trim(finished.errors)),
	)
}

git_status = (arguments : Array[String], variables : Array[(String, String)]) <- (
	runner : #Commands,
	_      : #Fail[#Refused],
) -> commands.#Finished {
	// git never asks for a password here: it has no terminal to ask at, and would wait forever.
	command = commands.#Command(
		program   = "git",
		arguments = arguments,
		directory = #None(),
		variables = arrays.append(variables, arrays.of(("GIT_TERMINAL_PROMPT", "0"))),
	)
	catch(() { runner.run(command, "") })
	|> (#Ok(finished)) { finished }
	 & (#Error(commands.#NotStarted(..))) {
		refusals.refuse("The program 'git' was not found. Install it and make sure that it is on the path.")
	 }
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
no_repository = arrays.of(("GIT_DIR", ""))
