// SPDX-License-Identifier: GPL-3.0-or-later

// What 'i add' takes: a directory, a git repository, a NuGet package, or a package of the toolchain, the last three with
// the version that is asked for, if any.

(
	std/collections/arrays,
	(if) = std/core,
	std/data/regex,
	std/data/strings,
	(#None, #Some, Option) = std/options,
)

(
	Spec,
	#Directory(..),
	#Repository(..),
	#NuGet(..),
	#Named(..),
	#Toolchain(..),
	spec,
)

// './lib', '../lib', or '/lib': the package in a directory.
#Directory = (path = String)

// 'https://host/path', 'git@host:path', or 'host.example/path', which is over HTTPS; with '@<range>' or '@<commit>'.
#Repository = (url = String, range = Option[String], commit = Option[String])

// 'nuget:Name', with '@<range>': a NuGet package.
#NuGet = (id = String, range = Option[String])

// 'Newtonsoft.Json', with '@<range>': the dependency of that name, or else a NuGet package.
#Named = (name = String, range = Option[String])

// The name of a package that comes with the toolchain.
#Toolchain = (name = String)

Spec = #Directory | #Repository | #NuGet | #Named | #Toolchain

// What a text asks for. 'toolchain' says whether the toolchain has a package of a name.
spec = (text : String, toolchain : (String) -> Bool) -> Spec {
	is_path = text == "." || text == ".."
		|| arrays.exists(arrays.of("./", "../", "/", ".\\", "..\\", "\\"), (start : String) -> Bool { strings.starts_with(text, start) })
	@if(is_path, #Directory(path = text), {
		(written, version) = split_version(text)
		strings.starts_with(written, "nuget:")
		|> (#True()) { #NuGet(id = strings.skip(written, 6), range = version) }
		 & (#False()) {
			strings.contains(written, "/")
			|> (#True()) { repository(written, version) }
			 & (#False()) {
				shipped = toolchain(written) && version |> (#None()) { #True() } & (_) { #False() }
				@if(shipped, #Toolchain(name = written), #Named(name = written, range = version))
			 }
		 }
	})
}

repository = (written : String, version : Option[String]) -> Spec {
	url = @if(strings.contains(written, "://") || regex.is_match(written, "^[^/]+@[^/]+:"), written, "https://" <> written)
	commit = version
		|> (#Some(found)) {
			@if(regex.is_match(found, "^([0-9a-f]{40}|[0-9a-f]{64})$"), #Some(found), #None())
		}
		 & (#None()) { #None() }
	range = commit |> (#Some(_)) { #None() } & (#None()) { version }
	#Repository(url = url, range = range, commit = commit)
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
