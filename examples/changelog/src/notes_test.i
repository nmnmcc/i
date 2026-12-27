// SPDX-License-Identifier: GPL-3.0-or-later

// The notes of a release, and what the program asks of Git, which a test answers itself.

(
	git = (#Repository) = changelog/git,
	changelog/notes,
	std/collections/arrays,
	(#None, #Some) = std/options,
	commands = (#Commands) = std/system/commands,
	std/testing,
)

(
	a_section_groups_what_readers_need,
	the_next_version_follows_from_the_commits,
	a_section_goes_above_the_older_ones,
	git_is_asked_for_the_commits_since_the_last_tag,
)

subjects = arrays.of("feat: lend books", "docs: explain the fines", "fix: count the days right")

a_section_groups_what_readers_need = () {
	expected = "## 1.1.0\n\n### Added\n\n- lend books\n\n### Fixed\n\n- count the days right\n"
	testing.equal(notes.section("1.1.0", subjects), expected)
	testing.equal(notes.section("1.0.1", arrays.of("docs: explain the fines")), "## 1.0.1\n\n")
}

the_next_version_follows_from_the_commits = () {
	testing.equal(notes.next_version(#Some("v1.0.3"), subjects), "1.1.0")
	testing.equal(notes.next_version(#Some("v1.0.3"), arrays.of("fix: count the days right")), "1.0.4")
	testing.equal(notes.next_version(#None(), subjects), "0.1.0")
}

a_section_goes_above_the_older_ones = () {
	testing.equal(
		notes.inserted("# Changelog\n\n## 1.0.0\n\n- the first\n", "## 1.1.0\n"),
		"# Changelog\n\n## 1.1.0\n\n## 1.0.0\n\n- the first\n",
	)
	testing.equal(notes.inserted("# Changelog\n", "## 1.0.0\n"), "# Changelog\n\n## 1.0.0\n")
}

git_is_asked_for_the_commits_since_the_last_tag = () {
	// What Git would answer: the subjects after the tag, and to any other command the tag.
	answers = commands.fixed((command, _) {
		output = command.arguments == arrays.of("log", "--reverse", "--format=%s", "v1.0.0..HEAD")
			|> (#True()) { "feat: a\nfix: b\n" }
			 & (#False()) { "v1.0.0\n" }
		commands.#Finished(status = 0, output = output, errors = "")
	})
	found = () <- (_ : #Commands) {
		repository = #Repository(directory = "")
		git.subjects_since(repository, git.last_tag(repository))
	}
	testing.equal(found() <- (answers), arrays.of("feat: a", "fix: b"))
}
