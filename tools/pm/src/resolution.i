// SPDX-License-Identifier: GPL-3.0-or-later

// Which version of each package of git repositories a build takes: of those that are in every range that the build asks
// of it, the one that the lock records, or else the newest. As i has one package of each name, a version that conflicts
// with what was chosen before makes the search go back. It goes back to the last decision that took part in the
// conflict, and not through every one after it (conflict-directed backjumping).

(
	pm/locks,
	pm/manifests,
	(#Refused) = pm/refusals,
	repositories = (#Package, #Repositories, #Unusable) = pm/repositories,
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

// What a package asks of a repository. 'by' names the package in a message, such as "app" or "colors 1.2.0", and 'from'
// is the package of the search that asked, or "" for the program and the directories that it reaches by path.
#Requirement = (name = String, git = manifests.#Git, by = String, from = String)

// A package that the build takes. 'version' is that of the release at the commit, if there is one.
#Chosen = (name = String, url = String, directory = String, version = Option[versions.#Version], commit = String, hash = String)

#Candidate = (version = Option[versions.#Version], commit = String)

// What a search has decided, and what it has seen asked, which a conflict names.
#State = (chosen = #Map[String, #Chosen], asked = Array[#Requirement])

// Why a search failed, and the packages whose other versions could make it succeed.
#Failure = (message = String, blame = Array[String])

// What a search needs besides its state.
#Given = (locked = Array[locks.#Locked], overrides = Array[(String, manifests.Source)], replaced = Array[(String, Array[#Requirement])])

// Chooses the packages for what the program asks, in the order of their names. 'locked' are the packages of the lock,
// whose versions stay where they can; 'overrides' take the place of what packages ask, and 'replaced' is what the
// overrides that are directories ask of repositories themselves.
resolve = (
	requirements : Array[#Requirement],
	locked       : Array[locks.#Locked],
	overrides    : Array[(String, manifests.Source)],
	replaced     : Array[(String, Array[#Requirement])] = arrays.of(),
) -> Array[#Chosen] {
	context = #Given(locked = locked, overrides = overrides, replaced = replaced)
	solved = solve(#State(chosen = maps.empty(), asked = arrays.of()), requirements, context)
	solved
	|> (#Ok(state)) { arrays.sort_by(maps.values(state.chosen), (chosen : #Chosen) { chosen.name }) }
	 & (#Error(failure)) { refusals.refuse(failure.message) }
}

// Decides the packages of the requirements that are pending, or says why it cannot.
solve = (state : #State, pending : Array[#Requirement], context : #Given) -> Result[#State, #Failure] {
	arrays.first(pending)
	|> (#None()) { #Ok(state) }
	 & (#Some(next)) {
		rest = arrays.skip(pending, 1)
		seen = #State(..state, asked = arrays.append(state.asked, arrays.of(next)))
		all = arrays.append(seen.asked, rest)
		maps.get(state.chosen, next.name)
		|> (#Some(found)) {
			agrees(next.git, found)
			|> (#True()) { solve(seen, rest, context) }
			 & (#False()) { conflicting(next.name, all) }
		}
		 & (#None()) {
			asked = arrays.append(arrays.of(next), arrays.filter(rest, (other : #Requirement) -> Bool { other.name == next.name }))
			one_source = arrays.all(asked, (other : #Requirement) -> Bool { same_source(other.git, next.git) })
			@if(not(one_source), conflicting(next.name, all), {
				// The locked commit first: where it can be taken, the tags of the repository are not asked for.
				later = () { released(next, asked, context.locked) }
				attempt(kept(next, asked, context.locked), #Some(later), next, seen, rest, context, #None())
			})
		 }
	 }
}

// The failure where what is asked of a package cannot be met together.
conflicting = (name : String, all : Array[#Requirement]) -> Result[#State, #Failure] {
	#Error(#Failure(message = conflict(name, all), blame = arrays.distinct(arrays.append(arrays.of(name), askers(name, all)))))
}

// The packages of the search that ask for a package.
askers = (name : String, requirements : Array[#Requirement]) -> Array[String] {
	arrays.distinct(arrays.flat_map(requirements, (required : #Requirement) -> Array[String] {
		@if(required.name == name && required.from != "", arrays.of(required.from), arrays.of())
	}))
}

// Tries the candidates for a package one after the other, and then those that 'refill' gives.
attempt = (
	found   : Array[#Candidate],
	refill  : Option[() <- (#Repositories, #Fail[#Refused]) -> Array[#Candidate]],
	next    : #Requirement,
	state   : #State,
	rest    : Array[#Requirement],
	context : #Given,
	earlier : Option[#Failure],
) -> Result[#State, #Failure] {
	arrays.first(found)
	|> (#Some(candidate)) {
		outcome = take(candidate, next, state, rest, context)
		outcome
		|> (#Ok(_)) { outcome }
		 & (#Error(failure)) {
			// A failure that this package takes no part in is the same with its other versions.
			arrays.contains(failure.blame, next.name)
			|> (#False()) { outcome }
			 & (#True()) {
				combined = earlier
					|> (#None()) { failure }
					 & (#Some(first)) {
						#Failure(message = first.message, blame = arrays.distinct(arrays.append(first.blame, failure.blame)))
					 }
				attempt(arrays.skip(found, 1), refill, next, state, rest, context, #Some(combined))
			 }
		 }
	}
	 & (#None()) {
		refill
		|> (#Some(more)) { attempt(more(), #None(), next, state, rest, context, earlier) }
		 & (#None()) {
			all = arrays.append(state.asked, rest)
			failure = earlier
				|> (#Some(first)) { first }
				 & (#None()) { #Failure(message = nothing_to_take(next, all), blame = arrays.of()) }
			// With this package out of the question, only the packages that ask for it could change the outcome.
			others = arrays.filter(failure.blame, (name : String) -> Bool { name != next.name })
			#Error(#Failure(message = failure.message, blame = arrays.distinct(arrays.append(others, askers(next.name, all)))))
		 }
	 }
}

// Takes a candidate, and decides what its package asks for.
take = (candidate : #Candidate, next : #Requirement, state : #State, rest : Array[#Requirement], context : #Given) <- (
	source : #Repositories,
	_      : #Fail[#Refused],
) -> Result[#State, #Failure] {
	unusable = (message : String) -> Result[#State, #Failure] { #Error(#Failure(message = message, blame = arrays.of(next.name))) }
	source.package(next.git.url, next.git.directory, candidate.commit)
	|> (#Unusable(message = message)) { unusable(message) }
	 & (package : #Package) {
		package.name == next.name
		|> (#False()) {
			unusable("'" <> next.by <> "' asks for '" <> next.name <> "', and the package at " <> next.git.url <> " is named '" <> package.name <> "'.")
		}
		 & (#True()) {
			chosen = #Chosen(
				name      = next.name,
				url       = next.git.url,
				directory = next.git.directory,
				version   = candidate.version,
				commit    = candidate.commit,
				hash      = package.hash,
			)
			by = next.name <> " " <> version_of(candidate)
			required = arrays.map(package.requirements, (entry : (String, manifests.#Git)) -> #Requirement {
				#Requirement(name = entry.0, git = entry.1, by = by, from = next.name)
			})
			decided = #State(..state, chosen = maps.insert(state.chosen, next.name, chosen))
			solve(decided, arrays.append(rest, overridden(required, context)), context)
		 }
	 }
}

// The requirements after '[overrides]': one that names a git repository takes its place, and one that names a directory
// brings what that asks of repositories. Another one leaves the repositories.
overridden = (requirements : Array[#Requirement], context : #Given) -> Array[#Requirement] {
	arrays.flat_map(requirements, (required : #Requirement) -> Array[#Requirement] {
		arrays.find(context.overrides, (entry : (String, manifests.Source)) -> Bool { entry.0 == required.name })
		|> (#None()) { arrays.of(required) }
		 & (#Some(entry)) {
			entry.1
			|> (git : manifests.#Git) { arrays.of(#Requirement(..required, git = git)) }
			 & (_) {
				arrays.find(context.replaced, (other : (String, Array[#Requirement])) -> Bool { other.0 == required.name })
				|> (#None()) { arrays.of() }
				 & (#Some(other)) {
					arrays.map(other.1, (asked : #Requirement) -> #Requirement { #Requirement(..asked, from = required.from) })
				 }
			 }
		 }
	})
}

// The locked commit of a package, if all that is asked of it takes it, even where its tag has moved or is gone.
kept = (next : #Requirement, asked : Array[#Requirement], locked : Array[locks.#Locked]) -> Array[#Candidate] {
	entry = arrays.find(locked, (entry : locks.#Locked) -> Bool {
		entry.name == next.name && repositories.same_repository(entry.url, next.git.url) && entry.directory == next.git.directory
	})
	entry
	|> (#None()) { arrays.of() }
	 & (#Some(found)) {
		candidate = #Candidate(version = versions.version(found.version), commit = found.commit)
		@if(takes(asked, candidate), arrays.of(candidate), arrays.of())
	 }
}

// The releases of a package that all that is asked of it takes, from the newest, and without the locked commit, which
// was tried before them.
released = (next : #Requirement, asked : Array[#Requirement], locked : Array[locks.#Locked]) <- (
	source : #Repositories,
	_      : #Fail[#Refused],
) -> Array[#Candidate] {
	releases = source.releases(next.git.url, next.git.directory)
	commits = arrays.distinct(arrays.flat_map(asked, (other : #Requirement) { options.to_array(other.git.commit) }))
	candidates = arrays.is_empty(commits)
		|> (#True()) {
			arrays.map(releases, (release : (versions.#Version, String)) -> #Candidate {
				#Candidate(version = #Some(release.0), commit = release.1)
			})
		}
		 & (#False()) {
			arrays.map(commits, (commit : String) -> #Candidate {
				named = arrays.find(releases, (release : (versions.#Version, String)) -> Bool { release.1 == commit })
				#Candidate(version = options.map(named, (release : (versions.#Version, String)) { release.0 }), commit = commit)
			})
		 }
	tried = arrays.map(kept(next, asked, locked), (candidate : #Candidate) -> String { candidate.commit })
	taken = arrays.filter(candidates, (candidate : #Candidate) -> Bool {
		takes(asked, candidate) && not(arrays.contains(tried, candidate.commit))
	})
	arrays.sort_with(taken, (first : #Candidate, second : #Candidate) -> Int { newer(first, second) })
}

// Whether every range and commit that is asked takes a candidate.
takes = (asked : Array[#Requirement], candidate : #Candidate) -> Bool {
	arrays.all(asked, (required : #Requirement) -> Bool {
		{ required.git.commit |> (#Some(commit)) { commit == candidate.commit } & (#None()) { #True() } }
			&& { required.git.range |> (#Some(written)) { in_range(candidate.version, written) } & (#None()) { #True() } }
	})
}

// The order of candidates, newest first. One without a release comes last.
newer = (first : #Candidate, second : #Candidate) -> Int {
	(first.version, second.version)
	|> ((#Some(one), #Some(other))) { versions.order(other, one) }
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

same_source = (first : manifests.#Git, second : manifests.#Git) -> Bool {
	repositories.same_repository(first.url, second.url) && first.directory == second.directory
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
	one_source = arrays.all(all, (other : #Requirement) -> Bool { same_source(other.git, first.git) })
	asks = arrays.distinct(arrays.map(all, (required : #Requirement) -> String {
		asked = @if(one_source, "for " <> asked_of(required.git), "from " <> place(required.git))
		"'" <> required.by <> "' asks " <> asked
	}))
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
