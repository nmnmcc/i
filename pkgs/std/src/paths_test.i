// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/arrays,
	std/paths,
	std/testing,
)

(
	parts_are_joined,
	a_path_has_a_directory_and_a_name,
	unneeded_parts_are_left_out,
	a_path_leads_to_another,
)

// The separator depends on the platform.
leads = (path : String, segments : Array[String]) { testing.equal(paths.segments(path), segments) }

parts_are_joined = () {
	leads(paths.join("src", "lib", "main.i"), arrays.of("src", "lib", "main.i"))
	leads(paths.join("src", "/lib"), arrays.of("lib"))
	testing.equal(paths.join(), "")
}

a_path_has_a_directory_and_a_name = () {
	path = paths.join("src", "lib", "main.i")
	leads(paths.directory(path), arrays.of("src", "lib"))
	testing.equal(paths.directory("main.i"), "")
	testing.equal((paths.name(path), paths.stem(path), paths.extension(path)), ("main.i", "main", ".i"))
	testing.equal((paths.extension("README"), paths.extension("a.tar.gz")), ("", ".gz"))
	testing.equal(paths.name(paths.with_extension(path, ".md")), "main.md")
	testing.equal((paths.is_absolute(path), paths.is_absolute("/src")), (#False(), #True()))
}

unneeded_parts_are_left_out = () {
	leads(paths.normalize("a/./b/../../c//d/.."), arrays.of("c"))
	leads(paths.normalize("../x"), arrays.of("..", "x"))
	leads(paths.normalize("a/../../x"), arrays.of("..", "x"))
	leads(paths.normalize("/../x"), arrays.of("x"))
	testing.equal((paths.normalize("."), paths.normalize("")), (".", "."))
}

a_path_leads_to_another = () {
	leads(paths.relative("a/b", "a/c/d"), arrays.of("..", "c", "d"))
	testing.equal(paths.relative("a", "a"), ".")
}
