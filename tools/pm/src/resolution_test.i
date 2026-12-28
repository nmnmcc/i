// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/locks,
	pm/manifests,
	(#Refused) = pm/refusals,
	(#Package, #Repositories) = pm/repositories,
	pm/resolution,
	pm/versions,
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
	a_locked_commit_stays_where_its_tag_has_moved,
	a_conflict_goes_back_to_the_decision_that_made_it,
	a_release_that_a_build_cannot_use_is_passed_over,
	a_package_of_another_name_is_refused,
	an_override_by_a_directory_brings_what_it_asks,
)

// A release of a package, at an address that is its name unless it says otherwise, with what it asks of others: names,
// which are their addresses, and ranges. A commit that no tag names is not a release that the repository lists.
#Release = (name = String, version = String, needs = Array[(String, String)], url = String, commit = String, tagged = Bool)

release = (
	name    : String,
	version : String,
	needs   : Array[(String, String)] = arrays.of(),
	url     : String = name,
	commit  : String = url <> "@" <> version,
	tagged  : Bool = #True(),
) -> #Release {
	#Release(name = name, version = version, needs = needs, url = url, commit = commit, tagged = tagged)
}

// The requirement of a package at an address of its name, at a range.
git = (name : String, range : String) -> manifests.#Git {
	manifests.#Git(url = name, directory = "", constraint = manifests.#Range(text = range))
}

