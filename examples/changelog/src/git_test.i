// SPDX-License-Identifier: GPL-3.0-or-later

// What the program asks of Git, which a test answers itself.

(
	(#Repository) = changelog/git,
	(#Commands) = std/system/commands,
)

(
	git_is_asked_for_the_commits_since_the_last_tag,
)

git_is_asked_for_the_commits_since_the_last_tag = () {
	// What Git would answer: the tag of the last release, and the subjects of the commits after it.
	answers = (command : commands.#Command, _input : String) {
		output = strings.join(command.arguments, " ")
			|> ("describe --tags --abbrev=0") { "v1.0.0\n" }
			 & ("log --reverse --format=%s v1.0.0..HEAD") { "feat: a\nfix: b\n" }
			 & (other) { panic("git_test.answers: Git got the arguments '" <> other <> "'.") }
		commands.#Finished(status = 0, output = output, errors = "")
	}
	subjects = commands.fixed(answers, () <- (_ : #Commands) {
		repository = #Repository(directory = "")
		git.subjects_since(repository, git.last_tag(repository))
	})
	testing.equal(subjects, arrays.of("feat: a", "fix: b"))
}
