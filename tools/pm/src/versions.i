// SPDX-License-Identifier: GPL-3.0-or-later

// Versions, and ranges of them as npm writes them, such as '^1.2.0' or '>=1.0.0 <1.5.0 || 2.x'. The loader of projects
// reads ranges with the same rules, and 'tests/ranges.txt' holds the cases that both pass.

(
	std/collections/arrays,
	(compare, if) = std/core,
	std/data/regex,
	std/data/strings,
	options = (#None, #Some, Option) = std/options,
)

(
	#Version(..),
	#Range,
	version,
	range,
	matches,
	order,
	raised,
)

// A version such as 1.2.0 or 1.2.0-rc.1, or one of NuGet with a fourth number, such as 1.0.118.5. 'pre' has the parts
// of a pre-release, and 'text' is the version without the metadata of a build, which does not count.
#Version = (major = Int, minor = Int, patch = Int, revision = Option[Int], pre = Array[String], text = String)

#Bound = (version = #Version, inclusive = Bool)

// The versions between two bounds, and the versions whose pre-releases are among them because the range names one.
#Interval = (lower = Option[#Bound], upper = Option[#Bound], prereleases = Array[#Version])

// The union of the intervals that '||' separates.
#Range = (intervals = Array[#Interval])

// The version that a text writes.
version = (text : String) -> Option[#Version] {
	regex.find(text, "^(\\d+)\\.(\\d+)\\.(\\d+)(\\.(\\d+))?(-([0-9A-Za-z.-]+))?(\\+[0-9A-Za-z.-]+)?$")
	|> (#None()) { #None() }
	 & (#Some(found)) {
		(strings.parse_int(group(found, 0)), strings.parse_int(group(found, 1)), strings.parse_int(group(found, 2)))
		|> ((#Some(major), #Some(minor), #Some(patch))) {
			revision = group(found, 4)
			pre = group(found, 6)
			numbers = group(found, 0) <> "." <> group(found, 1) <> "." <> group(found, 2)
			written = @if(revision == "", numbers, numbers <> "." <> revision)
			#Some(#Version(
				major    = major,
				minor    = minor,
				patch    = patch,
				revision = number(revision),
				pre      = @if(pre == "", arrays.of(), strings.split(pre, ".")),
				text     = @if(pre == "", written, written <> "-" <> pre),
			))
		}
		 & (_) { #None() }
	 }
}

group = (found : regex.#Match, index : Int) -> String { options.default_value(arrays.get(found.groups, index), "") }

// -1, 0, or 1, as the first version comes before the second, is it, or comes after it. A release comes after its
// pre-releases, whose parts are compared one by one: numbers as numbers, which come before words.
order = (first : #Version, second : #Version) -> Int {
	first_difference(arrays.of(
		compare(first.major, second.major),
		compare(first.minor, second.minor),
		compare(first.patch, second.patch),
		compare(options.default_value(first.revision, 0), options.default_value(second.revision, 0)),
		compare_pre(first.pre, second.pre),
	))
}

first_difference = (orders : Array[Int]) -> Int {
	arrays.find(orders, (found : Int) -> Bool { found != 0 }) |> (#None()) { 0 } & (#Some(found)) { found }
}

compare_pre = (first : Array[String], second : Array[String]) -> Int {
	(arrays.is_empty(first), arrays.is_empty(second))
	|> ((#True(), #True())) { 0 }
	 & ((#True(), #False())) { 1 }
	 & ((#False(), #True())) { -1 }
	 & (_) {
		parts = arrays.map(arrays.zip(first, second), (pair : (String, String)) -> Int { compare_part(pair.0, pair.1) })
		first_difference(arrays.append(parts, arrays.of(compare(arrays.length(first), arrays.length(second)))))
	 }
}

compare_part = (first : String, second : String) -> Int {
	(number(first), number(second))
	|> ((#Some(x), #Some(y))) { compare(x, y) }
	 & ((#Some(_), #None())) { -1 }
	 & ((#None(), #Some(_))) { 1 }
	 & (_) { compare(first, second) }
}

number = (text : String) -> Option[Int] {
	@if(regex.is_match(text, "^\\d+$"), strings.parse_int(text), #None())
}

// ---- Ranges ----

// The range that a text writes, or nothing if it writes none.
range = (text : String) -> Option[#Range] {
	intervals = arrays.map(strings.split(text, "||"), (set : String) -> Option[#Interval] { interval_of(set) })
	@if(
		arrays.all(intervals, (found : Option[#Interval]) -> Bool { options.is_some(found) }),
		#Some(#Range(intervals = arrays.flat_map(intervals, (found : Option[#Interval]) { options.to_array(found) }))),
		#None(),
	)
}

every = () -> #Interval { #Interval(lower = #None(), upper = #None(), prereleases = arrays.of()) }

// The interval of the comparators of a set, which all must take a version.
interval_of = (set : String) -> Option[#Interval] {
	// An operator can stand apart from its version, as in '>= 1.2.0'.
	joined = regex.replace(strings.trim(set), "(\\^|~|>=|<=|>|<|=)\\s+", "$1")
	tokens = arrays.filter(regex.split(joined, "\\s+"), (token : String) -> Bool { token != "" })
	arrays.fold(tokens, #Some(every()), (found : Option[#Interval], token : String) -> Option[#Interval] {
		found
		|> (#None()) { #None() }
		 & (#Some(so_far)) {
			options.map(comparator(token), (next : #Interval) -> #Interval { both(so_far, next) })
		 }
	})
}

// A version in a comparator, such as '1.2' or '1.x', whose missing parts take every number. 'written' is the version if
// the comparator has all three of them.
#Partial = (major = Option[Int], minor = Option[Int], patch = Option[Int], written = Option[#Version])

comparator = (token : String) -> Option[#Interval] {
	part = "(\\*|x|X|\\d+)"
	pattern = "^(\\^|~|>=|<=|>|<|=)?v?" <> part <> "(\\." <> part <> "(\\." <> part
		<> "(\\.\\d+)?(-[0-9A-Za-z.-]+)?(\\+[0-9A-Za-z.-]+)?)?)?$"
	regex.find(token, pattern)
	|> (#None()) { #None() }
	 & (#Some(found)) {
		operator = group(found, 0)
		major = part_of(group(found, 1))
		minor = @if(options.is_none(major), #None(), part_of(group(found, 3)))
		patch = @if(options.is_none(minor), #None(), part_of(group(found, 5)))
		suffix = group(found, 7) <> group(found, 8)
		// Only a whole version has a pre-release or a build.
		options.is_none(patch) && suffix != ""
		|> (#True()) { #None() }
		 & (#False()) {
			written = @if(options.is_none(patch), #None(), version(regex.replace(token, "^(\\^|~|>=|<=|>|<|=)?v?", "")))
			@if(
				options.is_some(patch) && options.is_none(written),
				#None(),
				#Some(bounds(operator, #Partial(major = major, minor = minor, patch = patch, written = written))),
			)
		 }
	 }
}

// A part of a version, or nothing where the text takes every number.
part_of = (text : String) -> Option[Int] { number(text) }

made = (major : Int, minor : Int, patch : Int) -> #Version {
	#Version(
		major    = major,
		minor    = minor,
		patch    = patch,
		revision = #None(),
		pre      = arrays.of(),
		text     = show(major) <> "." <> show(minor) <> "." <> show(patch),
	)
}

// The lowest version that a partial one takes.
floor = (p : #Partial) -> #Version {
	p.written |> (#Some(found)) { found } & (#None()) {
		made(options.default_value(p.major, 0), options.default_value(p.minor, 0), options.default_value(p.patch, 0))
	}
}

// The first version after those of a partial one, or nothing if it takes every version.
above = (p : #Partial) -> Option[#Version] {
	(p.major, p.minor)
	|> ((#None(), _)) { #None() }
	 & ((#Some(major), #None())) { #Some(made(major + 1, 0, 0)) }
	 & ((#Some(major), #Some(minor))) { #Some(made(major, minor + 1, 0)) }
}

including = (found : #Version) -> Option[#Bound] { #Some(#Bound(version = found, inclusive = #True())) }

excluding = (found : #Version) -> Option[#Bound] { #Some(#Bound(version = found, inclusive = #False())) }

// The interval of one comparator.
bounds = (operator : String, p : #Partial) -> #Interval {
	from = @if(options.is_none(p.major), #None(), including(floor(p)))
	upto = (next : Option[#Version]) -> Option[#Bound] {
		options.flat_map(next, (found : #Version) -> Option[#Bound] { excluding(found) })
	}
	whole = options.is_some(p.patch)
	taken = operator
		|> ("^") { #Interval(..every(), lower = from, upper = upto(after_caret(p))) }
		 & ("~") { #Interval(..every(), lower = from, upper = upto(after_tilde(p))) }
		 & (">=") { #Interval(..every(), lower = from) }
		 & (">") {
			@if(
				whole,
				#Interval(..every(), lower = excluding(floor(p))),
				above(p)
				|> (#Some(next)) { #Interval(..every(), lower = including(next)) }
				 // '>*' takes nothing: no version is after every version.
				 & (#None()) { #Interval(..every(), lower = excluding(floor(p)), upper = excluding(floor(p))) },
			)
		 }
		 & ("<") { #Interval(..every(), upper = excluding(floor(p))) }
		 & ("<=") { #Interval(..every(), upper = @if(whole, including(floor(p)), upto(above(p)))) }
		 & (_) { #Interval(..every(), lower = from, upper = @if(whole, including(floor(p)), upto(above(p)))) }
	p.written
	|> (#Some(found)) {
		@if(arrays.is_empty(found.pre), taken, #Interval(..taken, prereleases = arrays.of(found)))
	}
	 & (#None()) { taken }
}

// '^' takes the versions that are compatible: of the same major version, or for 0.x of the same minor version, and for
// 0.0.x of the same patch version.
after_caret = (p : #Partial) -> Option[#Version] {
	options.map(p.major, (major : Int) -> #Version {
		(p.minor, p.patch)
		|> (_) {
			@if(
				major > 0,
				made(major + 1, 0, 0),
				p.minor |> (#None()) { made(1, 0, 0) } & (#Some(minor)) {
					@if(
						minor > 0,
						made(0, minor + 1, 0),
						p.patch |> (#None()) { made(0, 1, 0) } & (#Some(patch)) { made(0, 0, patch + 1) },
					)
				},
			)
		}
	})
}

// '~' takes the later patches, and without a minor version the later minor versions.
after_tilde = (p : #Partial) -> Option[#Version] {
	(p.major, p.minor)
	|> ((#None(), _)) { #None() }
	 & ((#Some(major), #None())) { #Some(made(major + 1, 0, 0)) }
	 & ((#Some(major), #Some(minor))) { #Some(made(major, minor + 1, 0)) }
}

// What both intervals take.
both = (first : #Interval, second : #Interval) -> #Interval {
	#Interval(
		lower       = tighter(first.lower, second.lower, 1),
		upper       = tighter(first.upper, second.upper, -1),
		prereleases = arrays.append(first.prereleases, second.prereleases),
	)
}

// The higher of two lower bounds, or with 'sign' -1 the lower of two upper bounds.
tighter = (first : Option[#Bound], second : Option[#Bound], sign : Int) -> Option[#Bound] {
	(first, second)
	|> ((#None(), _)) { second }
	 & ((_, #None())) { first }
	 & ((#Some(one), #Some(other))) {
		found = sign * order(one.version, other.version)
		@if(found > 0, first, @if(
			found < 0,
			second,
			#Some(#Bound(version = one.version, inclusive = one.inclusive && other.inclusive)),
		))
	 }
}

// Whether a range takes a version. A pre-release is taken only if the range names a pre-release of the same version.
matches = (range : #Range, version : #Version) -> Bool {
	arrays.exists(range.intervals, (interval : #Interval) -> Bool {
		after = interval.lower |> (#None()) { #True() } & (#Some(bound)) {
			difference = order(version, bound.version)
			difference > 0 || bound.inclusive && difference == 0
		}
		before = interval.upper |> (#None()) { #True() } & (#Some(bound)) {
			difference = order(version, bound.version)
			difference < 0 || bound.inclusive && difference == 0
		}
		named = arrays.is_empty(version.pre) || arrays.exists(interval.prereleases, (other : #Version) -> Bool {
			other.major == version.major && other.minor == version.minor && other.patch == version.patch
		})
		after && before && named
	})
}

// The range that starts at 'newest', which 'written' takes, and takes nothing newer than 'written' does. NuGet takes the
// oldest version of a range, so this is how a manifest asks it for 'newest'. A range that already starts there, and one
// with '||', stays as it is.
raised = (written : String, newest : #Version) -> String {
	given = options.map(range(written), (found : #Range) { found.intervals })
	given
	|> (#Some(intervals)) {
		@if(arrays.length(intervals) == 1, starting_at(written, arrays.at(intervals, 0), newest), written)
	}
	 & (#None()) { written }
}

starting_at = (written : String, interval : #Interval, newest : #Version) -> String {
	there = interval.lower
		|> (#Some(bound)) { bound.inclusive && order(bound.version, newest) == 0 }
		 & (#None()) { #False() }
	@if(there, written, {
		// '^1.2.0' becomes '^1.5.0', where that ends where the range ends.
		trimmed = strings.trim(written)
		operator = @if(strings.starts_with(trimmed, "^"), "^", @if(strings.starts_with(trimmed, "~"), "~", ""))
		short = operator <> newest.text
		kept = operator != "" && same_end(range(short), interval.upper)
		@if(
			kept,
			short,
			interval.upper
			|> (#None()) { ">=" <> newest.text }
			 & (#Some(bound)) { ">=" <> newest.text <> @if(bound.inclusive, " <=", " <") <> bound.version.text },
		)
	})
}

same_end = (other : Option[#Range], end : Option[#Bound]) -> Bool {
	options.map(other, (found : #Range) { arrays.at(found.intervals, 0).upper })
	|> (#Some(upper)) {
		(upper, end)
		|> ((#None(), #None())) { #True() }
		 & ((#Some(a), #Some(b))) { a.inclusive == b.inclusive && order(a.version, b.version) == 0 }
		 & (_) { #False() }
	}
	 & (#None()) { #False() }
}
