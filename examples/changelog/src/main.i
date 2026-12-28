// SPDX-License-Identifier: GPL-3.0-or-later

// Writes the notes of the next release at the top of 'CHANGELOG.md', from the subjects of the commits since the last tag.
// Without a repository, the program makes a small one in a temporary directory.

(
	changelog/demo,
	git = (#Repository) = changelog/git,
	changelog/notes,
	std/concurrency/scopes,
	std/data/schemas,
	(#None, #Some, Option) = std/options,
	std/rpc,
	std/rpc/cli,
	(#Commands, #Exited, #NotStarted) = std/system/commands,
	(#Files, FileError) = std/system/files,
	std/system/paths,
)

#Options = (repository = Option[String], dry_run = Bool)

// The command line, which '--help' explains.
arguments = @schemas.of[#Options](
	repository = cli.positional(schemas.optional(schemas.string)) |> schemas.describe("A repository of Git."),
	dry_run    = schemas.bool |> cli.short("n") |> schemas.describe("Print the changelog without writing it."),
)

// What can go wrong is a part of the description: the files, and Git.
failures = rpc.errors(@schemas.of[FileError | #NotStarted | #Exited](), status = 500)

command = rpc.mutation("changelog", arguments, schemas.string, failures, summary = "Writes the notes of the next release.")

// The changelog with the notes of the next release, which is also written unless 'dry_run' is set.
release = (input : #Options) <- (files : #Files, _ : #Commands) -> String {
	scopes.run(() {
		repository = input.repository
			|> (#Some(directory)) { #Repository(directory = directory) }
			 & (#None()) { demo.repository(files.temporary_directory()) }
		tag = git.last_tag(repository)
		subjects = git.subjects_since(repository, tag)
		section = notes.section(notes.next_version(tag, subjects), subjects)
		path = paths.join(repository.directory, "CHANGELOG.md")
		before = files.exists(path) |> (#True()) { files.read(path) } & (#False()) { "# Changelog\n" }
		after = notes.inserted(before, section)
		@if(input.dry_run, (), {
			// Written beside it and moved there, so that it is never half written.
			files.write(path <> ".new", after)
			files.rename(path <> ".new", path)
		})
		after
	})
}

main = () -> Int { cli.run(rpc.handle(command, release)) }
