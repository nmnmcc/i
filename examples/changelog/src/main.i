// SPDX-License-Identifier: GPL-3.0-or-later

// Writes the notes of the next release at the top of 'CHANGELOG.md', from the subjects of the commits since the last tag.
// Without a repository, the program makes a small one in a temporary directory.

(
	changelog/demo,
	git = (#Repository) = changelog/git,
	changelog/notes,
	std/concurrency/scopes,
	data = std/data/schema,
	(#None, #Some, Option) = std/options,
	std/rpc,
	std/rpc/cli,
	(#Commands, #ExitError, #NotStarted) = std/system/commands,
	(#Files, FileError) = std/system/files,
	std/system/paths,
)

#Options = (repository = Option[String], dry_run = Bool)

// The command line, which '--help' explains.
arguments = @data.of[#Options](
	repository = cli.positional(data.optional(data.string)) |> data.describe("A repository of Git."),
	dry_run    = data.bool |> cli.short("n") |> data.describe("Print the changelog without writing it."),
)

// What can go wrong is a part of the description: the files, and Git.
failures = rpc.errors(@data.of[FileError | #NotStarted | #ExitError](), status = 500)

command = rpc.mutation("changelog", arguments, data.string, failures, summary = "Writes the notes of the next release.")

// The changelog with the notes of the next release, which is also written unless 'dry_run' is set.
release = (given : #Options) <- (files : #Files, _ : #Commands) -> String {
	scopes.run(() {
		repository = given.repository
			|> (#Some(directory)) { #Repository(directory = directory) }
			 & (#None()) { demo.repository(files.temporary_directory()) }
		tag = git.last_tag(repository)
		subjects = git.subjects_since(repository, tag)
		section = notes.section(notes.next_version(tag, subjects), subjects)
		path = paths.join(repository.directory, "CHANGELOG.md")
		before = files.exists(path) |> (#True()) { files.read(path) } & (#False()) { "# Changelog\n" }
		after = notes.inserted(before, section)
		@if(given.dry_run, (), {
			// Written beside it and moved there, so that it is never half written.
			files.write(path <> ".new", after)
			files.rename(path <> ".new", path)
		})
		after
	})
}

main = () -> Int { cli.run(rpc.handle(command, release)) }
