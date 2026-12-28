// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/nuget,
	(#Refused) = pm/refusals,
	std/system/commands,
)

(
	the_versions_of_a_package_are_those_that_dotnet_finds,
	a_dotnet_that_is_not_there_is_refused,
)

// What 'dotnet package search' writes for two versions of one package.
searched = "{\"version\": 2, \"searchResult\": [{\"sourceName\": \"a\", \"packages\": ["
	<> "{\"id\": \"Lib.Json\", \"version\": \"1.0.0\"}, {\"id\": \"Lib.Json\", \"version\": \"1.5.0\"}]}]}"

the_versions_of_a_package_are_those_that_dotnet_finds = () {
	answering = (_ : commands.#Command, _ : String) -> commands.#Finished {
		commands.#Finished(status = 0, output = searched, errors = "")
	}
	commands.fixed(answering, () {
		sources = nuget.live("app")
		testing.equal(sources.versions("lib.json"), nuget.#Listing(id = "Lib.Json", versions = arrays.of("1.0.0", "1.5.0")))
	})
}

a_dotnet_that_is_not_there_is_refused = () {
	missing = (command : commands.#Command, _ : String) <- (_ : #Fail[commands.#NotStarted]) -> commands.#Finished {
		raise(commands.#NotStarted(program = command.program, message = "none"))
	}
	commands.fixed(missing, () {
		sources = nuget.live("app")
		testing.equal(
			testing.raises(() { sources.versions("Lib.Json") }),
			#Refused(message = "The program 'dotnet' was not found. Install it and make sure that it is on the path."),
		)
	})
}
