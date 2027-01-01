// SPDX-License-Identifier: GPL-3.0-or-later

// The project files, 'i.toml', as far as the package manager needs them: the name of a package, and where its
// dependencies come from. Loading a project checks the rest of them.

(
	(#Refused) = pm/refusals,
	pm/versions,
)

(
	#Git(..),
	Constraint,
	#Range(..),
	#Commit(..),
	#Directory(..),
	#Toolchain(..),
	Source,
	#Manifest(..),
	parse_document,
	parse,
	is_name,
	is_address,
	is_commit,
	constraint,
	within,
)

// A #Git is a package in a directory of a git repository, at the commit that the constraint asks for. 'directory' is ""
// for the root of the repository.
#Git = (url = String, directory = String, constraint = Constraint)

// Constraint is what a dependency on a repository asks of the commit that a build takes: a '#Range' asks for that of a
// release in a range of versions, and a '#Commit' for the commit with its hash.
Constraint = #Range | #Commit

#Range = (text = String)
#Commit = (hash = String)

// A #Directory is the package in a directory, named by a path.
#Directory = (path = String)

// A #Toolchain is a package that comes with the toolchain.
#Toolchain = ()

// Source is where a dependency comes from.
Source = #Git | #Directory | #Toolchain

// A #Manifest is what the package manager needs of an 'i.toml': the name of the package, and its dependencies and
// overrides, in the order of their names.
#Manifest = (name = String, dependencies = Array[(String, Source)], overrides = Array[(String, Source)])

document : [N](String, (Array[(String, Json)]) -> Json, (String) <- (..N) -> Never) <- (..N) -> Json =
	@extern("pm_document", pure = #True())

// parse_document reads the tables of a package file. It raises '#Refused' if the text cannot be read.
parse_document = (text : String, file : String) <- (_ : #Fail[#Refused]) -> Json {
	document(text, (items) { maps.from_array(items) }, (message) {
		refusals.refuse("'" <> file <> "' is not valid TOML: " <> message)
	})
}

// parse returns the manifest that a text writes. It raises '#Refused' where the text is not TOML, has no valid name, or
// names a dependency in a form that is not known; 'file' names the text in the message.
parse = (text : String, file : String) <- (_ : #Fail[#Refused]) -> #Manifest {
	value = parse_document(text, file)
	name = json.get(value, "name")
		|> (#Some(name : String)) { name }
		 & (_) { refusals.refuse("'" <> file <> "' has no 'name'.") }
	@if(
		is_name(name),
		(),
		refusals.refuse("'" <> name <> "' in '" <> file <> "' is not a valid package name."),
	)
	#Manifest(name = name, dependencies = sources(value, "dependencies", file), overrides = sources(value, "overrides", file))
}

// is_name reports whether the text is a package name.
is_name = (name : String) -> Bool { regex.is_match(name, "^[a-z][A-Za-z0-9_]*\\z") }

// The dependencies that a table names, in the order of their names.
sources = (value : Json, key : String, file : String) <- (_ : #Fail[#Refused]) -> Array[(String, Source)] {
	json.get(value, key)
	|> (#None()) { arrays.of() }
	 & (#Some(table : #Map[String, Json])) {
		arrays.map(maps.to_array(table), ((name, value)) { (name, source(name, value, file)) })
	 }
	 & (#Some(_)) { refusals.refuse("In '" <> file <> "', '" <> key <> "' must be a table.") }
}

source = (name : String, value : Json, file : String) <- (_ : #Fail[#Refused]) -> Source {
	@if(is_name(name) && name != "std", (), refusals.refuse("Invalid dependency name '" <> name <> "' in '" <> file <> "'."))
	at = "The dependency '" <> name <> "' in '" <> file <> "' "
	invalid = () -> Never { refusals.refuse(at <> "has a form that is not known.") }
	value
	|> (table : #Map[String, Json]) {
		text = (key : String) -> Option[String] {
			maps.get(table, key)
			|> (#None()) { #None() }
			 & (#Some(written : String) ? not(strings.contains(written, "\u{0}"))) { #Some(written) }
			 & (_) { invalid() }
		}
		(text("path"), maps.get(table, "toolchain"), text("git"))
		|> ((#Some(path), #None(), #None()) ? maps.size(table) == 1 && path != "") { #Directory(path = path) }
		 & ((#None(), #Some(#True()), #None()) ? maps.size(table) == 1) { #Toolchain() }
		 & ((#None(), #None(), #Some(url))) {
			keys = arrays.of("git", "version", "commit", "directory")
			@if(arrays.all(maps.keys(table), (key) { arrays.contains(keys, key) }), (), invalid())
			git(url, text("directory"), text("version"), text("commit"), at)
		 }
		 & (_) { invalid() }
	}
	 & (_) { invalid() }
}

// The dependency on a git repository. 'at' names it at the start of a message.
git = (
	url       : String,
	directory : Option[String],
	range     : Option[String],
	commit    : Option[String],
	at        : String,
) <- (_ : #Fail[#Refused]) -> #Git {
	@if(is_address(url), (), refusals.refuse(at <> "has no address of a git repository, such as 'https://host/path'."))
	inside = options.map(directory, (path) {
		within("", path)
		|> (#Some(inner) ? inner != "") { inner }
		 & (_) { refusals.refuse(at <> "has a 'directory' that is not in the repository.") }
	})
	|> options.default_value("")
	constraint = (range, commit)
		|> ((#Some(written), #None())) {
			versions.parse_range(written)
			|> (#None()) { refusals.refuse(at <> "asks for '" <> written <> "', which is not a range of versions.") }
			 & (#Some(_)) { #Range(text = written) }
		}
		 & ((#None(), #Some(written))) {
			@if(
				is_commit(written),
				#Commit(hash = written),
				refusals.refuse(at <> "has a commit that is not the full hash of one."),
			)
		 }
		 & (_) { refusals.refuse(at <> "needs a 'version' or a 'commit', and not both.") }
	#Git(url = url, directory = inside, constraint = constraint)
}

// is_address reports whether git can clone from the text. A user or a host that starts with '-' could be read as an
// option of a program.
is_address = (text : String) -> Bool {
	not(strings.contains(text, "\u{0}")) && regex.is_match(
		text,
		"^(https?|ssh|git|file)://[^\\s]+\\z|^[A-Za-z0-9._][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9._-]*:[^\\s]+\\z",
	)
}

// is_commit reports whether the text is the full hash of a commit, which is that of SHA-1 or of SHA-256.
is_commit = (text : String) -> Bool { regex.is_match(text, "^([0-9a-f]{40}|[0-9a-f]{64})\\z") }

// constraint returns what a text after '@' asks of a repository: the commit with a hash, and otherwise a range.
constraint = (text : String) -> Constraint { @if(is_commit(text), #Commit(hash = text), #Range(text = text)) }

// within returns the directory that 'path' names from 'directory', or nothing if it is not in the directory that both
// start in.
within = (directory : String, path : String) -> Option[String] {
	joined = paths.normalize(@if(directory == "", path, directory <> "/" <> path))
	outside = strings.contains(path, "\u{0}") || paths.is_absolute(path) || strings.contains(path, ":") || joined == ".." || strings.starts_with(joined, "../")
	@if(outside, #None(), #Some(@if(joined == ".", "", joined)))
}
