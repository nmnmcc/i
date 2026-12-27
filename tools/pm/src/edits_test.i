// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/edits,
	(not) = std/core,
	std/testing,
)

(
	a_value_changes_alone,
	a_dependency_comes_after_the_others,
	a_table_is_made_where_there_is_none,
	a_dependency_goes_with_its_line,
	a_dependency_as_a_table_is_replaced,
	dependencies_as_a_value_are_told_apart,
)

manifest = "name = \"app\" # the program\n\n[dependencies]\n# colors come first\ncolors = { git = \"x\", version = \"^1.0.0\" } # why\n\"Newtonsoft.Json\" = \"^13.0.1\"\n\n[overrides]\na = { path = \"../a\" }\n"

a_value_changes_alone = () {
	testing.equal(
		edits.set(manifest, "Newtonsoft.Json", "\"^13.0.3\""),
		"name = \"app\" # the program\n\n[dependencies]\n# colors come first\ncolors = { git = \"x\", version = \"^1.0.0\" } # why\n\"Newtonsoft.Json\" = \"^13.0.3\"\n\n[overrides]\na = { path = \"../a\" }\n",
	)
}

a_dependency_comes_after_the_others = () {
	testing.equal(
		edits.set(manifest, "shapes", "{ path = \"../shapes\" }"),
		"name = \"app\" # the program\n\n[dependencies]\n# colors come first\ncolors = { git = \"x\", version = \"^1.0.0\" } # why\n\"Newtonsoft.Json\" = \"^13.0.1\"\nshapes = { path = \"../shapes\" }\n\n[overrides]\na = { path = \"../a\" }\n",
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
		"name = \"app\" # the program\n\n[dependencies]\n# colors come first\n\"Newtonsoft.Json\" = \"^13.0.1\"\n\n[overrides]\na = { path = \"../a\" }\n",
	)
	testing.equal(edits.remove("[dependencies]\ncolors.git = \"x\"\ncolors.version = \"^1\"\nb = 1\n", "colors"), "[dependencies]\nb = 1\n")
}

a_dependency_as_a_table_is_replaced = () {
	given = "[dependencies]\nb = 1\n\n[dependencies.shapes]\npath = \"../shapes\"\n\n[overrides]\n"
	testing.equal(edits.set(given, "shapes", "2"), "[dependencies]\nb = 1\nshapes = 2\n\n[overrides]\n")
	testing.equal(edits.remove(given, "shapes"), "[dependencies]\nb = 1\n\n[overrides]\n")
}

dependencies_as_a_value_are_told_apart = () {
	testing.check(edits.is_inline("dependencies = { a = \"1.0.0\" }\n"), "An inline table of dependencies was not told apart.")
	testing.check(not(edits.is_inline(manifest)), "A table of dependencies was taken for a value.")
}
