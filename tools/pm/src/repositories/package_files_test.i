// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/repositories/package_files,
)

(
	the_hash_of_a_package_is_that_of_the_lines_of_its_files,
	names_that_some_systems_cannot_hold_are_refused,
)

// The value was made with 'sha256sum' of GNU coreutils: the hash of the lines that it writes for the two files.
the_hash_of_a_package_is_that_of_the_lines_of_its_files = () {
	contents = arrays.of(
		("src/x.i", bytes.from_array(arrays.of(111, 110, 101, 32, 61, 32, 49, 10))),
		("i.toml", bytes.from_array(arrays.of(110, 97, 109, 101, 32, 61, 32, 34, 120, 34, 10))),
	)
	testing.equal(package_files.hash_of(contents), "sha256:9a6c6634c971a0bd996d77e72342920476b6a2bd82e08a6ff1eece9f71d1a984")
	testing.equal(package_files.hash_of(arrays.reverse(contents)), package_files.hash_of(contents))
}

names_that_some_systems_cannot_hold_are_refused = () {
	testing.equal(package_files.portability_problem(arrays.of("i.toml", "src/x.i", "src/y/x.i")), #None())
	testing.equal(package_files.portability_problem(arrays.of("src/CON.i")), #Some("'src/CON.i' is a name that some systems cannot hold."))
	testing.equal(package_files.portability_problem(arrays.of("a:b")), #Some("'a:b' is a name that some systems cannot hold."))
	testing.equal(package_files.portability_problem(arrays.of("ends.")), #Some("'ends.' is a name that some systems cannot hold."))
	testing.equal(package_files.portability_problem(arrays.of("Src/x.i", "src/y.i")), #Some("'Src' and 'src' differ only in case."))
}
