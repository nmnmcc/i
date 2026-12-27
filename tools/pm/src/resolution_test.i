// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/locks,
	pm/manifests,
	(#Refused) = pm/refusals,
	repositories = (#Package, #Repositories) = pm/repositories,
	pm/resolution,
	pm/versions,
	std/collections/arrays,
	std/data/strings,
	(catch) = std/failures,
	options = (#None, #Some) = std/options,
	(#Error, #Ok) = std/results,
	std/testing,
)

(
	the_newest_release_in_the_range_is_taken,
	a_locked_release_stays_while_the_ranges_take_it,
	a_conflict_takes_an_older_release,
	a_conflict_that_nothing_settles_says_who_asks,
	a_name_from_two_repositories_is_refused,
	a_commit_is_taken_as_it_is,
	an_override_takes_the_place_of_what_packages_ask,
	a_pre_release_is_taken_only_when_asked_for,
)

// A release of a package, at an address that is its name unless it says otherwise, with what it asks of others: names,
// which are their addresses, and ranges.
#Release = (name = String, version = String, needs = Array[(String, String)], url = String)

released = (name : String, version : String, needs : Array[(String, String)] = arrays.of(), url : String = name) -> #Release {
	#Release(name = name, version = version, needs = needs, url = url)
}

// The requirement of a package at an address of its name, at a range.
git = (name : String, range : String) -> manifests.#Git {
	manifests.#Git(url = name, directory = "", range = #Some(range), commit = #None())
}

commit_of = (release : #Release) -> String { release.url <> "@" <> release.version }

// Repositories that have these releases, and nothing else.
having = [A, N](releases : Array[#Release], body : () <- (..N, #Repositories) -> A) -> A {
	source = #Repositories(
		releases = (url : String, _directory : String) -> Array[(versions.#Version, String)] {
			of = arrays.filter(releases, (release : #Release) -> Bool { release.url == url })
			arrays.flat_map(of, (release : #Release) -> Array[(versions.#Version, String)] {
				versions.version(release.version)
				|> (#Some(found)) { arrays.of((found, commit_of(release))) }
				 & (#None()) { arrays.of() }
			})
		},
		package = (_url : String, _directory : String, commit : String) -> #Package {
			found = arrays.find(releases, (release : #Release) -> Bool { commit_of(release) == commit })
				|> (#Some(release)) { release }
				 & (#None()) { panic("resolution_test: no release is at " <> commit <> ".") }
			requirements = arrays.map(found.needs, (need : (String, String)) -> (String, manifests.#Git) {
				(need.0, git(need.0, need.1))
			})
			#Package(name = found.name, requirements = requirements, hash = "sha256:" <> commit)
		},
	)
	body() <- (source)
}

// The releases that are chosen for what 'app' asks, or the message of the refusal.
chosen = (
	releases  : Array[#Release],
	asked     : Array[(String, manifests.#Git)],
	locked    : Array[locks.#Locked] = arrays.of(),
	overrides : Array[(String, manifests.Source)] = arrays.of(),
) -> String {
	requirements = arrays.map(asked, (entry : (String, manifests.#Git)) -> resolution.#Requirement {
		resolution.#Requirement(name = entry.0, git = entry.1, by = "app")
	})
	catch(() { having(releases, () { resolution.resolve(requirements, locked, overrides) }) })
	|> (#Ok(packages)) {
		strings.join(arrays.map(packages, (package : resolution.#Chosen) -> String {
			package.name <> " " <> { package.version |> (#Some(found)) { found.text } & (#None()) { package.commit } }
		}), ", ")
	}
	 & (#Error(#Refused(message = message))) { message }
}

ask = (name : String, range : String) -> (String, manifests.#Git) { (name, git(name, range)) }

library = arrays.of(
	released("a", "1.0.0"),
	released("a", "1.4.0"),
	released("a", "2.0.0"),
	released("b", "1.0.0"),
	released("b", "1.2.0"),
	released("b", "2.0.0"),
	released("tool", "1.0.0", arrays.of(("b", "^1.0.0"))),
	released("tool", "1.5.0", arrays.of(("b", "^2.0.0"))),
	released("edge", "0.9.0"),
	released("edge", "1.0.0-rc.1"),
	released("b", "1.0.0", url = "b-fork"),
)

the_newest_release_in_the_range_is_taken = () {
	testing.equal(chosen(library, arrays.of(ask("a", "^1.0.0"), ask("b", "*"))), "a 1.4.0, b 2.0.0")
	testing.equal(chosen(library, arrays.of(ask("tool", "^1.0.0"))), "b 2.0.0, tool 1.5.0")
}

a_locked_release_stays_while_the_ranges_take_it = () {
	locked = arrays.of(locks.#Locked(name = "a", url = "a", directory = "", version = "1.0.0", commit = "a@1.0.0", hash = ""))
	testing.equal(chosen(library, arrays.of(ask("a", "^1.0.0")), locked), "a 1.0.0")
	testing.equal(chosen(library, arrays.of(ask("a", "^1.2.0")), locked), "a 1.4.0")
}

a_conflict_takes_an_older_release = () {
	testing.equal(chosen(library, arrays.of(ask("tool", "^1.0.0"), ask("b", "^1.0.0"))), "b 1.2.0, tool 1.0.0")
}

a_conflict_that_nothing_settles_says_who_asks = () {
	testing.equal(
		chosen(library, arrays.of(ask("tool", "~1.5.0"), ask("b", "~1.2.0"))),
		"No release of 'b' at b is what all ask for: 'app' asks for ~1.2.0, 'tool 1.5.0' asks for ^2.0.0. Choose one in [overrides].",
	)
	testing.equal(
		chosen(library, arrays.of(ask("a", "^3.0.0"))),
		"No release of 'a' at a is what all ask for: 'app' asks for ^3.0.0. Choose one in [overrides].",
	)
	testing.equal(
		chosen(library, arrays.of(ask("c", "^1.0.0"))),
		"'c' has no release at c. Ask for a commit, or tag a release such as 'v1.0.0'.",
	)
}

a_name_from_two_repositories_is_refused = () {
	fork = manifests.#Git(url = "b-fork", directory = "", range = #Some("^1.0.0"), commit = #None())
	testing.equal(
		chosen(library, arrays.of(("b", fork), ask("tool", "1.0.0"))),
		"'b' comes from more than one repository: 'app' asks from b-fork, 'tool 1.0.0' asks from b. Choose one in [overrides].",
	)
}

a_commit_is_taken_as_it_is = () {
	at = (commit : String) -> manifests.#Git {
		manifests.#Git(url = "b", directory = "", range = #None(), commit = #Some(commit))
	}
	testing.equal(chosen(library, arrays.of(("b", at("b@1.0.0")))), "b 1.0.0")
	// A range of another package that the release at the commit is in is satisfied.
	testing.equal(chosen(library, arrays.of(("b", at("b@1.0.0")), ask("tool", "1.0.0"))), "b 1.0.0, tool 1.0.0")
}

an_override_takes_the_place_of_what_packages_ask = () {
	overrides = arrays.of(("b", git("b", "1.0.0")))
	testing.equal(chosen(library, arrays.of(ask("tool", "^1.0.0")), arrays.of(), overrides), "b 1.0.0, tool 1.5.0")
}

a_pre_release_is_taken_only_when_asked_for = () {
	testing.equal(chosen(library, arrays.of(ask("edge", "*"))), "edge 0.9.0")
	testing.equal(chosen(library, arrays.of(ask("edge", "^1.0.0-rc.1"))), "edge 1.0.0-rc.1")
}
