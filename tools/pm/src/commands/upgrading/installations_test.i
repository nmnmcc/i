// SPDX-License-Identifier: GPL-3.0-or-later

(
	(#Installation) = pm/commands/upgrading/installations,
	(#Refused) = pm/refusals,
	(#Commands) = std/system/commands,
)

(
	a_newer_release_is_installed_by_its_installer,
	the_installer_of_windows_is_run_with_powershell,
	a_release_that_is_not_newer_is_left,
	a_named_version_is_installed_even_if_it_is_older,
	what_cannot_be_done_is_refused,
	a_release_that_cannot_be_downloaded_is_refused,
)

mirror = "https://mirror.example/releases"

// A release server whose latest release has the version 'latest'.
serving = (latest : String) {
	(request : http.#Request) -> http.#Response {
		request.url
		|> (url ? url == mirror <> "/latest/download/VERSION") { http.text(latest <> "\n") }
		 & (url ? strings.starts_with(url, mirror <> "/latest/download/install.")) { http.text("the installer") }
		 & (url) { panic("installations_test.serving: '" <> url <> "' was asked for.") }
	}
}

// Runs 'body' with the releases that 'server' answers with, no files, and commands that end with 'status' and that the
// test records. Returns what 'body' returns, what it writes to standard output, and the commands that it runs, each
// with its variables.
releasing = [A, N](
	server : (http.#Request) -> http.#Response,
	body   : () <- (..N, #Http, #Commands, #Files, #Console) -> A,
	status : Int = 0,
) -> (value = A, output = String, ran = Array[String]) {
	states.cell(arrays.of[String](), (ran, _, note) {
		respond = (command : commands.#Command, _ : String) -> commands.#Finished {
			line = strings.join(arrays.append(arrays.of(command.program), command.arguments), " ")
			variables = strings.join(arrays.map(command.variables, ((name, value)) { name <> "=" <> value }), " ")
			_ = note((before : Array[String]) { arrays.append(before, arrays.of(line, variables)) })
			commands.#Finished(status = status, output = "", errors = "")
		}
		captured = console.capture("", () {
			files.memory(arrays.of[(String, files.Contents)](), () {
				commands.fixed(respond, () { http.fixed(server, body) })
			})
		})
		(value = captured.value.value, output = captured.output, ran = ran())
	})
}

// Why the upgrade of 'linux' from the latest release 'latest' is refused, and what was run.
refusal = (latest : String, version : Option[String] = #None(), status : Int = 0) {
	releasing(serving(latest), () { testing.raises(() { installations.upgrade(linux, mirror, version) }) }, status = status)
}

linux = #Installation(home = "/home/ada/.i", version = "0.1.0", is_windows = #False())

a_newer_release_is_installed_by_its_installer = () {
	upgraded = releasing(serving("0.2.0"), () { installations.upgrade(linux, mirror) })
	testing.equal(upgraded.output, "")
	testing.equal(arrays.length(upgraded.ran), 2)
	line = arrays.at(upgraded.ran, 0)
	testing.check(
		strings.starts_with(line, "bash ") && strings.ends_with(line, "install.sh 0.2.0"),
		"The installer was run as '" <> line <> "'.",
	)
	testing.equal(arrays.at(upgraded.ran, 1), "I_HOME=/home/ada/.i I_RELEASE_URL=" <> mirror)
}

the_installer_of_windows_is_run_with_powershell = () {
	windows = #Installation(home = "C:/Users/ada/.i", version = "0.1.0", is_windows = #True())
	upgraded = releasing(serving("0.2.0"), () { installations.upgrade(windows, mirror) })
	testing.equal(upgraded.output, "")
	line = arrays.at(upgraded.ran, 0)
	testing.check(
		strings.starts_with(line, "powershell -NoProfile -ExecutionPolicy Bypass -File ")
			&& strings.ends_with(line, "install.ps1 0.2.0"),
		"The installer was run as '" <> line <> "'.",
	)
}

a_release_that_is_not_newer_is_left = () {
	nothing = arrays.of[String]()
	left = (installation : #Installation, latest : String, version : Option[String] = #None()) {
		upgraded = releasing(serving(latest), () { installations.upgrade(installation, mirror, version) })
		(upgraded.output, upgraded.ran)
	}
	testing.equal(left(linux, "0.1.0"), ("i '0.1.0' is the latest version.\n", nothing))
	preview = #Installation(..linux, version = "0.2.0-rc.1")
	testing.equal(left(preview, "0.1.0"), ("i '0.2.0-rc.1' is the latest version.\n", nothing))
	testing.equal(left(linux, "0.2.0", version = #Some("0.1.0")), ("i '0.1.0' is installed already.\n", nothing))
}

a_named_version_is_installed_even_if_it_is_older = () {
	upgraded = releasing(serving("0.3.0"), () { installations.upgrade(linux, mirror, #Some("0.0.9")) })
	testing.equal(upgraded.output, "")
	line = arrays.at(upgraded.ran, 0)
	testing.check(strings.ends_with(line, "install.sh 0.0.9"), "The installer was run as '" <> line <> "'.")
}

what_cannot_be_done_is_refused = () {
	no_version = (text : String) { #Refused(message = "'" <> text <> "' is not a version, such as 0.2.0.") }
	nothing = arrays.of[String]()
	named = refusal("0.2.0", version = #Some("newest"))
	testing.equal((named.value, named.ran), (no_version("newest"), nothing))
	// A version that is named as "" is not one, and does not stand for the latest release.
	empty = refusal("0.2.0", version = #Some(""))
	testing.equal((empty.value, empty.ran), (no_version(""), nothing))
	latest = refusal("not a version")
	testing.equal((latest.value, latest.ran), (no_version("not a version"), nothing))
	testing.equal(refusal("0.2.0", status = 1).value, #Refused(message = "The installer did not finish."))
}

a_release_that_cannot_be_downloaded_is_refused = () {
	missing = (_ : http.#Request) -> http.#Response { http.text("Not Found", status = 404) }
	refused = releasing(missing, () { testing.raises(() { installations.upgrade(linux, mirror) }) })
	testing.equal(
		refused.value,
		#Refused(
			message = "Downloading 'https://mirror.example/releases/latest/download/VERSION' failed: the server answered with "
				<> "the status 404.",
		),
	)
}
