// SPDX-License-Identifier: GPL-3.0-or-later

// What the program asks of Git, which runs as a program of its own.

(
	(#Commands) = std/system/commands,
)

(
	#Repository(..),
	run,
	last_tag,
	subjects_since,
)

// A #Repository is a repository of Git, in a directory.
#Repository = (directory = String)

// run runs a command of Git in the repository, and returns what it writes.
run = (repository : #Repository, ..arguments : String) <- (_ : #Commands) -> String {
	command = commands.command("git", ..arguments)
	commands.output(commands.#Command(..command, directory = #Some(repository.directory)))
}

// last_tag returns the tag of the last release, if there is one.
last_tag = (repository : #Repository) <- (_ : #Commands) -> Option[String] {
	catch(() { run(repository, "describe", "--tags", "--abbrev=0") })
	|> (#Ok(tag)) { #Some(strings.trim(tag)) }
	 // Git ends with a status of 128 when there is no tag.
	 & (#Error(commands.#Exited(status = 128, ..))) { #None() }
	 & (#Error(failure)) { raise(failure) }
}

// subjects_since returns the subjects of the commits after 'tag', or of all commits without one, the oldest first.
subjects_since = (repository : #Repository, tag : Option[String]) <- (_ : #Commands) -> Array[String] {
	range = tag |> (#Some(tag)) { arrays.of(tag <> "..HEAD") } & (#None()) { arrays.of("HEAD") }
	strings.lines(run(repository, "log", "--reverse", "--format=%s", ..range))
}
