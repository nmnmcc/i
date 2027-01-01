// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/edits,
	pm/manifests,
)

(
	a_value_changes_alone,
	a_dependency_comes_after_the_others,
	a_table_is_made_where_there_is_none,
	a_dependency_goes_with_its_line,
	a_dependency_as_a_table_is_replaced,
	dependencies_as_a_value_are_told_apart,
	editing_preserves_the_surrounding_text,
	dotted_dependencies_share_their_table,
	only_top_level_dependencies_are_inline,
	replacing_a_table_removes_its_fields,
)

editing_preserves_the_surrounding_text = () {
	prefix = "name = 'app'\r\n# heading\r\n[dependencies]\r\n  \"lib\"  = "
	suffix = "   # keep this\r\n[other]\r\nkey = 1"
	before = prefix <> "{ path = '''line 1 # }\r\nline 2''' }" <> suffix
	after = edits.set(before, "lib", "{ path = 'here' }")
	testing.equal(after, prefix <> "{ path = 'here' }" <> suffix)
	added = edits.set(after, "next", "{ path = 'next' }")
	testing.contains(added, "# keep this\r\nnext = { path = 'next' }\r\n[other]")
	testing.equal(edits.remove(added, "next"), after)
}

dotted_dependencies_share_their_table = () {
	start = "name = 'app'\ndependencies.x.path = 'x'\n"
	tail = "[other]\nnotes = '''\n[dependencies]\n'''\n"
	text = edits.set(start <> tail, "y", "{ path = 'y' }")
	testing.equal(text, start <> "dependencies.y = { path = 'y' }\n" <> tail)
	testing.equal(edits.remove(text, "y"), start <> tail)
	changed = edits.set(text, "x", "{ path = 'new' }")
	parsed = manifests.parse(changed, "i.toml")
	testing.equal(parsed.dependencies, arrays.of(
		("x", manifests.#Directory(path = "new")),
		("y", manifests.#Directory(path = "y")),
	))
}

only_top_level_dependencies_are_inline = () {
	testing.equal(edits.is_inline("dependencies = {}"), #True())
	testing.equal(edits.is_inline("[config]\ndependencies = {}"), #False())
}

replacing_a_table_removes_its_fields = () {
	before = "name = 'app'\n\n[dependencies.lib]\npath = 'old'\n\n[overrides]\nlib = { path = 'other' }\n"
	after = edits.set(before, "lib", "{ path = 'new' }")
	parsed = manifests.parse(after, "i.toml")
	testing.equal(parsed.dependencies, arrays.of(("lib", manifests.#Directory(path = "new"))))
	testing.equal(parsed.overrides, arrays.of(("lib", manifests.#Directory(path = "other"))))
}

manifest = "name = \"app\" # the program\n\n[dependencies]\n# colors come first\ncolors = { git = \"x\", version = \"^1.0.0\" } # why\n\"sample.name\" = \"^13.0.1\"\n\n[overrides]\na = { path = \"../a\" }\n"

a_value_changes_alone = () {
	testing.equal(
		edits.set(manifest, "sample.name", "\"^13.0.3\""),
		"name = \"app\" # the program\n\n[dependencies]\n# colors come first\ncolors = { git = \"x\", version = \"^1.0.0\" } # why\n\"sample.name\" = \"^13.0.3\"\n\n[overrides]\na = { path = \"../a\" }\n",
	)
}

a_dependency_comes_after_the_others = () {
	testing.equal(
		edits.set(manifest, "shapes", "{ path = \"../shapes\" }"),
		"name = \"app\" # the program\n\n[dependencies]\n# colors come first\ncolors = { git = \"x\", version = \"^1.0.0\" } # why\n\"sample.name\" = \"^13.0.1\"\nshapes = { path = \"../shapes\" }\n\n[overrides]\na = { path = \"../a\" }\n",
	)
}

a_table_is_made_where_there_is_none = () {
	testing.equal(edits.set("name = \"app\"\n", "A.B", "\"^1.0.0\""), "name = \"app\"\n\n[dependencies]\n\"A.B\" = \"^1.0.0\"\n")
	testing.equal(edits.set("name = \"app\"", "b", "1"), "name = \"app\"\n\n[dependencies]\nb = 1\n")
	testing.equal(edits.set("[dependencies]\n", "b", "1"), "[dependencies]\nb = 1\n")
	testing.equal(edits.set("[dependencies]", "b", "1"), "[dependencies]\nb = 1\n")
	testing.equal(edits.set("[dependencies]\r\na = 1\r\n", "b", "2"), "[dependencies]\r\na = 1\r\nb = 2\r\n")
}

a_dependency_goes_with_its_line = () {
	testing.equal(
		edits.remove(manifest, "colors"),
		"name = \"app\" # the program\n\n[dependencies]\n# colors come first\n\"sample.name\" = \"^13.0.1\"\n\n[overrides]\na = { path = \"../a\" }\n",
	)
	testing.equal(edits.remove("[dependencies]\ncolors.git = \"x\"\ncolors.version = \"^1\"\nb = 1\n", "colors"), "[dependencies]\nb = 1\n")
}

a_dependency_as_a_table_is_replaced = () {
	with_table = "[dependencies]\nb = 1\n\n[dependencies.shapes]\npath = \"../shapes\"\n\n[overrides]\n"
	testing.equal(edits.set(with_table, "shapes", "2"), "[dependencies]\nb = 1\nshapes = 2\n\n[overrides]\n")
	testing.equal(edits.remove(with_table, "shapes"), "[dependencies]\nb = 1\n\n[overrides]\n")
}

dependencies_as_a_value_are_told_apart = () {
	testing.check(edits.is_inline("dependencies = { a = \"1.0.0\" }\n"), "An inline table of dependencies was not told apart.")
	testing.check(not(edits.is_inline(manifest)), "A table of dependencies was taken for a value.")
}
