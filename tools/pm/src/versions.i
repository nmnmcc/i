// SPDX-License-Identifier: GPL-3.0-or-later

// Versions, and ranges of them as npm writes them, such as '^1.2.0' or '>=1.0.0 <1.5.0 || 2.x'. The loader of projects
// reads ranges with the same rules, and 'tests/ranges.txt' holds the cases that both pass.

(
	#Version(..),
	#Range,
	parse,
	order,
	parse_range,
	matches,
	raised,
)

// ---- Versions ----

// A #Version is a version such as 1.2.0 or 1.2.0-rc.1, or one of NuGet with a fourth number, such as 1.0.118.5. 'pre'
// has the parts of a pre-release, and 'text' is the version without the metadata of a build, which does not count.
#Version = (major = Int, minor = Int, patch = Int, revision = Option[Int], pre = Array[String], text = String)

// parse returns the version that a text writes, if it writes one.
parse = (text : String) -> Option[#Version] {
	regex.find(text, "^(\\d+)\\.(\\d+)\\.(\\d+)(\\.(\\d+))?(-([0-9A-Za-z.-]+))?(\\+[0-9A-Za-z.-]+)?$")
	|> (#None()) { #None() }
	 & (#Some(match)) {
		(strings.parse_int(group(match, 0)), strings.parse_int(group(match, 1)), strings.parse_int(group(match, 2)))
		|> ((#Some(major), #Some(minor), #Some(patch))) {
			revision = group(match, 4)
			pre = group(match, 6)
			numbers = group(match, 0) <> "." <> group(match, 1) <> "." <> group(match, 2)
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

group = (match : regex.#Match, index : Int) -> String { options.default_value(arrays.get(match.groups, index), "") }

// order returns -1, 0, or 1, as 'first' comes before 'second', is it, or comes after it. A release comes after its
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
	arrays.find(orders, (difference) { difference != 0 }) |> options.default_value(0)
}

compare_pre = (first : Array[String], second : Array[String]) -> Int {
	(arrays.is_empty(first), arrays.is_empty(second))
	|> ((#True(), #True())) { 0 }
	 & ((#True(), #False())) { 1 }
	 & ((#False(), #True())) { -1 }
	 & (_) {
		parts = arrays.map(arrays.zip(first, second), ((one, other)) { compare_part(one, other) })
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

// The number that a text writes in digits, or nothing where it does not, as for a part such as 'x' that takes every
// number.
number = (text : String) -> Option[Int] {
	@if(regex.is_match(text, "^\\d+$"), strings.parse_int(text), #None())
}

// ---- Ranges ----

#Bound = (version = #Version, inclusive = Bool)

// The versions between two bounds, and the versions whose pre-releases are among them because the range names one.
#Interval = (lower = Option[#Bound], upper = Option[#Bound], prereleases = Array[#Version])

// A #Range is the versions that a text asks for: the union of the intervals that '||' separates.
#Range = (text = String, intervals = Array[#Interval])

// The keys of a range are the module's own, so 'show' writes the call that makes it.
to_source = (range : #Range) -> String { "options.or_panic(versions.parse_range(" <> show(range.text) <> "))" }

// parse_range returns the range that a text writes, if it writes one.
parse_range = (text : String) -> Option[#Range] {
	intervals = arrays.map(strings.split(text, "||"), interval_of)
	@if(
		arrays.all(intervals, options.is_some),
		#Some(#Range(text = text, intervals = arrays.flat_map(intervals, options.to_array))),
		#None(),
	)
}

// The interval that takes every version.
unbounded = #Interval(lower = #None(), upper = #None(), prereleases = arrays.of())

// The interval of the comparators of a set, which all must take a version.
interval_of = (set : String) -> Option[#Interval] {
	// An operator can stand apart from its version, as in '>= 1.2.0'.
	joined = regex.replace(strings.trim(set), "(\\^|~|>=|<=|>|<|=)\\s+", "$1")
	tokens = arrays.filter(regex.split(joined, "\\s+"), (token) { token != "" })
	arrays.fold(tokens, #Some(unbounded), (interval : Option[#Interval], token) {
		interval
		|> (#None()) { #None() }
		 & (#Some(so_far)) { options.map(comparator(token), (next) { intersection(so_far, next) }) }
	})
}

// A version in a comparator, such as '1.2' or '1.x', whose missing parts take every number. 'written' is the version if
// the comparator has all three of them.
#PartialVersion = (major = Option[Int], minor = Option[Int], patch = Option[Int], written = Option[#Version])

comparator = (token : String) -> Option[#Interval] {
	part = "(\\*|x|X|\\d+)"
	pattern = "^(\\^|~|>=|<=|>|<|=)?v?" <> part <> "(\\." <> part <> "(\\." <> part
		<> "(\\.\\d+)?(-[0-9A-Za-z.-]+)?(\\+[0-9A-Za-z.-]+)?)?)?$"
	regex.find(token, pattern)
	|> (#None()) { #None() }
	 & (#Some(match)) {
		operator = group(match, 0)
		major = number(group(match, 1))
		minor = @if(options.is_none(major), #None(), number(group(match, 3)))
		patch = @if(options.is_none(minor), #None(), number(group(match, 5)))
		suffix = group(match, 7) <> group(match, 8)
		// Only a whole version has a pre-release or a build.
		@if(options.is_none(patch) && suffix != "", #None(), {
			written = @if(options.is_none(patch), #None(), parse(regex.replace(token, "^(\\^|~|>=|<=|>|<|=)?v?", "")))
			@if(
				options.is_some(patch) && options.is_none(written),
				#None(),
				#Some(bounds(operator, #PartialVersion(major = major, minor = minor, patch = patch, written = written))),
			)
		})
	 }
}

// The release with these numbers.
release = (major : Int, minor : Int, patch : Int) -> #Version {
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
floor = (partial : #PartialVersion) -> #Version {
	options.default_with(partial.written, () {
		release(
			options.default_value(partial.major, 0),
			options.default_value(partial.minor, 0),
			options.default_value(partial.patch, 0),
		)
	})
}

// The first version after those that the major and minor numbers of a partial one take, or nothing if it takes every
// version. '~' stops there too: it takes the later patches, and without a minor number the later minor versions.
above = (partial : #PartialVersion) -> Option[#Version] {
	(partial.major, partial.minor)
	|> ((#None(), _)) { #None() }
	 & ((#Some(major), #None())) { #Some(release(major + 1, 0, 0)) }
	 & ((#Some(major), #Some(minor))) { #Some(release(major, minor + 1, 0)) }
}

inclusive = (end : #Version) -> Option[#Bound] { #Some(#Bound(version = end, inclusive = #True())) }

exclusive = (end : #Version) -> Option[#Bound] { #Some(#Bound(version = end, inclusive = #False())) }

// The interval of one comparator.
bounds = (operator : String, partial : #PartialVersion) -> #Interval {
	from = @if(options.is_none(partial.major), #None(), inclusive(floor(partial)))
	upto = (next : Option[#Version]) { options.flat_map(next, exclusive) }
	whole = options.is_some(partial.patch)
	taken = operator
		|> ("^") { #Interval(..unbounded, lower = from, upper = upto(after_caret(partial))) }
		 & ("~") { #Interval(..unbounded, lower = from, upper = upto(above(partial))) }
		 & (">=") { #Interval(..unbounded, lower = from) }
		 & (">") {
			@if(
				whole,
				#Interval(..unbounded, lower = exclusive(floor(partial))),
				above(partial)
				|> (#Some(next)) { #Interval(..unbounded, lower = inclusive(next)) }
				 // '>*' takes nothing: no version is after every version.
				 & (#None()) { #Interval(..unbounded, lower = exclusive(floor(partial)), upper = exclusive(floor(partial))) },
			)
		 }
		 & ("<") { #Interval(..unbounded, upper = exclusive(floor(partial))) }
		 & ("<=") { #Interval(..unbounded, upper = @if(whole, inclusive(floor(partial)), upto(above(partial)))) }
		 & (_) { #Interval(..unbounded, lower = from, upper = @if(whole, inclusive(floor(partial)), upto(above(partial)))) }
	partial.written
	|> (#Some(written)) {
		@if(arrays.is_empty(written.pre), taken, #Interval(..taken, prereleases = arrays.of(written)))
	}
	 & (#None()) { taken }
}

// '^' takes the versions that are compatible: of the same major version, or for 0.x of the same minor version, and for
// 0.0.x of the same patch version.
after_caret = (partial : #PartialVersion) -> Option[#Version] {
	(partial.major, partial.minor, partial.patch)
	|> ((#None(), _, _)) { #None() }
	 & ((#Some(major), _, _) ? major > 0) { #Some(release(major + 1, 0, 0)) }
	 & ((_, #None(), _)) { #Some(release(1, 0, 0)) }
	 & ((_, #Some(minor), _) ? minor > 0) { #Some(release(0, minor + 1, 0)) }
	 & ((_, _, #None())) { #Some(release(0, 1, 0)) }
	 & ((_, _, #Some(patch))) { #Some(release(0, 0, patch + 1)) }
}

// What both intervals take.
intersection = (first : #Interval, second : #Interval) -> #Interval {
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
		difference = sign * order(one.version, other.version)
		@if(difference > 0, first, @if(
			difference < 0,
			second,
			#Some(#Bound(version = one.version, inclusive = one.inclusive && other.inclusive)),
		))
	 }
}

// matches reports whether the range takes the version. It takes a pre-release only if it names a pre-release of the
// same version.
matches = (range : #Range, version : #Version) -> Bool {
	arrays.exists(range.intervals, (interval) {
		after = interval.lower |> (#None()) { #True() } & (#Some(bound)) {
			difference = order(version, bound.version)
			difference > 0 || bound.inclusive && difference == 0
		}
		before = interval.upper |> (#None()) { #True() } & (#Some(bound)) {
			difference = order(version, bound.version)
			difference < 0 || bound.inclusive && difference == 0
		}
		named = arrays.is_empty(version.pre) || arrays.exists(interval.prereleases, (other) {
			other.major == version.major && other.minor == version.minor && other.patch == version.patch
		})
		after && before && named
	})
}

// raised returns the range that starts at 'newest', which 'written' takes, and takes nothing newer than 'written' does.
// NuGet takes the oldest version of a range, so this is how a manifest asks it for 'newest'. A range that already
// starts there, one with '||', and a text that is not a range stay as they are.
raised = (written : String, newest : #Version) -> String {
	parse_range(written)
	|> (#Some(range) ? arrays.length(range.intervals) == 1) { starting_at(written, arrays.at(range.intervals, 0), newest) }
	 & (_) { written }
}

starting_at = (written : String, interval : #Interval, newest : #Version) -> String {
	starts_there = interval.lower
		|> (#Some(bound)) { bound.inclusive && order(bound.version, newest) == 0 }
		 & (#None()) { #False() }
	@if(starts_there, written, {
		// '^1.2.0' becomes '^1.5.0', where that ends where the range ends.
		trimmed = strings.trim(written)
		operator = @if(strings.starts_with(trimmed, "^"), "^", @if(strings.starts_with(trimmed, "~"), "~", ""))
		short = operator <> newest.text
		@if(
			operator != "" && ends_at(parse_range(short), interval.upper),
			short,
			interval.upper
			|> (#None()) { ">=" <> newest.text }
			 & (#Some(bound)) { ">=" <> newest.text <> @if(bound.inclusive, " <=", " <") <> bound.version.text },
		)
	})
}

// Whether there is a range, and its first interval ends at 'end'.
ends_at = (range : Option[#Range], end : Option[#Bound]) -> Bool {
	options.map(range, (found) { arrays.at(found.intervals, 0).upper })
	|> (#Some(upper)) {
		(upper, end)
		|> ((#None(), #None())) { #True() }
		 & ((#Some(one), #Some(other))) { one.inclusive == other.inclusive && order(one.version, other.version) == 0 }
		 & (_) { #False() }
	}
	 & (#None()) { #False() }
}
