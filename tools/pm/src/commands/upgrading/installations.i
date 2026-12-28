// SPDX-License-Identifier: GPL-3.0-or-later

// Installing another version of i in the place of the one that an installer installed. The installer of the latest
// release does it, so that files are put in place in one way, from the first installation on.

(
	(#Refused) = pm/refusals,
	pm/versions,
	(#Commands) = std/system/commands,
)

(
	#Installation(..),
	upgrade,
)

// An #Installation is the i that runs, which the installer put in '<home>/versions/<version>'.
#Installation = (home = String, version = String, is_windows = Bool)

// upgrade installs the latest release, if it is newer than the i that runs, or the version that is named. Where it
// installs nothing, it says so on standard output. It raises '#Refused' where a release cannot be downloaded or
// installed.
upgrade = (installation : #Installation, base : String, version : Option[String] = #None()) <- (
	_       : #Http,
	_       : #Commands,
	_       : #Files,
	console : #Console,
	_       : #Fail[#Refused],
) -> () {
	wanted = options.default_with(version, () { strings.trim(download(base <> "/latest/download/VERSION")) })
	release = parse_version(wanted)
	current = installation.version
	latest_is_installed = options.is_none(version) && versions.order(release, parse_version(current)) <= 0
	@if(
		latest_is_installed,
		console.write("i '" <> current <> "' is the latest version.\n"),
		@if(wanted == current, console.write("i '" <> current <> "' is installed already.\n"), install(installation, base, wanted)),
	)
}

parse_version = (text : String) <- (_ : #Fail[#Refused]) -> versions.#Version {
	versions.parse(text)
	|> (#Some(version)) { version }
	 & (#None()) { refusals.refuse("'" <> text <> "' is not a version, such as 0.2.0.") }
}

download = (url : String) <- (_ : #Http, _ : #Fail[#Refused]) -> String {
	catch(() { http.body_text(http.expect_success(http.get(url))) })
	|> (#Ok(body)) { body }
	 & (#Error(error)) { refusals.refuse("Downloading '" <> url <> "' failed: " <> reason(error)) }
}

// Why a download failed, as the end of a sentence.
reason : (http.HttpError | http.#UnexpectedStatus) -> String =
	  (http.#UnexpectedStatus(status, ..)) { "the server answered with the status " <> show(status) <> "." }
	& (http.#Unreachable(message = message, ..)) { message }
	& (http.#InvalidUrl(..)) { "it is not an address." }
	& (http.#InvalidRequest(message = message)) { message }

// Runs the installer of the latest release for a version.
install = (installation : #Installation, base : String, version : String) <- (
	_      : #Http,
	runner : #Commands,
	files  : #Files,
	_      : #Fail[#Refused],
) -> () {
	name = @if(installation.is_windows, "install.ps1", "install.sh")
	script = download(base <> "/latest/download/" <> name)
	scopes.run(() {
		directory = refusals.or_refuse(() { files.temporary_directory("i-upgrade-") })
		file = paths.join(directory, name)
		refusals.or_refuse(() { files.write(file, script) })
		command = @if(
			installation.is_windows,
			commands.command("powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", file, version),
			commands.command("bash", file, version),
		)
		placed = arrays.of(("I_HOME", installation.home), ("I_RELEASE_URL", base))
		status = catch(() { runner.status(commands.#Command(..command, variables = placed)) })
			|> (#Ok(status)) { status }
			 & (#Error(commands.#NotStarted(..))) {
				refusals.refuse("The installer needs '" <> command.program <> "', which is not on the path.")
			 }
		@if(status == 0, (), refusals.refuse("The installer did not finish."))
	})
}
