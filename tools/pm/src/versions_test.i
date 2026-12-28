// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/versions,
	std/collections/arrays,
	(not) = std/core,
	std/data/strings,
	options = (#None, #Some) = std/options,
	(#Files) = std/system/files,
	std/testing,
)

(
	ranges_take_what_npm_takes,
	versions_are_in_the_order_of_semantic_versioning,
	a_range_is_raised_to_the_newest_version_and_keeps_its_end,
)

contents = (path : String) <- (disk : #Files) -> String { disk.read(path) }

// The cases that the loader of projects passes as well, read while the tests compile.
cases = @contents("../../tests/ranges.txt")

ranges_take_what_npm_takes = () {
	lines = strings.lines(cases)
	failures = arrays.filter(lines, (line : String) -> Bool {
		line != "" && not(strings.starts_with(line, "#")) && not(passes(strings.split(line, "\t")))
	})
	testing.equal(failures, arrays.of())
}

passes = (fields : Array[String]) -> Bool {
	range = arrays.get(fields, 0) |> options.flat_map((text : String) { versions.range(text) })
	arrays.length(fields) == 2
	|> (#True()) { options.is_none(range) }
	 & (#False()) {
		found = arrays.get(fields, 1) |> options.flat_map((text : String) { versions.version(text) })
		(range, found)
		|> ((#Some(taken), #Some(version))) {
			versions.matches(taken, version) == { arrays.get(fields, 2) == #Some("yes") }
		}
		 & (_) { #False() }
	 }
}

versions_are_in_the_order_of_semantic_versioning = () {
	// The example of the specification of semantic versioning, from the lowest.
	ordered = arrays.of(
		"1.0.0-alpha",
		"1.0.0-alpha.1",
		"1.0.0-alpha.beta",
		"1.0.0-beta",
		"1.0.0-beta.2",
		"1.0.0-beta.11",
		"1.0.0-rc.1",
		"1.0.0",
		"1.0.1",
		"1.2.0",
		"2.0.0",
		"10.0.0",
	)
	parsed = arrays.flat_map(ordered, (text : String) { options.to_array(versions.version(text)) })
	testing.equal(arrays.length(parsed), arrays.length(ordered))
	orders = arrays.map(arrays.zip(parsed, arrays.skip(parsed, 1)), (pair : (versions.#Version, versions.#Version)) -> Int {
		versions.order(pair.0, pair.1)
	})
	testing.equal(arrays.distinct(orders), arrays.of(-1))
	testing.equal(versions.version("1.2.0+build.5") |> options.map((found : versions.#Version) { found.text }), #Some("1.2.0"))
	testing.equal(versions.version("v1.2.0"), #None())
}

a_range_is_raised_to_the_newest_version_and_keeps_its_end = () {
	raised = (written : String, newest : String) -> String {
		versions.version(newest)
		|> (#Some(found)) { versions.raised(written, found) }
		 & (#None()) { "not a version" }
	}
	testing.equal(raised("^1.2.0", "1.5.0"), "^1.5.0")
	testing.equal(raised("~1.2", "1.2.7"), "~1.2.7")
	testing.equal(raised("^0.2.1", "0.2.5"), "^0.2.5")
	testing.equal(raised("~1", "1.5.0"), ">=1.5.0 <2.0.0")
	testing.equal(raised("1.x", "1.5.0"), ">=1.5.0 <2.0.0")
	testing.equal(raised(">=1.2.0", "3.0.0"), ">=3.0.0")
	testing.equal(raised("^1.0.0 <1.5.0", "1.4.0"), ">=1.4.0 <1.5.0")
	testing.equal(raised("<=2.0.0", "2.0.0"), ">=2.0.0 <=2.0.0")
	testing.equal(raised("^1.0.0 || ^2.0.0", "2.1.0"), "^1.0.0 || ^2.0.0")
	testing.equal(raised("1.2.3", "1.2.3"), "1.2.3")
	testing.equal(raised("^13.0.3", "13.0.3"), "^13.0.3")
}
