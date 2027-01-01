// SPDX-License-Identifier: GPL-3.0-or-later

// 'i.lock', which records what a build takes from git repositories: for each package, its repository, version, commit,
// and the hash of its files. The loader of projects reads it.

(
	pm/manifests,
	(#Refused) = pm/refusals,
	pm/versions,
)

(
	#Entry(..),
	parse,
	to_text,
)

// An #Entry is a package of a repository that a build takes, as the lock records it. 'version' is that of the release
// at 'commit', if the commit is that of one, and 'directory' is "" for the root of the repository.
#Entry = (name = String, url = String, directory = String, version = Option[String], commit = String, hash = String)

// parse returns the entries that the text of a lock records. It raises '#Refused' where the text is not a lock that
// this version of i writes; 'file' names the text in the message.
parse = (text : String, file : String) <- (_ : #Fail[#Refused]) -> Array[#Entry] {
	value = manifests.parse_document(text, file)
	json.get(value, "version")
	|> (#Some(1)) { () }
	 & (_) {
		refusals.refuse("This version of i cannot read '" <> file <> "'. Update i, or delete the file and run 'i lock'.")
	 }
	json.get(value, "package")
	|> (#None()) { arrays.of() }
	 & (#Some(packages : Array[Json])) {
		entries = arrays.map(packages, (entry) { parse_entry(entry, file) })
		names = arrays.map(entries, (entry) { entry.name })
		@if(names == arrays.distinct(names), entries, refusals.refuse("Duplicate packages in '" <> file <> "'."))
	 }
	 & (#Some(_)) { refusals.refuse("In '" <> file <> "', 'package' must be an array of tables.") }
}

// The package that an entry of the lock records.
parse_entry = (entry : Json, file : String) <- (_ : #Fail[#Refused]) -> #Entry {
	text = (key : String) -> String {
		json.get(entry, key)
		|> (#Some(written : String)) { written }
		 & (_) { refusals.refuse("A package in '" <> file <> "' has no '" <> key <> "'.") }
	}
	optional = (key : String) -> Option[String] {
		json.get(entry, key)
		|> (#Some(written : String) ? written != "") { #Some(written) }
		 & (#None()) { #None() }
		 & (_) { refusals.refuse("Invalid '" <> key <> "' in '" <> file <> "'.") }
	}
	package = #Entry(
		name      = text("name"),
		url       = text("git"),
		directory = options.default_value(optional("directory"), ""),
		version   = optional("version"),
		commit    = text("commit"),
		hash      = text("hash"),
	)
	// The lock is a file of the project, which can come from anywhere, and what it says becomes paths and arguments.
	valid = manifests.is_name(package.name) && package.name != "std"
		&& { options.is_none(package.version) || options.is_some(options.flat_map(package.version, versions.parse)) }
		&& manifests.is_address(package.url)
		&& { package.directory == "" || manifests.within("", package.directory) == #Some(package.directory) }
		&& manifests.is_commit(package.commit)
		&& regex.is_match(package.hash, "^sha256:[0-9a-f]{64}\\z")
	@if(
		valid,
		package,
		refusals.refuse("The package '" <> package.name <> "' in '" <> file <> "' is not recorded as i records one."),
	)
}

// to_text returns the text of a lock of these entries, in the order of their names, so that a change of one of them
// changes only its lines.
to_text = (entries : Array[#Entry]) -> String {
	header = "# Written by 'i lock'. It records what a build takes from git repositories.\nversion = 1\n"
	tables = arrays.map(arrays.sort_by(entries, (entry) { entry.name }), entry_text)
	header <> strings.join(tables, "")
}

// The lines of the lock for a package, without the keys that have nothing to say.
entry_text = (package : #Entry) -> String {
	fields = arrays.of(
		("name", package.name),
		("git", package.url),
		("directory", package.directory),
		("version", options.default_value(package.version, "")),
		("commit", package.commit),
		("hash", package.hash),
	)
	written = arrays.filter(fields, ((_, value)) { value != "" })
	"\n[[package]]\n" <> strings.join(arrays.map(written, ((key, value)) { key <> " = " <> json.stringify(value) <> "\n" }), "")
}
