// SPDX-License-Identifier: GPL-3.0-or-later

// 'i.lock', which records what a build takes from git repositories: for each package, its repository, version, commit,
// and the hash of its files. The loader of projects reads it.

(
	pm/manifests,
	(#Refused) = pm/refusals,
	std/collections/arrays,
	json = (Json) = std/data/json,
	std/data/regex,
	std/data/strings,
	(#None, #Some) = std/options,
)

(
	#Locked(..),
	read,
	write,
)

// A package of a repository that a build takes. 'version' is "" for a commit that no release names.
#Locked = (name = String, url = String, directory = String, version = String, commit = String, hash = String)

// The packages that the text of a lock records.
read = (text : String, file : String) <- (_ : #Fail[#Refused]) -> Array[#Locked] {
	value = manifests.document(text, file)
	json.get(value, "version")
	|> (#Some(1)) { () }
	 & (_) { refusals.refuse(file <> ": This version of i cannot read this lock. Update i, or delete it and run 'i lock'.") }
	json.get(value, "package")
	|> (#None()) { arrays.of() }
	 & (#Some(packages : Array[Json])) { arrays.map(packages, (entry : Json) -> #Locked { locked(entry, file) }) }
	 & (#Some(_)) { refusals.refuse(file <> ": 'package' must be an array of tables.") }
}

locked = (entry : Json, file : String) <- (_ : #Fail[#Refused]) -> #Locked {
	text = (key : String) -> String {
		json.get(entry, key)
		|> (#Some(found : String)) { found }
		 & (_) { refusals.refuse(file <> ": A package has no '" <> key <> "'.") }
	}
	optional = (key : String) -> String {
		json.get(entry, key) |> (#Some(found : String)) { found } & (_) { "" }
	}
	found = #Locked(
		name      = text("name"),
		url       = text("git"),
		directory = optional("directory"),
		version   = optional("version"),
		commit    = text("commit"),
		hash      = text("hash"),
	)
	// The lock is a file of the project, which can come from anywhere, and what it says becomes paths and arguments.
	valid = regex.is_match(found.name, "^[a-z][A-Za-z0-9_]*$")
		&& manifests.is_address(found.url)
		&& { found.directory == "" || manifests.within("", found.directory) == #Some(found.directory) }
		&& manifests.is_commit(found.commit)
		&& regex.is_match(found.hash, "^sha256:[0-9a-f]{64}$")
	@if(valid, found, refusals.refuse(file <> ": The package '" <> found.name <> "' is not recorded as i records one."))
}

// The text of a lock of these packages, in the order of their names, so that a change of one of them changes only its
// lines.
write = (packages : Array[#Locked]) -> String {
	sorted = arrays.sort_by(packages, (package : #Locked) { package.name })
	header = "# Written by 'i lock'. It records what a build takes from git repositories.\nversion = 1\n"
	entries = arrays.map(sorted, (package : #Locked) -> String {
		fields = arrays.of(
			("name", package.name),
			("git", package.url),
			("directory", package.directory),
			("version", package.version),
			("commit", package.commit),
			("hash", package.hash),
		)
		written = arrays.filter(fields, (field : (String, String)) -> Bool { field.1 != "" })
		"\n[[package]]\n" <> strings.join(arrays.map(written, (field : (String, String)) -> String {
			field.0 <> " = " <> quoted(field.1) <> "\n"
		}), "")
	})
	header <> strings.join(entries, "")
}

// A basic string of TOML. What the lock holds has no control characters.
quoted = (text : String) -> String {
	"\"" <> strings.replace(strings.replace(text, "\\", "\\\\"), "\"", "\\\"") <> "\""
}
