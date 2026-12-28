// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/locks,
	(#Refused) = pm/refusals,
	(#Repositories) = pm/repositories,
	pm/repositories/package_files,
	std/system/commands,
)

(
	a_repository_is_one_with_or_without_git_at_the_end,
	the_releases_of_a_repository_are_the_tags_of_versions,
	a_git_that_cannot_answer_is_refused,
	a_package_that_cannot_be_used_says_why,
	a_fetch_says_which_package_it_takes,
	a_package_with_other_files_than_the_lock_records_is_refused,
	a_package_that_cannot_be_written_leaves_nothing_in_the_cache,
)

// A repository that a test talks to, and a commit of it.
url = "https://example.com/colors"

commit = strings.repeat("c", 40)

// A git that answers 'ls-remote' with 'refs', and gives 'committed' at the commit.
git_having = (refs : String = "", committed : Array[(String, String)] = arrays.of()) {
	(command : commands.#Command, _ : String) <- (files : #Files) -> commands.#Finished {
		output = command.arguments
			|> (arguments ? arrays.contains(arguments, "ls-remote")) { refs }
			 & (arguments ? arrays.contains(arguments, "checkout")) {
				repository = arrays.at(arguments, 1)
				arrays.each(committed, ((path, text)) {
					or_panic(() {
						files.create_directory(paths.directory(repository <> "/" <> path))
						files.write(repository <> "/" <> path, text)
					})
				})
				""
			 }
			 & (arguments ? arrays.contains(arguments, "ls-tree")) {
				strings.join(arrays.map(committed, ((path, _)) { "100644 blob 0\t" <> path <> "\u{0}" }), "")
			 }
			 & (_) { "" }
		commands.#Finished(status = 0, output = output, errors = "")
	}
}

// Runs 'body' with the repositories that reach 'git', a cache in the directory 'cache', and files in memory.
with_git = [A](
	git    : (commands.#Command, String) <- (#Files) -> commands.#Finished,
	body   : () <- (#Repositories, #Fail[#Refused]) -> A,
	locked : Array[locks.#Entry] = arrays.of(),
) -> A {
	files.memory(arrays.of[(String, files.Contents)](), () {
		commands.fixed(git, () { repositories.live("cache", locked, body) })
	}).value
}

// The package at the commit, from a git that gives these files.
package_of = (committed : Array[(String, String)]) {
	with_git(git_having(committed = committed), () <- (repositories : #Repositories) {
		repositories.package(url, "", commit)
	})
}

a_repository_is_one_with_or_without_git_at_the_end = () {
	testing.check(
		repositories.is_same_repository("https://example.com/a.git", "https://example.com/a/"),
		"'.git' or a '/' at the end made another repository.",
	)
	testing.check(
		not(repositories.is_same_repository("https://example.com/a", "https://example.com/b")),
		"Two repositories were taken for one.",
	)
}

the_releases_of_a_repository_are_the_tags_of_versions = () {
	refs = "1111\trefs/tags/v1.0.0\n2222\trefs/tags/v1.2.0\n3333\trefs/tags/v1.2.0^{}\n4444\trefs/tags/shapes/v0.1.0\n"
		<> "5555\trefs/tags/v1.0.0.1\n6666\trefs/tags/latest\n"
	releases = with_git(git_having(refs = refs), () <- (repositories : #Repositories) {
		arrays.map(repositories.releases(url, ""), ((version, commit)) { (version.text, commit) })
	})
	testing.equal(releases, arrays.of(("1.0.0", "1111"), ("1.2.0", "3333")))
}

a_git_that_cannot_answer_is_refused = () {
	absent = (command : commands.#Command, _ : String) <- (_ : #Fail[commands.#NotStarted]) -> commands.#Finished {
		raise(commands.#NotStarted(program = command.program, message = "none"))
	}
	failing = (_ : commands.#Command, _ : String) -> commands.#Finished {
		commands.#Finished(status = 128, output = "", errors = "fatal: no repository")
	}
	head = (git : (commands.#Command, String) <- (#Fail[commands.#NotStarted]) -> commands.#Finished) {
		testing.raises(() {
			commands.fixed(git, () {
				repositories.live("cache", arrays.of(), () <- (repositories : #Repositories) { repositories.head(url) })
			})
		})
	}
	testing.equal(head(absent), #Refused(message = "The program 'git' was not found. Install it and make sure that it is on the path."))
	testing.equal(
		head(failing),
		#Refused(message = "'git ls-remote -- https://example.com/colors HEAD' failed:\nfatal: no repository"),
	)
	testing.equal(
		testing.raises(() { with_git(git_having(), () <- (repositories : #Repositories) { repositories.head(url) }) }),
		#Refused(message = "'https://example.com/colors' has no commit on its default branch."),
	)
}

a_package_that_cannot_be_used_says_why = () {
	testing.equal(
		package_of(arrays.of(("src/colors.i", ""))),
		repositories.#InvalidPackage(message = "'https://example.com/colors' at 'cccccccccccc' has no i.toml."),
	)
	testing.equal(
		package_of(arrays.of(("i.toml", "name = \"colors\"\n"), ("a:b", ""))),
		repositories.#InvalidPackage(
			message = "'https://example.com/colors' at 'cccccccccccc' cannot be used. 'a:b' is a name that some systems cannot hold.",
		),
	)
}

// The package is in a directory of the repository and has no i.toml, so nothing goes into the cache.
a_fetch_says_which_package_it_takes = () {
	captured = console.capture("", () {
		with_git(git_having(), () <- (repositories : #Repositories) { repositories.package(url, "shapes", commit) })
	})
	named = "'https://example.com/colors' ('shapes') at 'cccccccccccc'"
	testing.equal(captured.errors, "Fetching " <> named <> "\n")
	testing.equal(captured.value, repositories.#InvalidPackage(message = named <> " has no i.toml."))
}

a_package_with_other_files_than_the_lock_records_is_refused = () {
	recorded = "sha256:" <> strings.repeat("0", 64)
	locked = arrays.of(locks.#Entry(
		name      = "colors",
		url       = url,
		directory = "",
		version   = #None(),
		commit    = commit,
		hash      = recorded,
	))
	refused = testing.raises(() {
		with_git(git_having(committed = arrays.of(("i.toml", "name = \"colors\"\n"))), () <- (repositories : #Repositories) {
			repositories.package(url, "", commit)
		}, locked = locked)
	})
	hash = package_files.hash_of(arrays.of(("i.toml", encoding.to_utf8("name = \"colors\"\n"))))
	testing.equal(
		refused,
		#Refused(
			message = "'https://example.com/colors' at 'cccccccccccc' has other files than i.lock records: '" <> hash
				<> "' and not '" <> recorded <> "'.",
		),
	)
}

a_package_that_cannot_be_written_leaves_nothing_in_the_cache = () {
	answered = files.memory(arrays.of[(String, files.Contents)](), () <- (files : #Files) {
		full = #Files(..files, write_bytes = (path, data) {
			@if(
				strings.starts_with(path, "cache/"),
				raise(files.#IoFailed(path = path, message = "The disk is full.")),
				files.write_bytes(path, data),
			)
		})
		refused = testing.raises(() {
			commands.fixed(git_having(committed = arrays.of(("i.toml", "name = \"colors\"\n"))), () {
				repositories.live("cache", arrays.of(), () <- (repositories : #Repositories) {
					repositories.package(url, "", commit)
				})
			}) <- (full)
		})
		(refused, files.list("cache"))
	})
	(refused, cached) = answered.value
	testing.contains(refused.message, "The disk is full.")
	testing.equal(cached, arrays.of())
}
