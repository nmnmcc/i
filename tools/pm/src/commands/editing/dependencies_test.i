// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/commands/editing/dependencies,
	pm/manifests,
	(#Sources) = pm/nuget,
	(#Refused) = pm/refusals,
	(#Package, #Repositories) = pm/repositories,
	pm/versions,
)

(
	each_kind_of_dependency_is_added,
	a_commit_is_added_as_it_is,
	a_commit_is_added_to_a_dependency_by_its_name,
	a_dependency_that_cannot_be_locked_leaves_the_manifest,
	a_version_that_no_package_has_is_refused,
	a_manifest_that_cannot_be_edited_is_refused,
	a_removed_dependency_leaves_the_lock,
	an_update_takes_the_newest_versions,
)

// A release of a package of a repository. Its commit and hash are 'digit' repeated.
#Release = (url = String, version = String, name = String, digit = String, needs = Array[(String, String)])

release = (url : String, version : String, name : String, digit : String, needs : Array[(String, String)] = arrays.of()) -> #Release {
	#Release(url = url, version = version, name = name, digit = digit, needs = needs)
}

colors = "https://example.com/colors"

shades = "https://example.com/shades"

untagged = "https://example.com/untagged"

// 'paint' takes 'shades' from a fork.
paint = "https://example.com/paint"

fork = "https://example.com/fork"

world = arrays.of(
	release(colors, "1.0.0", "colors", "1", arrays.of(("shades", shades))),
	release(colors, "1.2.0", "colors", "2", arrays.of(("shades", shades))),
	release(colors, "2.0.0-rc.1", "colors", "3"),
	release(shades, "1.0.0", "shades", "4"),
	release(untagged, "0.0.0", "untagged", "5"),
	release(paint, "1.0.0", "paint", "6", arrays.of(("shades", fork))),
	release(fork, "1.0.0", "shades", "7"),
)

commit_of = (release : #Release) -> String { strings.repeat(release.digit, 40) }

// Repositories that have these releases, of which that of 'untagged' is its latest commit, without a tag.
having = [A, N](releases : Array[#Release], body : () <- (..N, #Repositories) -> A) -> A {
	body() <- (#Repositories(
		releases = (url, _directory) {
			of = arrays.filter(releases, (release) { release.url == url && release.url != untagged })
			arrays.choose(of, (release) {
				versions.parse(release.version) |> options.map((version) { (version, commit_of(release)) })
			})
		},
		head = (url) {
			arrays.find(releases, (release) { release.url == url })
			|> (#Some(release)) { commit_of(release) }
			 & (#None()) { panic("dependencies_test.having: nothing is at '" <> url <> "'.") }
		},
		package = (_url, _directory, commit) {
			found = arrays.find(releases, (release) { commit_of(release) == commit })
				|> (#Some(release)) { release }
				 & (#None()) { panic("dependencies_test.having: no release is at '" <> commit <> "'.") }
			requirements = arrays.map(found.needs, ((name, url)) {
				(name, manifests.#Git(url = url, directory = "", constraint = manifests.#Range(text = "^1.0.0")))
			})
			#Package(name = found.name, requirements = requirements, hash = "sha256:" <> strings.repeat(found.digit, 64))
		},
	))
}

// A source of NuGet that has 'Lib.Json', and 'Lib.Next', which has only a pre-release.
two_packages = #Sources(versions = (id) {
	strings.to_lower(id)
	|> ("lib.json") { nuget.#Listing(id = "Lib.Json", versions = arrays.of("1.0.0", "1.5.0", "2.0.0", "2.1.0-beta.1")) }
	 & ("lib.next") { nuget.#Listing(id = "Lib.Next", versions = arrays.of("1.0.0-beta.1")) }
	 & (_) { raise(#Refused(message = "No source of nuget.config has a package '" <> id <> "'.")) }
})

// Runs 'body' in a project 'app' with this manifest, beside a package in 'lib'. Returns what it returns, what it writes
// to standard error, and the files that are left.
in_project = [A, N](manifest : String, body : () <- (..N, #Repositories, #Sources, #Files, #Console) -> A) -> (
	value    = A,
	messages = String,
	manifest = String,
	lock     = String,
) {
	given = arrays.of[(String, files.Contents)](("app/i.toml", manifest), ("lib/i.toml", "name = \"lib\"\n"))
	captured = console.capture("", () {
		files.memory(given, () {
			value = having(world, () { body() <- (two_packages) })
			read = (path : String) <- (files : #Files) -> String { @if(files.exists(path), files.read(path), "") }
			(value, read("app/i.toml"), read("app/i.lock"))
		})
	})
	(value, after, lock) = captured.value.value
	(value = value, messages = captured.errors, manifest = after, lock = lock)
}

ships = (name : String) -> Bool { name == "postgresql" }

// The refusal of 'add' of one thing to a project with this manifest.
refusal_of_adding = (asked : String, manifest : String = "name = \"app\"\n") {
	in_project(manifest, () { testing.raises(() { dependencies.add("app", arrays.of(asked), "", ships) }) }).value
}

each_kind_of_dependency_is_added = () {
	added = in_project("name = \"app\"\n", () {
		dependencies.add("app", arrays.of("Lib.Json", "lib.json@~1", colors, untagged, "postgresql", "./lib"), "", ships)
		// The name of a dependency of a repository keeps its source.
		dependencies.add("app", arrays.of("colors@~1.0"), "", ships)
	})
	testing.equal(added.manifest, strings.join(arrays.of(
		"name = \"app\"",
		"",
		"[dependencies]",
		"\"Lib.Json\" = \">=1.5.0 <2.0.0\"",
		"colors = { git = \"https://example.com/colors\", version = \"~1.0\" }",
		"untagged = { git = \"https://example.com/untagged\", commit = \"" <> strings.repeat("5", 40) <> "\" }",
		"postgresql = { toolchain = true }",
		"lib = { path = \"../lib\" }",
		"",
	), "\n"))
	testing.contains(added.lock, "name = \"colors\"")
	testing.contains(added.lock, "name = \"shades\"")
	testing.contains(added.messages, "Locked 'colors' '1.2.0'\n")
	testing.contains(added.messages, "Locked 'untagged' commit '555555555555'\n")
	testing.contains(added.messages, "Added 'Lib.Json' '^2.0.0'\n")
	testing.contains(added.messages, "Added 'colors' '^1.2.0' from 'https://example.com/colors'\n")
	testing.contains(
		added.messages,
		"Added 'untagged' at commit '555555555555' from 'https://example.com/untagged', which has no release\n",
	)
	testing.contains(added.messages, "Added 'postgresql' of the toolchain\n")
	testing.contains(added.messages, "Added 'lib' from '../lib'\n")
}

a_commit_is_added_as_it_is = () {
	added = in_project("name = \"app\"\n", () {
		dependencies.add("app", arrays.of(colors <> "@" <> strings.repeat("1", 40)), "", ships)
	})
	testing.contains(added.manifest, "commit = \"" <> strings.repeat("1", 40) <> "\"")
	testing.contains(added.messages, "Added 'colors' at commit '111111111111' from 'https://example.com/colors'\n")
}

a_commit_is_added_to_a_dependency_by_its_name = () {
	manifest = "name = \"app\"\n\n[dependencies]\ncolors = { git = \"" <> colors <> "\", version = \"^1.0.0\" }\n"
	added = in_project(manifest, () {
		dependencies.add("app", arrays.of("colors@" <> strings.repeat("1", 40)), "", ships)
	})
	testing.contains(added.manifest, "commit = \"" <> strings.repeat("1", 40) <> "\"")
}

a_dependency_that_cannot_be_locked_leaves_the_manifest = () {
	manifest = "name = \"app\"\n\n[dependencies]\nshades = { git = \"https://example.com/shades\", version = \"^1.0.0\" }\n"
	added = in_project(manifest, () { testing.raises(() { dependencies.add("app", arrays.of(paint), "", ships) }) })
	testing.equal(added.manifest, manifest)
	testing.equal(
		added.value,
		#Refused(
			message = "'shades' comes from more than one repository: 'app' asks from 'https://example.com/shades', "
				<> "'paint 1.0.0' asks from 'https://example.com/fork'. Choose one in [overrides].",
		),
	)
	missing = in_project(manifest, () { testing.raises(() { dependencies.add("app", arrays.of("Missing"), "", ships) }) })
	testing.equal(missing.manifest, manifest)
	testing.equal(missing.value, #Refused(message = "No source of nuget.config has a package 'Missing'."))
}

a_version_that_no_package_has_is_refused = () {
	testing.equal(refusal_of_adding("Lib.Json@^9.0.0"), #Refused(message = "No version of 'Lib.Json' is in '^9.0.0'."))
	testing.equal(
		refusal_of_adding(colors <> "@^9.0.0"),
		#Refused(message = "No version of 'https://example.com/colors' is in '^9.0.0'."),
	)
	testing.equal(
		refusal_of_adding("Lib.Next"),
		#Refused(message = "'Lib.Next' has only pre-releases. Ask for one, as in 'Lib.Next@^1.0.0-beta.1'."),
	)
}

a_manifest_that_cannot_be_edited_is_refused = () {
	testing.equal(
		refusal_of_adding("Lib.Json", "name = \"app\"\ndependencies = { a = \"1.0.0\" }\n"),
		#Refused(message = "Write [dependencies] in 'app/i.toml' as a table, so that i can edit it."),
	)
	elsewhere = in_project("name = \"app\"\n", () {
		testing.raises(() { dependencies.add("elsewhere", arrays.of("Lib.Json"), "", ships) })
	})
	testing.equal(elsewhere.value, #Refused(message = "There is no 'elsewhere/i.toml'."))
}

a_removed_dependency_leaves_the_lock = () {
	removed = in_project("name = \"app\"\n", () {
		dependencies.add("app", arrays.of(colors, "Lib.Json"), "", ships)
		dependencies.remove("app", arrays.of("colors", "lib.json"))
	})
	testing.equal(removed.manifest, "name = \"app\"\n\n[dependencies]\n")
	testing.equal(removed.lock, "")
	testing.contains(removed.messages, "Removed 'colors' from i.toml\n")
	testing.contains(removed.messages, "Removed 'shades' from i.lock\n")
	refused = in_project("name = \"app\"\n", () { testing.raises(() { dependencies.remove("app", arrays.of("colors")) }) })
	testing.equal(refused.value, #Refused(message = "'app' has no dependency 'colors'."))
}

an_update_takes_the_newest_versions = () {
	manifest = strings.join(arrays.of(
		"name = \"app\"",
		"",
		"[dependencies]",
		"colors = { git = \"https://example.com/colors\", version = \"^1.0.0\" }",
		"\"Lib.Json\" = \"^1.0.0\"",
		"",
	), "\n")
	updated = in_project(manifest, () <- (files : #Files) {
		lock = strings.join(arrays.of(
			"version = 1",
			"",
			"[[package]]",
			"name = \"colors\"",
			"git = \"https://example.com/colors\"",
			"version = \"1.0.0\"",
			"commit = \"" <> strings.repeat("1", 40) <> "\"",
			"hash = \"sha256:" <> strings.repeat("1", 64) <> "\"",
			"",
		), "\n")
		refusals.or_refuse(() { files.write("app/i.lock", lock) })
		dependencies.update("app", arrays.of())
	})
	testing.contains(updated.manifest, "\"Lib.Json\" = \"^1.5.0\"")
	testing.contains(updated.lock, "version = \"1.2.0\"")
	testing.contains(updated.messages, "Changed 'colors' from '1.0.0' to '1.2.0'\n")
	testing.contains(updated.messages, "Changed 'Lib.Json' from '^1.0.0' to '^1.5.0'\n")
}
