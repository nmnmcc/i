// SPDX-License-Identifier: GPL-3.0-or-later

// The notes of a release, from commits whose subjects follow Conventional Commits, such as 'fix: count the days right'.
// Nothing here runs a program or reads a file.

(
	std/collections/arrays,
	std/data/strings,
	options = (#None, #Some, Option) = std/options,
)

(
	section,
	next_version,
	inserted,
)

headings = arrays.of(("feat", "Added"), ("fix", "Fixed"))

// The section of a release in the changelog. Commits of other kinds are not for the readers of release notes.
section = (version : String, subjects : Array[String]) -> String {
	groups = arrays.choose(headings, ((kind, heading)) -> Option[String] {
		found = of_kind(subjects, kind)
		arrays.is_empty(found) |> (#True()) { #None() } & (#False()) {
			entries = strings.concat(arrays.map(found, (what : String) { "- " <> what <> "\n" }))
			#Some("### " <> heading <> "\n\n" <> entries)
		}
	})
	"## " <> version <> "\n\n" <> strings.join(groups, "\n")
}

// What the commits of one kind say: of the kind "feat", 'feat: add x' says "add x".
of_kind = (subjects : Array[String], kind : String) -> Array[String] {
	arrays.choose(subjects, (subject : String) -> Option[String] {
		strings.starts_with(subject, kind <> ": ")
		|> (#True()) { #Some(strings.skip(subject, strings.length(kind) + 2)) }
		 & (#False()) { #None() }
	})
}

// The version after 'tag', such as "v1.0.3": a new feature raises the middle number, and anything else the last one.
next_version = (tag : Option[String], subjects : Array[String]) -> String {
	(major, minor, patch) = tag
		|> (#Some(tag)) { numbers(tag) }
		 & (#None()) { (0, 0, 0) }
	arrays.is_empty(of_kind(subjects, "feat"))
	|> (#True()) { show(major) <> "." <> show(minor) <> "." <> show(patch + 1) }
	 & (#False()) { show(major) <> "." <> show(minor + 1) <> ".0" }
}

numbers = (tag : String) -> (Int, Int, Int) {
	parts = strings.split(strings.replace(tag, "v", ""), ".")
	number = (at : Int) -> Int { arrays.get(parts, at) |> options.flat_map(strings.parse_int) |> options.default_value(0) }
	(number(0), number(1), number(2))
}

// The changelog with a section above the older ones, below the title.
inserted = (changelog : String, section : String) -> String {
	title = "# Changelog\n"
	older = strings.starts_with(changelog, title)
		|> (#True()) { strings.skip(changelog, strings.length(title)) }
		 & (#False()) { "\n" <> changelog }
	title <> "\n" <> section <> older
}
