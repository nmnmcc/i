// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/manifests,
	(#Refused) = pm/refusals,
)

(
	a_manifest_without_a_usable_name_is_refused,
	a_dependency_that_is_not_understood_is_refused,
	a_dependency_on_a_repository_is_checked,
)

// Why the manifest with this text is refused.
refusal = (text : String) { testing.raises(() { manifests.manifest(text, "i.toml") }) }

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