// Runs 'body' with repositories that have these releases, and nothing else. 'fetched' is told each commit that a
// package is asked at.
having = [A, N](releases : Array[#Release], body : () <- (..N, #Repositories) -> A, fetched : (String) -> () = (_) { () }) -> A {
	source = #Repositories(
		releases = (url, _directory) {
			of = arrays.filter(releases, (release) { release.url == url && release.tagged })
			arrays.choose(of, (release) {
				versions.parse(release.version) |> options.map((version) { (version, release.commit) })
			})
		},
		head = (url) { panic("resolution_test.having: the resolver does not ask for the head of '" <> url <> "'.") },
		package = (_url, _directory, commit) {
			fetched(commit)
			found = arrays.find(releases, (release) { release.commit == commit })
				|> (#Some(release)) { release }
				 & (#None()) { panic("resolution_test.having: no release is at '" <> commit <> "'.") }
			requirements = arrays.map(found.needs, ((name, range)) { (name, git(name, range)) })
			#Package(name = found.name, requirements = requirements, hash = "sha256:" <> commit)
		},
	)
	body() <- (source)
}

// The releases that are chosen for what 'app' asks, as text.
chosen = (
	releases  : Array[#Release],
	asked     : Array[(String, manifests.#Git)],
	locked    : Array[locks.#Entry] = arrays.of(),
	overrides : Array[(String, manifests.Source)] = arrays.of(),
	replaced  : Array[(String, Array[resolution.#Requirement])] = arrays.of(),
) -> String {
	requirements = arrays.map(asked, ((name, git)) {
		resolution.#Requirement(name = name, git = git, by = "app", from = #None())
	})
	packages = having(releases, () { resolution.resolve(requirements, locked, overrides, replaced = replaced) })
	strings.join(arrays.map(packages, (package) {
		version = package.version |> (#Some(version)) { version.text } & (#None()) { package.commit }
		// The commit, where it is not that of the release.
		at = @if(package.commit == package.url <> "@" <> version, "", " at " <> package.commit)
		package.name <> " " <> version <> at
	}), ", ")
}

ask = (name : String, range : String) -> (String, manifests.#Git) { (name, git(name, range)) }

library = arrays.of(
	release("a", "1.0.0"),
	release("a", "1.4.0"),
	release("a", "2.0.0"),
	release("b", "1.0.0"),
	release("b", "1.2.0"),
	release("b", "2.0.0"),
	release("tool", "1.0.0", arrays.of(("b", "^1.0.0"))),
	release("tool", "1.5.0", arrays.of(("b", "^2.0.0"))),
	release("edge", "0.9.0"),
	release("edge", "1.0.0-rc.1"),
	release("b", "1.0.0", url = "b-fork"),
)

// A lock that records 'a' at 'commit' with the version 1.0.0.
locked_a = (commit : String) {
	arrays.of(locks.#Entry(name = "a", url = "a", directory = "", version = #Some("1.0.0"), commit = commit, hash = ""))
}

the_newest_release_in_the_range_is_taken = () {
	testing.equal(chosen(library, arrays.of(ask("a", "^1.0.0"), ask("b", "*"))), "a 1.4.0, b 2.0.0")
	testing.equal(chosen(library, arrays.of(ask("tool", "^1.0.0"))), "b 2.0.0, tool 1.5.0")
}

a_locked_release_stays_while_the_ranges_take_it = () {
	testing.equal(chosen(library, arrays.of(ask("a", "^1.0.0")), locked_a("a@1.0.0")), "a 1.0.0")
	testing.equal(chosen(library, arrays.of(ask("a", "^1.2.0")), locked_a("a@1.0.0")), "a 1.4.0")
}

a_conflict_takes_an_older_release = () {
	testing.equal(chosen(library, arrays.of(ask("tool", "^1.0.0"), ask("b", "^1.0.0"))), "b 1.2.0, tool 1.0.0")
}

a_conflict_that_nothing_settles_says_who_asks = () {
	testing.equal(
		testing.raises(() { chosen(library, arrays.of(ask("tool", "~1.5.0"), ask("b", "~1.2.0"))) }),
		#Refused(
			message = "No release of 'b' at 'b' is what all ask for: 'app' asks for '~1.2.0', 'tool 1.5.0' asks for '^2.0.0'. "
				<> "Choose one in [overrides].",
		),
	)
	testing.equal(
		testing.raises(() { chosen(library, arrays.of(("b", at_commit("b@1.0.0")), ask("tool", "1.5.0"))) }),
		#Refused(
			message = "No release of 'b' at 'b' is what all ask for: 'app' asks for commit 'b@1.0.0', "
				<> "'tool 1.5.0' asks for '^2.0.0'. Choose one in [overrides].",
		),
	)
	testing.equal(
		testing.raises(() { chosen(library, arrays.of(ask("a", "^3.0.0"))) }),
		#Refused(message = "No release of 'a' at 'a' is what all ask for: 'app' asks for '^3.0.0'. Choose one in [overrides]."),
	)
	testing.equal(
		testing.raises(() { chosen(library, arrays.of(ask("c", "^1.0.0"))) }),
		#Refused(message = "'c' has no release at 'c'. Ask for a commit, or tag a release such as 'v1.0.0'."),
	)
}

a_name_from_two_repositories_is_refused = () {
	fork = git("b-fork", "^1.0.0")
	testing.equal(
		testing.raises(() { chosen(library, arrays.of(("b", fork), ask("tool", "1.0.0"))) }),
		#Refused(
			message = "'b' comes from more than one repository: 'app' asks from 'b-fork', 'tool 1.0.0' asks from 'b'. "
				<> "Choose one in [overrides].",
		),
	)
}

// The requirement of 'b' at one commit.
at_commit = (commit : String) -> manifests.#Git {
	manifests.#Git(url = "b", directory = "", constraint = manifests.#Commit(hash = commit))
}

a_commit_is_taken_as_it_is = () {
	testing.equal(chosen(library, arrays.of(("b", at_commit("b@1.0.0")))), "b 1.0.0")
	// A range of another package that the release at the commit is in is satisfied.
	testing.equal(chosen(library, arrays.of(("b", at_commit("b@1.0.0")), ask("tool", "1.0.0"))), "b 1.0.0, tool 1.0.0")
}

an_override_takes_the_place_of_what_packages_ask = () {
	overrides = arrays.of(("b", git("b", "1.0.0")))
	testing.equal(chosen(library, arrays.of(ask("tool", "^1.0.0")), overrides = overrides), "b 1.0.0, tool 1.5.0")
}

a_pre_release_is_taken_only_when_asked_for = () {
	testing.equal(chosen(library, arrays.of(ask("edge", "*"))), "edge 0.9.0")
	testing.equal(chosen(library, arrays.of(ask("edge", "^1.0.0-rc.1"))), "edge 1.0.0-rc.1")
}

a_locked_commit_stays_where_its_tag_has_moved = () {
	moved = arrays.append(library, arrays.of(release("a", "1.0.0", commit = "a@old", tagged = #False())))
	testing.equal(chosen(moved, arrays.of(ask("a", "^1.0.0")), locked_a("a@old")), "a 1.0.0 at a@old")
	// A range that the locked version is not in moves to a release.
	testing.equal(chosen(moved, arrays.of(ask("a", "^1.4.0")), locked_a("a@old")), "a 1.4.0")
}

// A conflict about 'zed' that 'a' causes is settled by another 'a', not by every other version of the packages between.
a_conflict_goes_back_to_the_decision_that_made_it = () {
	others = arrays.flat_map(arrays.range(1, 6), (n) {
		name = "d" <> show(n)
		arrays.map(arrays.range(0, 4), (minor) { release(name, "1." <> show(minor) <> ".0") })
	})
	releases = arrays.append(others, arrays.of(
		release("a", "1.0.0", arrays.of(("zed", "^1.0.0"))),
		release("a", "2.0.0", arrays.of(("zed", "^2.0.0"))),
		release("zed", "1.0.0"),
		release("zed", "2.0.0"),
	))
	asked = arrays.concat(arrays.of(
		arrays.of(ask("a", "*")),
		arrays.map(arrays.range(1, 6), (n) { ask("d" <> show(n), "*") }),
		arrays.of(ask("zed", "^1.0.0")),
	))
	requirements = arrays.map(asked, ((name, git)) {
		resolution.#Requirement(name = name, git = git, by = "app", from = #None())
	})
	states.cell(0, (read, _, update) {
		count = (_ : String) {
			_ = update((n : Int) { n + 1 })
			()
		}
		packages = having(releases, () { resolution.resolve(requirements, arrays.of(), arrays.of()) }, fetched = count)
		testing.equal(arrays.length(packages), 7)
		testing.check(read() < 20, "The search went back through every version: " <> show(read()) <> " packages.")
	})
}

a_release_that_a_build_cannot_use_is_passed_over = () {
	renamed = arrays.append(library, arrays.of(release("other", "1.9.0", url = "a")))
	testing.equal(chosen(renamed, arrays.of(ask("a", "^1.0.0"))), "a 1.4.0")
}

a_package_of_another_name_is_refused = () {
	releases = arrays.of(release("other", "1.9.0", url = "a"))
	testing.equal(
		testing.raises(() { chosen(releases, arrays.of(ask("a", "*"))) }),
		#Refused(message = "'app' asks for 'a', and the package at 'a' is named 'other'."),
	)
}

an_override_by_a_directory_brings_what_it_asks = () {
	overrides = arrays.of(("b", manifests.#Directory(path = "../b")))
	asked = resolution.#Requirement(name = "a", git = git("a", "^1.0.0"), by = "b", from = #None())
	replaced = arrays.of(("b", arrays.of(asked)))
	testing.equal(
		chosen(library, arrays.of(ask("tool", "^1.0.0")), overrides = overrides, replaced = replaced),
		"a 1.4.0, tool 1.5.0",
	)
}
