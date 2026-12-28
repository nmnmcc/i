// SPDX-License-Identifier: GPL-3.0-or-later

// The files of a package of a repository: whether every system can hold them, and their hash.

(
	portability_problem,
	hash_of,
)

// portability_problem returns what keeps a package of these files from being unpacked on every system, if anything
// does: names that Windows cannot hold, and paths that differ only in case, which macOS and Windows take for one.
portability_problem = (paths : Array[String]) -> Option[String] {
	arrays.find(paths, (path) { arrays.exists(strings.split(path, "/"), (segment) { not(is_portable_name(segment)) }) })
	|> (#Some(path)) { #Some("'" <> path <> "' is a name that some systems cannot hold.") }
	 & (#None()) { case_collision(paths) }
}

// The first paths of files, or of directories above them, that differ only in case, as a sentence.
case_collision = (listed : Array[String]) -> Option[String] {
	// Every directory and file.
	every = arrays.distinct(arrays.flat_map(listed, (path) {
		segments = strings.split(path, "/")
		arrays.map(arrays.range(0, arrays.length(segments)), (last) { strings.join(arrays.take(segments, last + 1), "/") })
	}))
	arrays.find(arrays.group_by(every, strings.to_lower), ((_, spellings)) { arrays.length(spellings) > 1 })
	|> options.map(((_, spellings)) { "'" <> strings.join(spellings, "' and '") <> "' differ only in case." })
}

is_portable_name = (segment : String) -> Bool {
	lower = strings.to_lower(segment)
	stem = options.default_value(arrays.first(strings.split(lower, ".")), "")
	segment != "" && segment != "." && segment != ".." && lower != ".git"
		&& not(arrays.contains(reserved_names, stem))
		&& not(strings.ends_with(segment, ".")) && not(strings.ends_with(segment, " "))
		&& arrays.all(strings.chars("<>:\"\\|?*"), (character) { not(strings.contains(segment, character)) })
		&& arrays.all(strings.codes(segment), (code) { code >= 32 })
}

// The names that Windows keeps for devices, whatever their extension.
reserved_names = arrays.of(
	"con",
	"prn",
	"aux",
	"nul",
	"com0",
	"com1",
	"com2",
	"com3",
	"com4",
	"com5",
	"com6",
	"com7",
	"com8",
	"com9",
	"lpt0",
	"lpt1",
	"lpt2",
	"lpt3",
	"lpt4",
	"lpt5",
	"lpt6",
	"lpt7",
	"lpt8",
	"lpt9",
)

// hash_of returns the hash of the files of a package, as the modules of Go have it: the SHA-256 of the lines
// 'hash  path' of the files, in the order of their paths, written as "sha256:" and hexadecimal digits.
hash_of = (contents : Array[(String, Bytes)]) -> String {
	sorted = arrays.sort_by(contents, ((path, _)) { path })
	lines = arrays.map(sorted, ((path, data)) { encoding.to_hex(hashes.sha256(data)) <> "  " <> path <> "\n" })
	"sha256:" <> encoding.to_hex(hashes.sha256(strings.join(lines, "")))
}
