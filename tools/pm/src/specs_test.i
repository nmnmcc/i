// SPDX-License-Identifier: GPL-3.0-or-later

(
	specs = (#Directory, #Named, #NuGet, #Repository, #Toolchain) = pm/specs,
	(#None, #Some) = std/options,
	std/testing,
)

(
	each_kind_of_package_is_told_apart,
)

toolchain = (name : String) -> Bool { name == "postgresql" }

parsed = (text : String) -> String {
	specs.spec(text, toolchain)
	|> (#Directory(path = path)) { "directory " <> path }
	 & (#Repository(url = url, range = range, commit = commit)) {
		"repository " <> url
			<> { range |> (#Some(found)) { " range " <> found } & (#None()) { "" } }
			<> { commit |> (#Some(found)) { " commit " <> found } & (#None()) { "" } }
	 }
	 & (#NuGet(id = id, range = range)) { "nuget " <> id <> { range |> (#Some(found)) { " range " <> found } & (#None()) { "" } } }
	 & (#Named(name = name, range = range)) { "named " <> name <> { range |> (#Some(found)) { " range " <> found } & (#None()) { "" } } }
	 & (#Toolchain(name = name)) { "toolchain " <> name }
}

each_kind_of_package_is_told_apart = () {
	testing.equal(parsed("../lib"), "directory ../lib")
	testing.equal(parsed("."), "directory .")
	testing.equal(parsed("Newtonsoft.Json"), "named Newtonsoft.Json")
	testing.equal(parsed("Newtonsoft.Json@^13.0.0"), "named Newtonsoft.Json range ^13.0.0")
	testing.equal(parsed("nuget:postgresql"), "nuget postgresql")
	testing.equal(parsed("postgresql"), "toolchain postgresql")
	testing.equal(parsed("postgresql@1.0.0"), "named postgresql range 1.0.0")
	testing.equal(parsed("github.com/owner/colors"), "repository https://github.com/owner/colors")
	testing.equal(parsed("github.com/owner/colors@~1.2"), "repository https://github.com/owner/colors range ~1.2")
	testing.equal(parsed("git@github.com:owner/colors.git"), "repository git@github.com:owner/colors.git")
	testing.equal(parsed("git@github.com:owner/colors.git@^1.0.0"), "repository git@github.com:owner/colors.git range ^1.0.0")
	testing.equal(parsed("ssh://git@example.com/colors"), "repository ssh://git@example.com/colors")
	testing.equal(
		parsed("file:///tmp/colors@0123456789012345678901234567890123456789"),
		"repository file:///tmp/colors commit 0123456789012345678901234567890123456789",
	)
}
