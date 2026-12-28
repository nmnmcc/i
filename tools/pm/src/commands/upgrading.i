// SPDX-License-Identifier: GPL-3.0-or-later

// 'i upgrade': puts another version of i in the place of the one that the installer installed. The installer of the latest
// release does it, so that files are put in place in one way, from the first installation on.

(
	(#Refused) = pm/refusals,
	pm/versions,
	std/collections/arrays,
	std/concurrency/scopes,
	(if, not) = std/core,
	std/data/strings,
	(catch) = std/failures,
	http = (#Http, #InvalidRequest, #InvalidUrl, #Status, #Unreachable) = std/http,
	(csharp) = std/languages,
	options = (#None, #Some) = std/options,
	(#Error, #Ok) = std/results,
	commands = (#Command, #Commands, #NotStarted) = std/system/commands,
	console  = (#Console) = std/system/console,
	(#Files) = std/system/files,
	std/system/paths,
	process = (#Process) = std/system/process,
)

(
	#Installation(..),
	releases,
	upgrade,
	run_upgrade,
)

// Where the releases are, in the layout of GitHub: 'latest/download/<file>' and 'download/v<version>/<file>'. The variable
// 'I_RELEASE_URL' can name a mirror with the same layout, which the installer takes as well.
releases = "https://github.com/nmnmcc/i/releases"

// The i that runs, which the installer put in '<home>/versions/<version>'.
#Installation = (home = String, version = String, is_windows = Bool)

run_upgrade = (version : String) <- (host : #Process) {
	installation = installed()
	base = host.variable("I_RELEASE_URL") |> options.default_value(releases)
	http.live(() { upgrade(installation, base, version) })
}

// Installs the latest release, if it is newer than the i that runs, or the version that is named.
upgrade = (installation : #Installation, base : String, version : String = "")
	<- (web : #Http, _ : #Commands, _ : #Files, screen : #Console, _ : #Fail[#Refused]) -> () {
	wanted = @if(version == "", strings.trim(download(base <> "/latest/download/VERSION") <- (web)), version)
	found = read(wanted)
	current = installation.version
	latest_is_installed = version == "" && not(versions.order(found, read(current)) > 0)
	@if(
		latest_is_installed,
		screen.write("i " <> current <> " is the latest version.\n"),
		@if(
			wanted == current,
			screen.write("i " <> current <> " is installed already.\n"),
			install(installation, base, wanted),
		),
	)
}

read = (version : String) <- (_ : #Fail[#Refused]) -> versions.#Version {
	versions.version(version)
	|> (#None()) { refusals.refuse("'" <> version <> "' is not a version, such as 0.2.0.") }
	 & (#Some(found)) { found }
}

// The i that runs, if the installer installed it: its directory is 'versions/<version>' below a home, and names it in
// 'VERSION'.
installed = () <- (disk : #Files, _ : #Fail[#Refused]) -> #Installation {
	toolchain = toolchain_directory()
	home = home_of(toolchain)
	marker = toolchain <> "/VERSION"
	@if(
		home != "" && disk.exists(marker),
		(),
		refusals.refuse("The installer did not install this i, so 'i upgrade' cannot replace it. Update it as you installed it."),
	)
	version = strings.trim(refusals.of_files(() { disk.read(marker) }))
	#Installation(home = home, version = version, is_windows = on_windows())
}

download = (url : String) <- (_ : #Http, _ : #Fail[#Refused]) -> String {
	catch(() { http.body_text(http.expect_success(http.get(url))) })
	|> (#Ok(body)) { body }
	 & (#Error(found)) { refusals.refuse("Downloading " <> url <> " failed: " <> reason(found)) }
}

reason =
	  (#Status(status, ..)) -> String { "the server answered with the status " <> show(status) <> "." }
	& (#Unreachable(message = message, ..)) -> String { message }
	& (#InvalidUrl(..)) -> String { "it is not an address." }
	& (#InvalidRequest(message = message)) -> String { message }

// Runs the installer of the latest release for a version.
install = (installation : #Installation, base : String, version : String)
	<- (web : #Http, runner : #Commands, disk : #Files, _ : #Console, _ : #Fail[#Refused]) -> () {
	name = @if(installation.is_windows, "install.ps1", "install.sh")
	script = download(base <> "/latest/download/" <> name) <- (web)
	scopes.run(() {
		directory = refusals.of_files(() { disk.temporary_directory("i-upgrade-") })
		file = paths.join(directory, name)
		refusals.of_files(() { disk.write(file, script) })
		command = @if(
			installation.is_windows,
			commands.command("powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", file, version),
			commands.command("bash", file, version),
		)
		placed = arrays.of(("I_HOME", installation.home), ("I_RELEASE_URL", base))
		status = catch(() { runner.status(#Command(..command, variables = placed)) })
			|> (#Ok(code)) { code }
			 & (#Error(_ : #NotStarted)) { refusals.refuse("The installer needs '" <> command.program <> "', which is not on the path.") }
		@if(status == 0, (), refusals.refuse("The installer did not finish."))
	})
}

--- csharp pure
using System;
using System.IO;

// The directory of the toolchain that runs: the package manager is in its directory 'pm'.
public static string ToolchainDirectory() =>
    Path.TrimEndingDirectorySeparator(Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "..")));

// The home of the installation whose toolchain is in 'versions/<name>', or "" if the toolchain is elsewhere.
public static string HomeOf(string toolchain)
{
    var versions = Path.GetDirectoryName(toolchain);
    return versions != null && Path.GetFileName(versions) == "versions" ? Path.GetDirectoryName(versions) ?? "" : "";
}

public static bool OnWindows() => OperatingSystem.IsWindows();
