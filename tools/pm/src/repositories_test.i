// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/locks,
	(#Refused) = pm/refusals,
	pm/repositories,
	std/collections/arrays,
	std/data/bytes,
	std/data/strings,
	(catch) = std/failures,
	options = (#None, #Some) = std/options,
	(#Error, #Ok) = std/results,
	std/testing,
)

(
	the_hash_of_a_package_is_that_of_the_lines_of_its_files,
	names_that_some_systems_cannot_hold_are_refused,
	a_lock_reads_what_it_writes,
	a_lock_with_entries_that_i_does_not_write_is_refused,
	a_repository_is_one_with_or_without_git_at_the_end,
)

// The value was made with 'sha256sum' of GNU coreutils: the hash of the lines that it writes for the two files.
the_hash_of_a_package_is_that_of_the_lines_of_its_files = () {
	files = arrays.of(("src/x.i", bytes.from_array(arrays.of(111, 110, 101, 32, 61, 32, 49, 10))), ("i.toml", bytes.from_array(arrays.of(110, 97, 109, 101, 32, 61, 32, 34, 120, 34, 10))))
	testing.equal(repositories.hash_of(files), "sha256:9a6c6634c971a0bd996d77e72342920476b6a2bd82e08a6ff1eece9f71d1a984")
	testing.equal(repositories.hash_of(arrays.reverse(files)), repositories.hash_of(files))
}

names_that_some_systems_cannot_hold_are_refused = () {
	testing.equal(repositories.portable(arrays.of("i.toml", "src/x.i", "src/y/x.i")), #None())
	testing.equal(repositories.portable(arrays.of("src/CON.i")), #Some("'src/CON.i' is a name that some systems cannot hold."))
	testing.equal(repositories.portable(arrays.of("a:b")), #Some("'a:b' is a name that some systems cannot hold."))
	testing.equal(repositories.portable(arrays.of("ends.")), #Some("'ends.' is a name that some systems cannot hold."))
	testing.equal(repositories.portable(arrays.of("Src/x.i", "src/y.i")), #Some("'Src' and 'src' differ only in case."))
}

a_lock_reads_what_it_writes = () {
	commit = strings.repeat("c", 40)
	hash = "sha256:" <> strings.repeat("0", 64)
	packages = arrays.of(
		locks.#Locked(name = "b", url = "https://example.com/b", directory = "sub", version = "", commit = commit, hash = hash),
		locks.#Locked(name = "a", url = "https://example.com/\"a\"", directory = "", version = "1.0.0", commit = commit, hash = hash),
	)
	testing.equal(locks.read(locks.write(packages), "i.lock"), arrays.reverse(packages))
}

// What the lock says becomes paths and arguments of git, and a repository can bring its own lock.
a_lock_with_entries_that_i_does_not_write_is_refused = () {
	good = locks.#Locked(
		name      = "a",
		url       = "https://example.com/a",
		directory = "",
		version   = "1.0.0",
		commit    = strings.repeat("c", 40),
		hash      = "sha256:" <> strings.repeat("0", 64),
	)
	bad = arrays.of(
		locks.#Locked(..good, name = "../a"),
		locks.#Locked(..good, url = "ext::sh -c whoami"),
		locks.#Locked(..good, directory = "../.."),
		locks.#Locked(..good, commit = "--upload-pack=whoami"),
		locks.#Locked(..good, hash = "sha256:../../.."),
	)
	arrays.each(bad, (entry : locks.#Locked) {
		message = catch(() { locks.read(locks.write(arrays.of(entry)), "i.lock") })
			|> (#Error(#Refused(message = message))) { message }
			 & (#Ok(_)) { "read" }
		testing.equal(message, "i.lock: The package '" <> entry.name <> "' is not recorded as i records one.")
	})
}

a_repository_is_one_with_or_without_git_at_the_end = () {
	testing.equal(repositories.same_repository("https://example.com/a.git", "https://example.com/a/"), #True())
	testing.equal(repositories.same_repository("https://example.com/a", "https://example.com/b"), #False())
}
