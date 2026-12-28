// SPDX-License-Identifier: GPL-3.0-or-later

// A new repository with a release and the commits after it, so that the program prints the same wherever it runs.

(
	(#Repository) = changelog/git,
	(#Commands) = std/system/commands,
)

(
	repository,
)

// The subject of each commit, and the tag of each release.
history : Array[(String, Option[String])] = arrays.of(
	("chore: start the library", #Some("v1.0.0")),
	("feat: lend books", #None()),
	("docs: explain the fines", #None()),
	("fix: count the days of a loan right", #None()),
	("feat: reserve a book that is lent", #None()),
)

// repository makes the repository in 'directory', which is empty, and returns it.
repository = (directory : String) <- (files : #Files, _ : #Commands) -> #Repository {
	// Neither the settings of the computer nor those of its user are used.
	run_git = (..arguments : String) {
		_ = commands.output(commands.#Command(
			..commands.command("git", ..arguments),
			directory = #Some(directory),
			variables = arrays.of(
				("GIT_CONFIG_NOSYSTEM", "1"),
				("GIT_CONFIG_GLOBAL", "/dev/null"),
				("GIT_AUTHOR_NAME", "Ada"),
				("GIT_AUTHOR_EMAIL", "ada@example.com"),
				("GIT_COMMITTER_NAME", "Ada"),
				("GIT_COMMITTER_EMAIL", "ada@example.com"),
			),
		))
		()
	}
	run_git("init", "--quiet", "--initial-branch=main")
	arrays.each(history, ((subject, tag)) {
		files.append(paths.join(directory, "log.txt"), subject <> "\n")
		run_git("add", "--all")
		run_git("commit", "--quiet", "--message", subject)
		options.each(tag, (name) { run_git("tag", name) })
	})
	#Repository(directory = directory)
}
