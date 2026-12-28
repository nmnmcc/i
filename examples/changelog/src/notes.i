// SPDX-License-Identifier: GPL-3.0-or-later

// The notes of a release, from commits whose subjects follow Conventional Commits, such as 'fix: count the days right'.
// Nothing here runs a program or reads a file.

(
	section,
	next_version,
	inserted,
)

// The kinds of commits that release notes have, each with its heading.
headings = arrays.of(("feat", "Added"), ("fix", "Fixed"))

// section returns the section of a release in the changelog. Commits of other kinds than 'feat' and 'fix' are not for
// the readers of release notes.
section = (version : String, subjects : Array[String]) -> String {
	groups = arrays.choose(headings, ((kind, heading)) -> Option[String] {
		matching = entries(subjects, kind)
		@if(arrays.is_empty(matching), #None(), {
			list = strings.concat(arrays.map(matching, (entry) { "- " <> entry <> "\n" }))
			#Some("### " <> heading <> "\n\n" <> list)
		})
	})
	"## " <> version <> "\n\n" <> strings.join(groups, "\n")
}

// entries returns what the commits of one kind say: of the kind "feat", "feat: add x" says "add x".
entries = (subjects : Array[String], kind : String) -> Array[String] {
	arrays.choose(subjects, (subject) -> Option[String] {
		@if(
			strings.starts_with(subject, kind <> ": "),
			#Some(strings.skip(subject, strings.length(kind) + 2)),
			#None(),
		)
	})
}

// next_version returns the version after 'tag', such as "1.1.0" after "v1.0.3": a new feature raises the middle number,
// and anything else the last one. Without a tag, it counts from "0.0.0".
next_version = (tag : Option[String], subjects : Array[String]) -> String {
	(major, minor, patch) = tag |> (#Some(tag)) { version_numbers(tag) } & (#None()) { (0, 0, 0) }
	@if(
		arrays.is_empty(entries(subjects, "feat")),
		show(major) <> "." <> show(minor) <> "." <> show(patch + 1),
		show(major) <> "." <> show(minor + 1) <> ".0",
	)
}

// version_numbers returns the three numbers of a tag such as "v1.2.3", where a number that is missing is 0.
version_numbers = (tag : String) -> (Int, Int, Int) {
	parts = strings.split(strings.replace(tag, "v", ""), ".")
	number = (index : Int) -> Int {
		arrays.get(parts, index) |> options.flat_map(strings.parse_int) |> options.default_value(0)
	}
	(number(0), number(1), number(2))
}

// inserted returns the changelog with 'section' above the older sections, below its title.
inserted = (changelog : String, section : String) -> String {
	title = "# Changelog\n"
	older = @if(
		strings.starts_with(changelog, title),
		strings.skip(changelog, strings.length(title)),
		"\n" <> changelog,
	)
	title <> "\n" <> section <> older
}
