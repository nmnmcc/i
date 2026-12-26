// SPDX-License-Identifier: GPL-3.0-or-later

// Writes the notes of the next release at the top of 'CHANGELOG.md', from the subjects of the commits since the last tag.
// The first argument is a repository; without one, the program makes a small one in a temporary directory.

(
	changelog/demo,
	git = (#Repository) = changelog/git,
	changelog/notes,
	std/arrays,
	(#Commands) = std/commands,
	(#Files) = std/files,
	(#None, #Some) = std/options,
	std/paths,
	(#Process) = std/process,
	std/scopes,
)

release = (repository : #Repository) <- (files : #Files, _ : #Commands, _ : #Console) {
	tag = git.last_tag(repository)
	subjects = git.subjects_since(repository, tag)
	section = notes.section(notes.next_version(tag, subjects), subjects)
	path = paths.join(repository.directory, "CHANGELOG.md")
	before = files.exists(path) |> (#True()) { files.read(path) } & (#False()) { "# Changelog\n" }
	after = notes.inserted(before, section)
	// Written beside it and moved there, so that it is never half written.
	files.write(path <> ".new", after)
	files.rename(path <> ".new", path)
	print(after)
}

main = () <- (files : #Files, process : #Process) {
	scopes.run(() {
		repository = arrays.first(process.arguments())
			|> (#Some(directory)) { #Repository(directory = directory) }
			 & (#None()) { demo.repository(files.temporary_directory()) }
		release(repository)
	})
}
