// SPDX-License-Identifier: GPL-3.0-or-later

// What the program asks of Git, which runs as a program of its own.

(
	std/collections/arrays,
	std/data/strings,
	(catch) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	commands = (#Commands, #ExitError) = std/system/commands,
)

(
	#Repository(..),
	run,
	last_tag,
	subjects_since,
)

#Repository = (directory = String)

// Runs a command of Git in a repository, and returns what it writes.
run = (repository : #Repository, ..arguments : String) <- (_ : #Commands) -> String {
	command = commands.command("git", ..arguments)
	commands.output(commands.#Command(..command, directory = repository.directory))
}

// The tag of the last release, if there is one. Git ends with a status of 128 when there is none.
last_tag = (repository : #Repository) <- (_ : #Commands) -> Option[String] {
	catch(() { run(repository, "describe", "--tags", "--abbrev=0") })
	|> (#Ok(tag)) { #Some(strings.trim(tag)) }
	 & (#Error(#ExitError(status = 128, ..))) { #None() }
	 & (#Error(failure)) { raise(failure) }
}

// The subjects of the commits after a tag, or of all commits, the oldest first.
subjects_since = (repository : #Repository, tag : Option[String]) <- (_ : #Commands) -> Array[String] {
	range = tag |> (#Some(tag)) { arrays.of(tag <> "..HEAD") } & (#None()) { arrays.of("HEAD") }
	strings.lines(run(repository, "log", "--reverse", "--format=%s", ..range))
}
