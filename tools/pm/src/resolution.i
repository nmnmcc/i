// SPDX-License-Identifier: GPL-3.0-or-later

// Which version of each package of git repositories a build takes: of those that are in every range that the build asks
// of it, the one that the lock records, or else the newest. As i has one package of each name, a version that conflicts
// with what was chosen before makes the search go back. It goes back to the last decision that took part in the
// conflict, and not through every one after it (conflict-directed backjumping).

(
	pm/locks,
	pm/manifests,
	(#Refused) = pm/refusals,
	(#InvalidPackage, #Package, #Repositories) = pm/repositories,
	pm/versions,
)

(
	#Requirement(..),
	#Selection(..),
	resolve,
)

// A #Requirement is what a package asks of a repository. 'by' names the package in a message, such as "app" or
// "colors 1.2.0", and 'from' is the package of the search that asked, or nothing for the program and the directories
// that it reaches by path.
#Requirement = (name = String, git = manifests.#Git, by = String, from = Option[String])

// A #Selection is a package that the build takes. 'version' is that of the release at the commit, if there is one.
#Selection = (name = String, url = String, directory = String, version = Option[versions.#Version], commit = String, hash = String)

// A commit that a package can be taken at, with the version of its release, if it is one.
#Candidate = (version = Option[versions.#Version], commit = String)

// What a search has decided, and what it has seen asked, which a dead end names.
#Search = (chosen = #Map[String, #Selection], asked = Array[#Requirement])

// Why a search failed, and the packages whose other versions could make it succeed.
#DeadEnd = (message = String, blame = Array[String])

// What a search needs besides its state.
#Context = (
	locked    = Array[locks.#Entry],
	overrides = #Map[String, manifests.Source],
	replaced  = #Map[String, Array[#Requirement]],
)

// resolve returns the packages that the build takes for what the program asks, in the order of their names. 'locked'
// are the packages of the lock, whose versions stay where they can; 'overrides' take the place of what packages ask,
// and 'replaced' is what the overrides that are directories ask of repositories themselves. It raises '#Refused' where
// no version of a package is what all that ask for it take, and where a repository cannot give what is asked.
resolve = (
	requirements : Array[#Requirement],
	locked       : Array[locks.#Entry],
	overrides    : Array[(String, manifests.Source)],
	replaced     : Array[(String, Array[#Requirement])] = arrays.of(),
) <- (_ : #Repositories, _ : #Fail[#Refused]) -> Array[#Selection] {
	context = #Context(locked = locked, overrides = maps.from_array(overrides), replaced = maps.from_array(replaced))
	solve(#Search(chosen = maps.empty(), asked = arrays.of()), requirements, context)
	|> (#Ok(search)) { arrays.sort_by(maps.values(search.chosen), (chosen) { chosen.name }) }
	 & (#Error(dead_end)) { refusals.refuse(dead_end.message) }
}

// Decides the packages of the requirements that are pending, or says why it cannot.
solve = (search : #Search, pending : Array[#Requirement], context : #Context) -> Result[#Search, #DeadEnd] {
	arrays.first(pending)
	|> (#None()) { #Ok(search) }
	 & (#Some(next)) {
		rest = arrays.skip(pending, 1)
		seen = #Search(..search, asked = arrays.append(search.asked, arrays.of(next)))
		all = arrays.append(seen.asked, rest)
		maps.get(search.chosen, next.name)
		|> (#Some(chosen)) {
			@if(agrees(next.git, chosen), solve(seen, rest, context), give_up(next.name, all))
		}
		 & (#None()) {
			asked = arrays.append(arrays.of(next), arrays.filter(rest, (other) { other.name == next.name }))
			one_source = arrays.all(asked, (other) { is_same_source(other.git, next.git) })
			@if(one_source, {
				// The locked commit first: where it can be taken, the tags of the repository are not asked for.
				later = () { released_candidates(next, asked, context.locked) }
				attempt(locked_candidates(next, asked, context.locked), next, seen, rest, context, refill = #Some(later))
			}, give_up(next.name, all))
		 }
	 }
}

// The dead end where what is asked of a package cannot be met together.
give_up = (name : String, all : Array[#Requirement]) -> Result[#Search, #DeadEnd] {
	#Error(#DeadEnd(message = conflict(name, all), blame = arrays.distinct(arrays.append(arrays.of(name), askers(name, all)))))
}

// The packages of the search that ask for a package.
askers = (name : String, requirements : Array[#Requirement]) -> Array[String] {
	arrays.distinct(arrays.choose(requirements, (required) { @if(required.name == name, required.from, #None()) }))
}

// Tries the candidates for a package one after the other, and then those that 'refill' gives.
attempt = (
	candidates : Array[#Candidate],
	next       : #Requirement,
	search     : #Search,
	rest       : Array[#Requirement],
	context    : #Context,
	refill     : Option[() <- (#Repositories, #Fail[#Refused]) -> Array[#Candidate]] = #None(),
	earlier    : Option[#DeadEnd] = #None(),
) -> Result[#Search, #DeadEnd] {
	arrays.first(candidates)
	|> (#Some(candidate)) {
		outcome = take(candidate, next, search, rest, context)
		outcome
		|> (#Ok(_)) { outcome }
		 & (#Error(dead_end)) {
			// A failure that this package takes no part in is the same with its other versions.
			@if(arrays.contains(dead_end.blame, next.name), {
				combined = earlier
					|> (#None()) { dead_end }
					 & (#Some(first)) {
						#DeadEnd(message = first.message, blame = arrays.distinct(arrays.append(first.blame, dead_end.blame)))
					 }
				remaining = arrays.skip(candidates, 1)
				attempt(remaining, next, search, rest, context, refill = refill, earlier = #Some(combined))
			}, outcome)
		 }
	}
	 & (#None()) {
		refill
		|> (#Some(more)) { attempt(more(), next, search, rest, context, earlier = earlier) }
		 & (#None()) {
			all = arrays.append(search.asked, rest)
			dead_end = options.default_with(earlier, () { #DeadEnd(message = nothing_to_take(next, all), blame = arrays.of()) })
			// With this package out of the question, only the packages that ask for it could change the outcome.
			others = arrays.filter(dead_end.blame, (name) { name != next.name })
			blame = arrays.distinct(arrays.append(others, askers(next.name, all)))
			#Error(#DeadEnd(message = dead_end.message, blame = blame))
		 }
	 }
}

// Takes a candidate, and decides what its package asks for.
take = (candidate : #Candidate, next : #Requirement, search : #Search, rest : Array[#Requirement], context : #Context) <- (
	repositories : #Repositories,
	_            : #Fail[#Refused],
) -> Result[#Search, #DeadEnd] {
	unusable = (message : String) -> Result[#Search, #DeadEnd] {
		#Error(#DeadEnd(message = message, blame = arrays.of(next.name)))
	}
	repositories.package(next.git.url, next.git.directory, candidate.commit)
	|> (#InvalidPackage(message = message)) { unusable(message) }
	 & (package : #Package) {
		@if(package.name == next.name, {
			chosen = #Selection(
				name      = next.name,
				url       = next.git.url,
				directory = next.git.directory,
				version   = candidate.version,
				commit    = candidate.commit,
				hash      = package.hash,
			)
			by = next.name <> " " <> version_of(candidate)
			required = arrays.map(package.requirements, ((name, git)) {
				#Requirement(name = name, git = git, by = by, from = #Some(next.name))
			})
			decided = #Search(..search, chosen = maps.insert(search.chosen, next.name, chosen))
			solve(decided, arrays.append(rest, overridden(required, context)), context)
		}, unusable(
			"'" <> next.by <> "' asks for '" <> next.name <> "', and the package at '" <> next.git.url <> "' is named '"
				<> package.name <> "'.",
		))
	 }
}

// The requirements after '[overrides]': one that names a git repository takes its place, and one that names a directory
// brings what that asks of repositories. Another one leaves the repositories.
overridden = (requirements : Array[#Requirement], context : #Context) -> Array[#Requirement] {
	arrays.flat_map(requirements, (required) {
		maps.get(context.overrides, required.name)
		|> (#None()) { arrays.of(required) }
		 & (#Some(git : manifests.#Git)) { arrays.of(#Requirement(..required, git = git)) }
		 & (#Some(_ : manifests.#Directory | manifests.#Toolchain | manifests.#NuGet | manifests.#Assembly)) {
			maps.get_or(context.replaced, required.name, arrays.of())
			|> arrays.map((asked) { #Requirement(..asked, from = required.from) })
		 }
	})
}

// The candidate that the lock records for a package, if all that is asked of it takes it, even where its tag has moved
// or is gone.
locked_candidates = (next : #Requirement, asked : Array[#Requirement], locked : Array[locks.#Entry]) -> Array[#Candidate] {
	arrays.find(locked, (entry) {
		entry.name == next.name
			&& repositories.is_same_repository(entry.url, next.git.url)
			&& entry.directory == next.git.directory
	})
	|> options.map((entry) { #Candidate(version = options.flat_map(entry.version, versions.parse), commit = entry.commit) })
	|> options.filter((candidate) { takes(asked, candidate) })
	|> options.to_array
}

// The releases of a package that all that is asked of it takes, from the newest, and without the locked commit, which
// was tried before them.
released_candidates = (next : #Requirement, asked : Array[#Requirement], locked : Array[locks.#Entry]) <- (
	repositories : #Repositories,
	_            : #Fail[#Refused],
) -> Array[#Candidate] {
	releases = repositories.releases(next.git.url, next.git.directory)
	commits = arrays.distinct(arrays.choose(asked, (other) { commit_of(other.git) }))
	candidates = @if(
		arrays.is_empty(commits),
		arrays.map(releases, ((version, commit)) { #Candidate(version = #Some(version), commit = commit) }),
		arrays.map(commits, (commit) {
			release = arrays.find(releases, ((_, other)) { other == commit })
			#Candidate(version = options.map(release, ((version, _)) { version }), commit = commit)
		}),
	)
	tried = arrays.map(locked_candidates(next, asked, locked), (candidate) { candidate.commit })
	taken = arrays.filter(candidates, (candidate) { takes(asked, candidate) && not(arrays.contains(tried, candidate.commit)) })
	arrays.sort_with(taken, newest_first)
}

// The commit that is asked for, if what is asked is a commit.
commit_of = (git : manifests.#Git) -> Option[String] {
	git.constraint
	|> (manifests.#Commit(hash)) { #Some(hash) }
	 & (manifests.#Range(..)) { #None() }
}

// Whether every range and commit that is asked takes a candidate.
takes = (asked : Array[#Requirement], candidate : #Candidate) -> Bool {
	arrays.all(asked, (required) { accepts(required.git, candidate.version, candidate.commit) })
}

// Whether what is asked of a repository takes a commit and the version of its release.
accepts = (git : manifests.#Git, version : Option[versions.#Version], commit : String) -> Bool {
	git.constraint
	|> (manifests.#Commit(hash)) { hash == commit }
	 & (manifests.#Range(text)) { is_in_range(version, text) }
}

// The order of candidates, newest first. One without a release comes last.
newest_first = (first : #Candidate, second : #Candidate) -> Int {
	(first.version, second.version)
	|> ((#Some(one), #Some(other))) { versions.order(other, one) }
	 & ((#Some(_), #None())) { -1 }
	 & ((#None(), #Some(_))) { 1 }
	 & (_) { 0 }
}

is_in_range = (version : Option[versions.#Version], written : String) -> Bool {
	(versions.parse_range(written), version)
	|> ((#Some(range), #Some(version))) { versions.matches(range, version) }
	 & (_) { #False() }
}

agrees = (git : manifests.#Git, chosen : #Selection) -> Bool {
	repositories.is_same_repository(git.url, chosen.url) && git.directory == chosen.directory
		&& accepts(git, chosen.version, chosen.commit)
}

is_same_source = (first : manifests.#Git, second : manifests.#Git) -> Bool {
	repositories.is_same_repository(first.url, second.url) && first.directory == second.directory
}

// Why there is no candidate for a package.
nothing_to_take = (next : #Requirement, requirements : Array[#Requirement]) <- (repositories : #Repositories) -> String {
	releases = repositories.releases(next.git.url, next.git.directory)
	@if(
		arrays.is_empty(releases) && options.is_none(commit_of(next.git)),
		"'" <> next.name <> "' has no release at " <> place(next.git) <> ". Ask for a commit, or tag a release such as 'v1.0.0'.",
		conflict(next.name, requirements),
	)
}

// Why there is no version of a package, from all that asks for it.
conflict = (name : String, requirements : Array[#Requirement]) -> String {
	all = arrays.distinct(arrays.filter(requirements, (required) { required.name == name }))
	first = arrays.first(all)
		|> (#Some(required)) { required }
		 & (#None()) { panic("resolution.conflict: nothing asks for '" <> name <> "'.") }
	one_source = arrays.all(all, (other) { is_same_source(other.git, first.git) })
	asks = arrays.distinct(arrays.map(all, (required) {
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
	git.constraint
	|> (manifests.#Commit(hash)) { "commit '" <> strings.take(hash, 12) <> "'" }
	 & (manifests.#Range(text)) { "'" <> text <> "'" }
}

// A repository, and the directory in it, as a message names them.
place = (git : manifests.#Git) -> String {
	url = "'" <> git.url <> "'"
	@if(git.directory == "", url, url <> " ('" <> git.directory <> "')")
}

version_of = (candidate : #Candidate) -> String {
	candidate.version
	|> (#Some(version)) { version.text }
	 & (#None()) { "commit " <> strings.take(candidate.commit, 12) }
}
