// SPDX-License-Identifier: GPL-3.0-or-later

// 'i upgrade': puts another version of i in the place of the one that the installer installed.

(
	(#Installation, upgrade) = pm/commands/upgrading/installations,
	(#Refused) = pm/refusals,
)

(
	run_upgrade,
)

// Where the releases are, in the layout of GitHub: 'latest/download/<file>' and 'download/v<version>/<file>'. The
// variable 'I_RELEASE_URL' can name a mirror with the same layout, which the installer takes as well.
releases = "https://github.com/nmnmcc/i/releases"

// run_upgrade installs the version of i that is named, or the latest release, in the place of the i that runs, if the
// installer installed it. It raises '#Refused' where it cannot.
run_upgrade = (version : Option[String]) <- (process : #Process) -> () {
	installation = current_installation()
	base = process.variable("I_RELEASE_URL") |> options.default_value(releases)
	http.live(() { upgrade(installation, base, version) })
}

// The i that runs, if the installer installed it: its directory is 'versions/<version>' below a home, and names it in
// 'VERSION'.
current_installation = () <- (files : #Files, process : #Process, _ : #Fail[#Refused]) -> #Installation {
	root = options.or_panic(process.variable("I_TOOLCHAIN"))
	toolchain = @if(paths.name(root) == "i" && paths.name(paths.directory(root)) == "lib", paths.directory(paths.directory(root)), root)
	marker = toolchain <> "/VERSION"
	home_of(toolchain)
	|> (#Some(home) ? files.exists(marker)) {
		version = strings.trim(refusals.or_refuse(() { files.read(marker) }))
		#Installation(home = home, version = version)
	}
	 & (_) {
		refusals.refuse("The installer did not install this i, so 'i upgrade' cannot replace it. Update it as you installed it.")
	 }
}

home_of = (toolchain : String) -> Option[String] {
	versions = paths.directory(toolchain)
	@if(paths.name(versions) == "versions", #Some(paths.directory(versions)), #None())
}
