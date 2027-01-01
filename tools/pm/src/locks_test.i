// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/locks,
	(#Refused) = pm/refusals,
)

(
	a_lock_reads_what_it_writes,
	a_lock_of_another_version_is_refused,
	a_lock_records_each_package_once,
	a_lock_with_entries_that_i_does_not_write_is_refused,
)

// A package as i records one.
good = locks.#Entry(
	name      = "a",
	url       = "https://example.com/a",
	directory = "",
	version   = #Some("1.0.0"),
	commit    = strings.repeat("c", 40),
	hash      = "sha256:" <> strings.repeat("0", 64),
)

a_lock_reads_what_it_writes = () {
	entries = arrays.of(
		locks.#Entry(..good, name = "b", url = "https://example.com/b", directory = "sub", version = #None()),
		locks.#Entry(..good, url = "https://example.com/\"a\""),
	)
	testing.equal(locks.parse(locks.to_text(entries), "i.lock"), arrays.reverse(entries))
}

a_lock_records_each_package_once = () {
	text = locks.to_text(arrays.of(good, good))
	testing.equal(testing.raises(() { locks.parse(text, "i.lock") }), #Refused(message = "Duplicate packages in 'i.lock'."))
}

a_lock_of_another_version_is_refused = () {
	testing.equal(
		testing.raises(() { locks.parse("version = 2\n", "i.lock") }),
		#Refused(message = "This version of i cannot read 'i.lock'. Update i, or delete the file and run 'i lock'."),
	)
}

// What the lock says becomes paths and arguments of git, and a repository can bring its own lock.
a_lock_with_entries_that_i_does_not_write_is_refused = () {
	bad = arrays.of(
		locks.#Entry(..good, name = "../a"),
		locks.#Entry(..good, version = #Some("latest")),
		locks.#Entry(..good, name = "std"),
		locks.#Entry(..good, url = "ext::sh -c whoami"),
		locks.#Entry(..good, directory = "../.."),
		locks.#Entry(..good, commit = "--upload-pack=whoami"),
		locks.#Entry(..good, hash = "sha256:../../.."),
	)
	testing.each(bad, (entry) {
		testing.equal(
			testing.raises(() { locks.parse(locks.to_text(arrays.of(entry)), "i.lock") }),
			#Refused(message = "The package '" <> entry.name <> "' in 'i.lock' is not recorded as i records one."),
		)
	})
}
