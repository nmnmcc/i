// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/locks,
	(#Refused) = pm/refusals,
)

(
	a_lock_reads_what_it_writes,
	a_lock_of_another_version_is_refused,
	a_lock_with_entries_that_i_does_not_write_is_refused,
)

// A package as i records one.
good = locks.#Locked(
	name      = "a",
	url       = "https://example.com/a",
	directory = "",
	version   = #Some("1.0.0"),
	commit    = strings.repeat("c", 40),
	hash      = "sha256:" <> strings.repeat("0", 64),
)

a_lock_reads_what_it_writes = () {
	packages = arrays.of(
		locks.#Locked(..good, name = "b", url = "https://example.com/b", directory = "sub", version = #None()),
		locks.#Locked(..good, url = "https://example.com/\"a\""),
	)
	testing.equal(locks.read(locks.write(packages), "i.lock"), arrays.reverse(packages))
}

a_lock_of_another_version_is_refused = () {
	testing.equal(
		testing.raises(() { locks.read("version = 2\n", "i.lock") }),
		#Refused(message = "This version of i cannot read 'i.lock'. Update i, or delete the file and run 'i lock'."),
	)
}

// What the lock says becomes paths and arguments of git, and a repository can bring its own lock.
a_lock_with_entries_that_i_does_not_write_is_refused = () {
	bad = arrays.of(
		locks.#Locked(..good, name = "../a"),
		locks.#Locked(..good, url = "ext::sh -c whoami"),
		locks.#Locked(..good, directory = "../.."),
		locks.#Locked(..good, commit = "--upload-pack=whoami"),
		locks.#Locked(..good, hash = "sha256:../../.."),
	)
	testing.each(bad, (entry) {
		testing.equal(
			testing.raises(() { locks.read(locks.write(arrays.of(entry)), "i.lock") }),
			#Refused(message = "The package '" <> entry.name <> "' in 'i.lock' is not recorded as i records one."),
		)
	})
}
