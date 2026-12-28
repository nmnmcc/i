// SPDX-License-Identifier: GPL-3.0-or-later

(
	upgrading = (#Installation) = pm/commands/upgrading,
	(#Refused) = pm/refusals,
	std/collections/arrays,
	std/concurrency/states,
	std/data/strings,
	(catch) = std/failures,
	std/http,
	(#Error, #Ok) = std/results,
	std/system/commands,
	std/system/console,
	std/system/files,
	std/testing,
)

(
	a_newer_release_is_installed_by_its_installer,
	the_installer_of_windows_is_run_with_powershell,
	a_release_that_is_not_newer_is_left,
	a_named_version_is_installed_even_if_it_is_older,
	what_cannot_be_done_is_refused,
)

mirror = "https://mirror.example/releases"

// A release server whose latest release has the version 'latest'.
serving = (latest : String) {
	(request : http.#Request) -> http.#Response {
		request.url == mirror <> "/latest/download/VERSION"
		|> (#True()) { http.text(latest <> "\n") }
		 & (#False()) {
			strings.starts_with(request.url, mirror <> "/latest/download/install.")
			|> (#True()) { http.text("the installer") }
			 & (#False()) { http.text("Not Found", status = 404) }
		 }
	}
}

// Upgrades the i at 'installed', with the latest release 'latest', and an installer that ends with 'status'. Returns what
// 'i upgrade' writes, or why it refuses, and the commands that it runs, each with its variables and the file that it runs.
upgraded = (installed : #Installation, latest : String, version : String = "", status : Int = 0) -> (String, Array[String]) {
	states.cell(arrays.of[String](), (ran : () -> Array[String], _ : (Array[String]) -> (), note : ((Array[String]) -> Array[String]) -> Array[String]) {
		respond = (command : commands.#Command, _ : String) -> commands.#Finished {
			line = strings.join(arrays.append(arrays.of(command.program), command.arguments), " ")
			variables = strings.join(arrays.map(command.variables, ((name, value)) { name <> "=" <> value }), " ")
			_ = note((before : Array[String]) { arrays.append(before, arrays.of(line, variables)) })
			commands.#Finished(status = status, output = "", errors = "")
		}
		captured = console.capture("", () {
			files.memory(arrays.of[(String, files.Contents)](), () {
				commands.fixed(respond, () <- (runner : commands.#Commands) {
					catch(() { http.fixed(serving(latest), () { upgrading.upgrade(installed, mirror, version) <- (runner) }) })
					|> (#Ok(_)) { "" }
					 & (#Error(#Refused(message = message))) { message }
					 & (#Error(_)) { "A request could not be sent." }
				})
			})
		})
		(captured.value.value <> captured.output, ran())
	})
}

linux = #Installation(home = "/home/ada/.i", version = "0.1.0", is_windows = #False())

a_newer_release_is_installed_by_its_installer = () {
	(said, ran) = upgraded(linux, "0.2.0")
	testing.equal(said, "")
	testing.equal(arrays.length(ran), 2)
	line = arrays.at(ran, 0)
	testing.check(strings.starts_with(line, "bash ") && strings.ends_with(line, "install.sh 0.2.0"), line)
	testing.equal(arrays.at(ran, 1), "I_HOME=/home/ada/.i I_RELEASE_URL=" <> mirror)
}

the_installer_of_windows_is_run_with_powershell = () {
	windows = #Installation(home = "C:/Users/ada/.i", version = "0.1.0", is_windows = #True())
	(said, ran) = upgraded(windows, "0.2.0")
	testing.equal(said, "")
	line = arrays.at(ran, 0)
	testing.check(strings.starts_with(line, "powershell -NoProfile -ExecutionPolicy Bypass -File "), line)
	testing.check(strings.ends_with(line, "install.ps1 0.2.0"), line)
}

a_release_that_is_not_newer_is_left = () {
	nothing = arrays.of[String]()
	testing.equal(upgraded(linux, "0.1.0"), ("i 0.1.0 is the latest version.\n", nothing))
	preview = #Installation(..linux, version = "0.2.0-rc.1")
	testing.equal(upgraded(preview, "0.1.0"), ("i 0.2.0-rc.1 is the latest version.\n", nothing))
	testing.equal(upgraded(linux, "0.2.0", version = "0.1.0"), ("i 0.1.0 is installed already.\n", nothing))
}

a_named_version_is_installed_even_if_it_is_older = () {
	(said, ran) = upgraded(linux, "0.3.0", version = "0.0.9")
	testing.equal(said, "")
	testing.check(strings.ends_with(arrays.at(ran, 0), "install.sh 0.0.9"), arrays.at(ran, 0))
}

what_cannot_be_done_is_refused = () {
	nothing = arrays.of[String]()
	refusal = (version : String) { "'" <> version <> "' is not a version, such as 0.2.0." }
	testing.equal(upgraded(linux, "0.2.0", version = "newest"), (refusal("newest"), nothing))
	testing.equal(upgraded(linux, "not a version"), (refusal("not a version"), nothing))
	(said, _) = upgraded(linux, "0.2.0", status = 1)
	testing.equal(said, "The installer did not finish.")
}
