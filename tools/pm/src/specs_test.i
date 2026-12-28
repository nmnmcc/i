// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/manifests,
	(#Directory, #NuGet, #Package, #Repository, #Toolchain) = pm/specs,
)

(
	each_kind_of_package_is_told_apart,
)

// What a text asks for, where the toolchain has only the package 'postgresql'.
asked = (text : String) { specs.parse(text, (name) { name == "postgresql" }) }

// The spec of a repository at a range of versions.
at_range = (url : String, range : String) {
	#Repository(url = url, constraint = #Some(manifests.#Range(text = range)))
}

// The spec of a repository without a version.
any_version = (url : String) { #Repository(url = url, constraint = #None()) }

each_kind_of_package_is_told_apart = () {
	testing.equal(asked("../lib"), #Directory(path = "../lib"))
	testing.equal(asked("."), #Directory(path = "."))
	testing.equal(asked("Newtonsoft.Json"), #Package(name = "Newtonsoft.Json", range = #None()))
	testing.equal(asked("Newtonsoft.Json@^13.0.0"), #Package(name = "Newtonsoft.Json", range = #Some("^13.0.0")))
	testing.equal(asked("nuget:postgresql"), #NuGet(id = "postgresql", range = #None()))
	testing.equal(asked("postgresql"), #Toolchain(name = "postgresql"))
	testing.equal(asked("postgresql@1.0.0"), #Package(name = "postgresql", range = #Some("1.0.0")))
	testing.equal(asked("github.com/owner/colors"), any_version("https://github.com/owner/colors"))
	testing.equal(asked("github.com/owner/colors@~1.2"), at_range("https://github.com/owner/colors", "~1.2"))
	testing.equal(asked("git@github.com:owner/colors.git"), any_version("git@github.com:owner/colors.git"))
	testing.equal(asked("git@github.com:owner/colors.git@^1.0.0"), at_range("git@github.com:owner/colors.git", "^1.0.0"))
	testing.equal(asked("ssh://git@example.com/colors"), any_version("ssh://git@example.com/colors"))
	hash = "0123456789012345678901234567890123456789"
	testing.equal(
		asked("file:///tmp/colors@" <> hash),
		#Repository(url = "file:///tmp/colors", constraint = #Some(manifests.#Commit(hash = hash))),
	)
}
