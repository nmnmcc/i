// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/commands/editing,
	pm/manifests,
	nuget        = (#Found, #Sources) = pm/nuget,
	refusals     = (#Refused) = pm/refusals,
	repositories = (#Package, #Repositories) = pm/repositories,
	pm/versions,
	std/collections/arrays,
	(if) = std/core,
	std/data/strings,
	(catch) = std/failures,
	(#Error, #Ok) = std/results,
	console = (#Console) = std/system/console,
	files   = (#Files) = std/system/files,
	std/testing,
)

(
	each_kind_of_dependency_is_added,
	a_dependency_that_cannot_be_locked_leaves_the_manifest,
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
		releases = (url : String, _directory : String) -> Array[(versions.#Version, String)] {
			of = arrays.filter(releases, (release : #Release) -> Bool { release.url == url && release.url != untagged })
			arrays.flat_map(of, (release : #Release) -> Array[(versions.#Version, String)] {
				versions.version(release.version)
				|> (#Some(found)) { arrays.of((found, commit_of(release))) }
				 & (#None()) { arrays.of() }
			})
		},
		head = (url : String) -> String {
			arrays.find(releases, (release : #Release) -> Bool { release.url == url })
			|> (#Some(release)) { commit_of(release) }
			 & (#None()) { panic("editing_test: nothing is at " <> url <> ".") }
		},
		package = (_url : String, _directory : String, commit : String) -> #Package {
			found = arrays.find(releases, (release : #Release) -> Bool { commit_of(release) == commit })
				|> (#Some(release)) { release }
				 & (#None()) { panic("editing_test: no release is at " <> commit <> ".") }
			requirements = arrays.map(found.needs, (need : (String, String)) -> (String, manifests.#Git) {
				(need.0, manifests.#Git(url = need.1, directory = "", range = #Some("^1.0.0"), commit = #None()))
			})
			#Package(name = found.name, requirements = requirements, hash = "sha256:" <> strings.repeat(found.digit, 64))
		},
	))
}

sources = #Sources(versions = (id : String) <- (_ : #Fail[#Refused]) -> #Found {
	strings.to_lower(id) == "lib.json"
	|> (#True()) { #Found(id = "Lib.Json", versions = arrays.of("1.0.0", "1.5.0", "2.0.0", "2.1.0-beta.1")) }
	 & (#False()) { raise(#Refused(message = "No source of nuget.config has a package '" <> id <> "'.")) }
})

// Runs 'body' in a project 'app' with this manifest, beside a package in 'lib', and returns what it answers, what it
// writes to standard error, and the files that are left.
in_project = [A](manifest : String, body : () <- (#Repositories, #Sources, #Files, #Console, #Fail[#Refused]) -> A) -> (String, String, String) {
	given = arrays.of[(String, files.Contents)](("app/i.toml", manifest), ("lib/i.toml", "name = \"lib\"\n"))
	captured = console.capture("", () {
		files.memory(given, () {
			outcome = catch(() { having(world, () { body() <- (sources) }) })
			message = outcome |> (#Ok(_)) { "" } & (#Error(#Refused(message = message))) { message }
			read = (path : String) <- (disk : #Files) -> String { @if(disk.exists(path), disk.read(path), "") }
			(message, read("app/i.toml"), read("app/i.lock"))
		})
	})
	(message, manifest_after, lock) = captured.value.value
	(message <> captured.errors, manifest_after, lock)
}

shipped = (name : String) -> Bool { name == "postgresql" }

each_kind_of_dependency_is_added = () {
	(said, manifest, lock) = in_project("name = \"app\"\n", () {
		editing.add("app", arrays.of("Lib.Json", "lib.json@~1", colors, untagged, "postgresql", "./lib"), "", shipped)
		// The name of a dependency of a repository keeps its source.
		editing.add("app", arrays.of("colors@~1.0"), "", shipped)
	})
	testing.equal(manifest, strings.join(arrays.of(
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
	testing.check(strings.contains(lock, "name = \"colors\"") && strings.contains(lock, "name = \"shades\""), lock)
	testing.check(strings.contains(said, "Added Lib.Json ^2.0.0\n"), said)
	testing.check(strings.contains(said, "Added untagged at commit 555555555555 from https://example.com/untagged, which has no release\n"), said)
}

a_dependency_that_cannot_be_locked_leaves_the_manifest = () {
	manifest = "name = \"app\"\n\n[dependencies]\nshades = { git = \"https://example.com/shades\", version = \"^1.0.0\" }\n"
	(said, after, _) = in_project(manifest, () { editing.add("app", arrays.of(paint), "", shipped) })
	testing.equal(after, manifest)
	testing.check(strings.contains(said, "'shades' comes from more than one repository"), said)
	(refused, unchanged, _) = in_project(manifest, () { editing.add("app", arrays.of("Missing"), "", shipped) })
	testing.equal(unchanged, manifest)
	testing.check(strings.contains(refused, "has a package 'Missing'"), refused)
}

a_removed_dependency_leaves_the_lock = () {
	(said, manifest, lock) = in_project("name = \"app\"\n", () {
		editing.add("app", arrays.of(colors, "Lib.Json"), "", shipped)
		editing.remove("app", arrays.of("colors", "lib.json"))
	})
	testing.equal(manifest, "name = \"app\"\n\n[dependencies]\n")
	testing.equal(lock, "")
	testing.check(strings.contains(said, "Removed shades from i.lock\n"), said)
	(refused, _, _) = in_project("name = \"app\"\n", () { editing.remove("app", arrays.of("colors")) })
	testing.check(strings.contains(refused, "'app' has no dependency 'colors'."), refused)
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
	(said, after, lock) = in_project(manifest, () <- (disk : #Files) {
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
		refusals.of_files(() { disk.write("app/i.lock", lock) })
		editing.update("app", arrays.of())
	})
	testing.check(strings.contains(after, "\"Lib.Json\" = \"^1.5.0\""), after)
	testing.check(strings.contains(lock, "version = \"1.2.0\""), lock)
	testing.check(strings.contains(said, "Changed colors from 1.0.0 to 1.2.0\n"), said)
	testing.check(strings.contains(said, "Changed Lib.Json from ^1.0.0 to ^1.5.0\n"), said)
}
