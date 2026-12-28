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
current_installation = () <- (files : #Files, _ : #Foreign, _ : #Fail[#Refused]) -> #Installation {
	toolchain = toolchain_directory()
	marker = toolchain <> "/VERSION"
	home_of(toolchain)
	|> (#Some(home) ? files.exists(marker)) {
		version = strings.trim(refusals.or_refuse(() { files.read(marker) }))
		#Installation(home = home, version = version, is_windows = is_windows())
	}
	 & (_) {
		refusals.refuse("The installer did not install this i, so 'i upgrade' cannot replace it. Update it as you installed it.")
	 }
}

--- csharp pure
using System.IO;
using I.Runtime;

// The home of the installation whose toolchain is in 'versions/<name>', if the toolchain is in one.
public static Option<string> HomeOf(string toolchain)
{
    var versions = Path.GetDirectoryName(toolchain);
    var home = versions != null && Path.GetFileName(versions) == "versions" ? Path.GetDirectoryName(versions) : null;
    return string.IsNullOrEmpty(home) ? new None() : new Some<string>(home);
}

--- csharp
using System;
using System.IO;

// The directory of the toolchain that runs: the package manager is in its directory 'pm'.
public static string ToolchainDirectory() =>
    Path.TrimEndingDirectorySeparator(Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "..")));

public static bool IsWindows() => OperatingSystem.IsWindows();
