// SPDX-License-Identifier: GPL-3.0-or-later

// The notes of a release.

(
	changelog/notes,
)

(
	a_section_groups_what_readers_need,
	a_section_without_features_or_fixes_has_only_its_heading,
	the_next_version_follows_from_the_commits,
	a_section_goes_above_the_older_ones,
)

subjects = arrays.of("feat: lend books", "docs: explain the fines", "fix: count the days right")

a_section_groups_what_readers_need = () {
	expected = "## 1.1.0\n\n### Added\n\n- lend books\n\n### Fixed\n\n- count the days right\n"
	testing.equal(notes.section("1.1.0", subjects), expected)
}

a_section_without_features_or_fixes_has_only_its_heading = () {
	testing.equal(notes.section("1.0.1", arrays.of("docs: explain the fines")), "## 1.0.1\n\n")
}

the_next_version_follows_from_the_commits = () {
	testing.equal(notes.next_version(#Some("v1.0.3"), subjects), "1.1.0")
	testing.equal(notes.next_version(#Some("v1.0.3"), arrays.of("fix: count the days right")), "1.0.4")
	testing.equal(notes.next_version(#None(), subjects), "0.1.0")
}

a_section_goes_above_the_older_ones = () {
	testing.equal(
		notes.inserted("# Changelog\n\n## 1.0.0\n\n- the first\n", "## 1.1.0\n"),
		"# Changelog\n\n## 1.1.0\n\n## 1.0.0\n\n- the first\n",
	)
	testing.equal(notes.inserted("# Changelog\n", "## 1.0.0\n"), "# Changelog\n\n## 1.0.0\n")
}
