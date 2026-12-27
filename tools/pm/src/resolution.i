// SPDX-License-Identifier: GPL-3.0-or-later

// Which version of each package of git repositories a build takes: of those that are in every range that the build asks
// of it, the one that the lock records, or else the newest. As i has one package of each name, a version that conflicts
// with what was chosen before makes the search go back and try an older one.

(
	pm/locks,
	pm/manifests,
	(#Refused) = pm/refusals,
	repositories = (#Repositories) = pm/repositories,
	pm/versions,
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if, not) = std/core,
	std/data/strings,
	options = (#None, #Some, Option) = std/options,
	(#Error, #Ok, Result) = std/results,
)

(
	#Requirement(..),
	#Chosen(..),
	resolve,
)

// What a package asks of a repository. 'by' names the package in a message, such as "app" or "colors 1.2.0".
#Requirement = (name = String, git = manifests.#Git, by = String)

// A package that the build takes. 'version' is that of the release at the commit, if there is one.
#Chosen = (name = String, url = String, directory = String, version = Option[versions.#Version], commit = String, hash = String)

#Candidate = (version = Option[versions.#Version], commit = String)

// What a search has decided, and what it has seen asked, which a conflict names.
#State = (chosen = #Map[String, #Chosen], asked = Array[#Requirement])

// Chooses the packages for what the program asks, in the order of their names. 'overrides' take the place of what the
// packages ask; 'locked' are the packages of the lock, whose versions stay where they can.
resolve = (requirements : Array[#Requirement], locked : Array[locks.#Locked], overrides : Array[(String, manifests.Source)]) -> Array[#Chosen] {
	solved = solve(#State(chosen = maps.empty(), asked = arrays.of()), requirements, locked, overrides)
	solved
	|> (#Ok(state)) { arrays.sort_by(maps.values(state.chosen), (chosen : #Chosen) { chosen.name }) }
	 & (#Error(message)) { refusals.refuse(message) }
}

// Decides the packages of the requirements that are pending, or says why it cannot.
solve = (state : #State, pending : Array[#Requirement], locked : Array[locks.#Locked], overrides : Array[(String, manifests.Source)]) -> Result[#State, String] {
	arrays.first(pending)
	|> (#None()) { #Ok(state) }
	 & (#Some(next)) {
		rest = arrays.skip(pending, 1)
		seen = #State(..state, asked = arrays.append(state.asked, arrays.of(next)))
		maps.get(state.chosen, next.name)
		|> (#Some(found)) {
			agrees(next.git, found)
			|> (#True()) { solve(seen, rest, locked, overrides) }
			 & (#False()) { #Error(conflict(next.name, arrays.append(seen.asked, rest))) }
		}
		 & (#None()) {
			found = candidates(next, rest, locked)
			arrays.is_empty(found)
			|> (#True()) { #Error(nothing_to_take(next, arrays.append(seen.asked, rest))) }
			 & (#False()) { attempt(found, next, seen, rest, locked, overrides) }
		 }
	 }
}

// Tries the candidates for a package one after the other, and keeps the reason of the first one that fails.
attempt = (
	found     : Array[#Candidate],
	next      : #Requirement,
	state     : #State,
	rest      : Array[#Requirement],
	locked    : Array[locks.#Locked],
	overrides : Array[(String, manifests.Source)],
) <- (source : #Repositories, _ : #Fail[#Refused]) -> Result[#State, String] {
	candidate = arrays.first(found) |> (#Some(first)) { first } & (#None()) { panic("resolution: no candidate is left.") }
	package = source.package(next.git.url, next.git.directory, candidate.commit)
	@if(package.name == next.name, (), refusals.refuse(
		"'" <> next.by <> "' asks for '" <> next.name <> "', and the package at " <> next.git.url <> " is named '" <> package.name <> "'.",
	))
	chosen = #Chosen(
		name      = next.name,
		url       = next.git.url,
		directory = next.git.directory,
		version   = candidate.version,
		commit    = candidate.commit,
		hash      = package.hash,
	)
	described = next.name <> " " <> version_of(candidate)
	required = overridden(arrays.map(package.requirements, (entry : (String, manifests.#Git)) -> #Requirement {
		#Requirement(name = entry.0, git = entry.1, by = described)
	}), overrides)
	solved = solve(#State(..state, chosen = maps.insert(state.chosen, next.name, chosen)), arrays.append(rest, required), locked, overrides)
	solved
	|> (#Ok(_)) { solved }
	 & (#Error(_)) {
		others = arrays.skip(found, 1)
		arrays.is_empty(others)
		|> (#True()) { solved }
		 & (#False()) {
			later = attempt(others, next, state, rest, locked, overrides)
			later |> (#Ok(_)) { later } & (#Error(_)) { solved }
		 }
	 }
}

// The requirements after '[overrides]': one that names a git repository takes its place, and one that names another
// source leaves the repositories.
overridden = (requirements : Array[#Requirement], overrides : Array[(String, manifests.Source)]) -> Array[#Requirement] {
	arrays.flat_map(requirements, (required : #Requirement) -> Array[#Requirement] {
		arrays.find(overrides, (entry : (String, manifests.Source)) -> Bool { entry.0 == required.name })
		|> (#None()) { arrays.of(required) }
		 & (#Some(entry)) {
			entry.1
			|> (git : manifests.#Git) { arrays.of(#Requirement(..required, git = git)) }
			 & (_) { arrays.of() }
		 }
	})
}

// The candidates for a package: what is in every range and commit that is asked of it so far, the locked one first, then
// from the newest.
candidates = (next : #Requirement, rest : Array[#Requirement], locked : Array[locks.#Locked]) <- (
	source : #Repositories,
	_      : #Fail[#Refused],
) -> Array[#Candidate] {
	all = arrays.append(arrays.of(next), arrays.filter(rest, (other : #Requirement) -> Bool { other.name == next.name }))
	one_source = arrays.forall(all, (other : #Requirement) -> Bool { same_source(other.git, next.git) })
	@if(not(one_source), arrays.of(), {
		releases = source.releases(next.git.url, next.git.directory)
		commits = arrays.distinct(arrays.flat_map(all, (other : #Requirement) { options.to_array(other.git.commit) }))
		ranges = arrays.flat_map(all, (other : #Requirement) { options.to_array(other.git.range) })
		unordered = arrays.is_empty(commits)
			|> (#True()) {
				arrays.map(releases, (release : (versions.#Version, String)) -> #Candidate {
					#Candidate(version = #Some(release.0), commit = release.1)
				})
			}
			 & (#False()) {
				@if(arrays.length(commits) > 1, arrays.of(), arrays.map(commits, (commit : String) -> #Candidate {
					named = arrays.find(releases, (release : (versions.#Version, String)) -> Bool { release.1 == commit })
					#Candidate(version = options.map(named, (release : (versions.#Version, String)) { release.0 }), commit = commit)
				}))
			 }
		taken = arrays.filter(unordered, (candidate : #Candidate) -> Bool {
			arrays.forall(ranges, (written : String) -> Bool { in_range(candidate.version, written) })
		})
		newest = arrays.sort_with(taken, (left : #Candidate, right : #Candidate) -> Int { newer(left, right) })
		preferred = arrays.find(locked, (entry : locks.#Locked) -> Bool {
			entry.name == next.name && repositories.same_repository(entry.url, next.git.url) && entry.directory == next.git.directory
		})
		preferred
		|> (#None()) { newest }
		 & (#Some(entry)) {
			(first, others) = arrays.partition(newest, (candidate : #Candidate) -> Bool { candidate.commit == entry.commit })
			arrays.append(first, others)
		 }
	})
}

// The order of candidates, newest first. One without a release comes last.
newer = (left : #Candidate, right : #Candidate) -> Int {
	(left.version, right.version)
	|> ((#Some(a), #Some(b))) { versions.order(b, a) }
	 & ((#Some(_), #None())) { -1 }
	 & ((#None(), #Some(_))) { 1 }
	 & (_) { 0 }
}

in_range = (version : Option[versions.#Version], written : String) -> Bool {
	range = versions.range(written)
	(range, version)
	|> ((#Some(taken), #Some(found))) { versions.matches(taken, found) }
	 & (_) { #False() }
}

agrees = (git : manifests.#Git, chosen : #Chosen) -> Bool {
	repositories.same_repository(git.url, chosen.url) && git.directory == chosen.directory
		&& { git.commit |> (#Some(commit)) { commit == chosen.commit } & (#None()) { #True() } }
		&& { git.range |> (#Some(written)) { in_range(chosen.version, written) } & (#None()) { #True() } }
}

same_source = (left : manifests.#Git, right : manifests.#Git) -> Bool {
	repositories.same_repository(left.url, right.url) && left.directory == right.directory
}

// Why there is no candidate for a package.
nothing_to_take = (next : #Requirement, requirements : Array[#Requirement]) <- (source : #Repositories) -> String {
	releases = source.releases(next.git.url, next.git.directory)
	@if(
		arrays.is_empty(releases) && options.is_none(next.git.commit),
		"'" <> next.name <> "' has no release at " <> place(next.git) <> ". Ask for a commit, or tag a release such as 'v1.0.0'.",
		conflict(next.name, requirements),
	)
}

// Why there is no version of a package, from all that asks for it.
conflict = (name : String, requirements : Array[#Requirement]) -> String {
	all = arrays.distinct(arrays.filter(requirements, (required : #Requirement) -> Bool { required.name == name }))
	first = arrays.first(all) |> (#Some(found)) { found } & (#None()) { panic("resolution: nothing asks for '" <> name <> "'.") }
	one_source = arrays.forall(all, (other : #Requirement) -> Bool { same_source(other.git, first.git) })
	asks = arrays.map(all, (required : #Requirement) -> String {
		asked = @if(one_source, "for " <> asked_of(required.git), "from " <> place(required.git))
		"'" <> required.by <> "' asks " <> asked
	})
	problem = @if(
		one_source,
		"No release of '" <> name <> "' at " <> place(first.git) <> " is what all ask for: ",
		"'" <> name <> "' comes from more than one repository: ",
	)
	problem <> strings.join(asks, ", ") <> ". Choose one in [overrides]."
}

asked_of = (git : manifests.#Git) -> String {
	git.commit
	|> (#Some(commit)) { "commit " <> strings.take(commit, 12) }
	 & (#None()) { options.default_value(git.range, "") }
}

place = (git : manifests.#Git) -> String {
	@if(git.directory == "", git.url, git.url <> " (" <> git.directory <> ")")
}

version_of = (candidate : #Candidate) -> String {
	candidate.version
	|> (#Some(version)) { version.text }
	 & (#None()) { "commit " <> strings.take(candidate.commit, 12) }
}
