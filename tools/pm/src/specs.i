// SPDX-License-Identifier: GPL-3.0-or-later

// What 'i add' takes: a directory, a git repository, a NuGet package, or a package of the toolchain, the last three
// with the version that is asked for, if any.

(
	pm/manifests,
)

(
	Spec,
	#Directory(..),
	#Repository(..),
	#NuGet(..),
	#Package(..),
	#Toolchain(..),
	parse,
)

// A #Directory is the package in a directory, given as './lib', '../lib', or '/lib'.
#Directory = (path = String)

// A #Repository is a package of a git repository, given as 'https://host/path', 'git@host:path', or
// 'host.example/path', which is over HTTPS; with '@<range>' or '@<commit>'.
#Repository = (url = String, constraint = Option[manifests.Constraint])

// A #NuGet is a NuGet package, given as 'nuget:Name', with '@<range>'.
#NuGet = (id = String, range = Option[String])

// A #Package is the dependency of a name, or else a NuGet package, given as 'Newtonsoft.Json', with '@<range>'.
#Package = (name = String, range = Option[String])

// A #Toolchain is a package that comes with the toolchain, given by its name.
#Toolchain = (name = String)

// Spec is what a text that 'i add' takes asks for.
Spec = #Directory | #Repository | #NuGet | #Package | #Toolchain

// parse returns what a text asks for. 'is_toolchain' reports whether the toolchain has a package of a name.
parse = [N](text : String, is_toolchain : (String) <- (..N) -> Bool) -> Spec {
	(written, version) = split_version(text)
	text
	|> (_ ? is_path(text)) { #Directory(path = text) }
	 & (_ ? strings.starts_with(written, "nuget:")) {
		#NuGet(id = strings.skip(written, strings.length("nuget:")), range = version)
	 }
	 & (_ ? strings.contains(written, "/")) { repository(written, version) }
	 & (_ ? options.is_none(version) && is_toolchain(written)) { #Toolchain(name = written) }
	 & (_) { #Package(name = written, range = version) }
}

// Whether a text names a directory rather than a package.
is_path = (text : String) -> Bool {
	text == "." || text == ".."
		|| arrays.exists(arrays.of("./", "../", "/", ".\\", "..\\", "\\"), (start) { strings.starts_with(text, start) })
}

// The spec of a git repository, from its address and what stands after its '@'.
repository = (written : String, version : Option[String]) -> Spec {
	url = @if(strings.contains(written, "://") || regex.is_match(written, "^[^/]+@[^/]+:"), written, "https://" <> written)
	constraint = options.map(version, (text) {
		@if(manifests.is_commit(text), manifests.#Commit(hash = text), manifests.#Range(text = text))
	})
	#Repository(url = url, constraint = constraint)
}

// The text before the last '@', and what follows it, where that is a version and not a part of an address.
split_version = (text : String) -> (String, Option[String]) {
	strings.last_index_of(text, "@")
	|> (#None()) { (text, #None()) }
	 & (#Some(at)) {
		after = strings.skip(text, at + 1)
		// An address such as 'git@host:path' has a ':' or a '/' after its '@'.
		@if(
			at == 0 || after == "" || strings.contains(after, "/") || strings.contains(after, ":"),
			(text, #None()),
			(strings.take(text, at), #Some(after)),
		)
	 }
}
