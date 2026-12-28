// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(if, not) = std/core,
	std/data/schemas,
	std/data/strings,
	std/system/paths,
	std/testing,
)

(
	parts_are_joined,
	a_path_has_a_directory_and_a_name,
	unneeded_parts_are_left_out,
	a_path_leads_to_another,
	a_backslash_is_what_the_platform_says,
	normalizing_keeps_where_a_path_leads,
)

parts_are_joined = () {
	testing.equal(paths.join("src", "lib", "main.i"), "src/lib/main.i")
	testing.equal(paths.join("src/", "lib"), "src/lib")
	testing.equal(paths.join("src", "/lib"), "/lib")
	testing.equal(paths.join(), "")
	testing.equal(paths.segments("/src//lib/main.i"), arrays.of("src", "lib", "main.i"))
}

a_path_has_a_directory_and_a_name = () {
	path = "src/lib/main.i"
	testing.equal((paths.directory(path), paths.directory("main.i")), ("src/lib", ""))
	testing.equal((paths.name(path), paths.stem(path), paths.extension(path)), ("main.i", "main", ".i"))
	testing.equal((paths.extension("README"), paths.extension("a.tar.gz")), ("", ".gz"))
	testing.equal(paths.with_extension(path, ".md"), "src/lib/main.md")
	testing.check(not(paths.is_absolute(path)), "'" <> path <> "' counts as absolute.")
	testing.check(paths.is_absolute("/src"), "'/src' does not count as absolute.")
}

unneeded_parts_are_left_out = () {
	testing.equal(paths.normalize("a/./b/../../c//d/.."), "c")
	testing.equal(paths.normalize("../x"), "../x")
	testing.equal(paths.normalize("a/../../x"), "../x")
	testing.equal(paths.normalize("/../x"), "/x")
	testing.equal((paths.normalize("."), paths.normalize("")), (".", "."))
}

a_path_leads_to_another = () {
	testing.equal(paths.relative("a/b", "a/c/d"), "../c/d")
	testing.equal(paths.relative("a", "a"), ".")
}

// It is a separator of Windows, and a part of a name elsewhere.
a_backslash_is_what_the_platform_says = () {
	on_windows = paths.segments("a\\b") == arrays.of("a", "b")
	testing.equal(paths.normalize("a\\.\\b"), @if(on_windows, "a/b", "a\\.\\b"))
	testing.equal(paths.directory("a\\b"), @if(on_windows, "a", ""))
}

normalizing_keeps_where_a_path_leads = () {
	segment = schemas.string |> schemas.pattern("^[a-z.]{1,3}$")
	testing.property(schemas.array(segment), (segments) {
		path = strings.join(segments, "/")
		normal = paths.normalize(path)
		testing.equal(paths.normalize(normal), normal)
		testing.equal(paths.normalize(paths.join(path, "x")), paths.normalize(paths.join(normal, "x")))
	})
}
