// SPDX-License-Identifier: GPL-3.0-or-later

// A new repository with a release and the commits after it, so that the program prints the same wherever it runs.

(
	(#Repository) = changelog/git,
	std/collections/arrays,
	(#None, #Some, Option) = std/options,
	commands = (#Commands) = std/system/commands,
	(#Files) = std/system/files,
	std/system/paths,
)

(
	repository,
)

// The subjects of the commits, and the tags of those that are releases.
history : Array[(String, Option[String])] = arrays.of(
	("chore: start the library", #Some("v1.0.0")),
	("feat: lend books", #None()),
	("docs: explain the fines", #None()),
	("fix: count the days of a loan right", #None()),
	("feat: reserve a book that is lent", #None()),
)

// Makes the repository in an empty directory.
repository = (directory : String) <- (files : #Files, _ : #Commands) -> #Repository {
	// Neither the settings of the computer nor those of its user are used.
	git = (..arguments : String) {
		_ = commands.output(commands.#Command(
			..commands.command("git", ..arguments),
			directory = directory,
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
	git("init", "--quiet", "--initial-branch=main")
	arrays.each(history, ((subject, tag)) {
		files.append(paths.join(directory, "log.txt"), subject <> "\n")
		git("add", "--all")
		git("commit", "--quiet", "--message", subject)
		tag |> (#Some(name)) { git("tag", name) } & (#None()) { () }
	})
	#Repository(directory = directory)
}
