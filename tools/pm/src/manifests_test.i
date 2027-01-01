// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/manifests,
	(#Refused) = pm/refusals,
)

(
	a_manifest_without_a_usable_name_is_refused,
	a_dependency_that_is_not_understood_is_refused,
	a_dependency_on_a_repository_is_checked,
	a_dependency_on_a_repository_asks_for_a_range_or_a_commit,
)

// Why the manifest with this text is refused.
refusal = (text : String) { testing.raises(() { manifests.parse(text, "i.toml") }) }

// A manifest of 'app' whose dependency 'x' is written as 'value'.
with_dependency = (value : String) { "name = \"app\"\n[dependencies]\nx = " <> value <> "\n" }

// The refusal of the dependency 'x', which goes on with 'problem'.
of_dependency = (problem : String) { #Refused(message = "The dependency 'x' in 'i.toml' " <> problem) }

a_manifest_without_a_usable_name_is_refused = () {
	testing.equal(refusal(""), #Refused(message = "'i.toml' has no 'name'."))
	testing.equal(refusal("name = \"App\""), #Refused(message = "'App' in 'i.toml' is not a valid package name."))
	testing.equal(
		refusal("name = \"app\"\ndependencies = 1"),
		#Refused(message = "In 'i.toml', 'dependencies' must be a table."),
	)
	testing.contains(refusal("name =").message, "'i.toml' is not valid TOML: ")
}

a_dependency_that_is_not_understood_is_refused = () {
	testing.each(arrays.of("../x", "std", "X", "app/other", "x\\n"), (name) {
		text = "name = 'app'\n[dependencies]\n\"" <> name <> "\" = { toolchain = true }\n"
		testing.contains(refusal(text).message, "Invalid dependency name")
	})
	testing.contains(refusal(with_dependency("{ path = \"lib\\u0000name\" }")).message, "not known")
	testing.equal(refusal(with_dependency("true")), of_dependency("has a form that is not known."))
	testing.equal(refusal(with_dependency("{ path = 1 }")), of_dependency("has a form that is not known."))
}

a_dependency_on_a_repository_is_checked = () {
	testing.equal(
		refusal(with_dependency("{ git = \"nowhere\", version = \"1.0.0\" }")),
		of_dependency("has no address of a git repository, such as 'https://host/path'."),
	)
	testing.equal(
		refusal(with_dependency("{ git = \"https://x/y\" }")),
		of_dependency("needs a 'version' or a 'commit', and not both."),
	)
	both = "{ git = \"https://x/y\", version = \"1.0.0\", commit = \"" <> strings.repeat("c", 40) <> "\" }"
	testing.equal(refusal(with_dependency(both)), of_dependency("needs a 'version' or a 'commit', and not both."))
	testing.equal(
		refusal(with_dependency("{ git = \"https://x/y\", version = \"latest\" }")),
		of_dependency("asks for 'latest', which is not a range of versions."),
	)
	testing.equal(
		refusal(with_dependency("{ git = \"https://x/y\", commit = \"abc\" }")),
		of_dependency("has a commit that is not the full hash of one."),
	)
	testing.equal(
		refusal(with_dependency("{ git = \"https://x/y\", version = \"1.0.0\", directory = \"..\" }")),
		of_dependency("has a 'directory' that is not in the repository."),
	)
}

a_dependency_on_a_repository_asks_for_a_range_or_a_commit = () {
	hash = strings.repeat("c", 40)
	text = "name = \"app\"\n[dependencies]\nnewest = { git = \"https://x/y\", version = \"^1.0.0\" }\n"
		<> "pinned = { git = \"https://x/y\", commit = \"" <> hash <> "\" }\n"
	asking = (constraint : manifests.Constraint) {
		manifests.#Git(url = "https://x/y", directory = "", constraint = constraint)
	}
	testing.equal(manifests.parse(text, "i.toml").dependencies, arrays.of(
		("newest", asking(manifests.#Range(text = "^1.0.0"))),
		("pinned", asking(manifests.#Commit(hash = hash))),
	))
}
