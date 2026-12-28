// SPDX-License-Identifier: GPL-3.0-or-later

// The versions of NuGet packages in the sources that the 'nuget.config' of a project names. 'live' asks 'dotnet'; tests
// provide versions of their own.

(
	(#Refused) = pm/refusals,
	(#Commands) = std/system/commands,
)

(
	#Listing(..),
	#Sources(..),
	live,
)

// A #Listing is a package of the sources, under the name that they give it, with its versions.
#Listing = (id = String, versions = Array[String])

// #Sources are the NuGet sources of a project.
#Sources = (
	// The versions of the package of a name, with its pre-releases, or a refusal if no source has it.
	versions = (id : String) <- (#Fail[#Refused]) -> #Listing,
)

// live returns the sources that 'dotnet' finds from 'directory'. 'DOTNET_HOST_PATH' names the 'dotnet' that runs the
// program, which need not be on the path.
live = (directory : String) <- (runner : #Commands, process : #Process) -> #Sources {
	dotnet = process.variable("DOTNET_HOST_PATH") |> options.default_value("dotnet")
	#Sources(versions = (id) { search(dotnet, directory, id) <- (runner) })
}

problem = @schemas.of((text = schemas.string))

package = @schemas.of((id = schemas.string, version = schemas.string))

source = schemas.renamed(
	@schemas.of((
		source_name = schemas.string,
		packages    = schemas.array(package),
		problems    = schemas.optional(schemas.array(problem)),
	)),
	schemas.to_camel_case,
)

// The output of 'dotnet package search --format json'.
answer = schemas.renamed(@schemas.of((search_result = schemas.array(source))), schemas.to_camel_case)

search = (dotnet : String, directory : String, id : String) <- (runner : #Commands, _ : #Fail[#Refused]) -> #Listing {
	// A name that starts with '-' would be read as an option.
	@if(
		regex.is_match(id, "^[A-Za-z0-9_][A-Za-z0-9._-]*$"),
		(),
		refusals.refuse("'" <> id <> "' is not a name of a NuGet package."),
	)
	command = commands.#Command(
		program   = dotnet,
		arguments = arrays.of("package", "search", id, "--exact-match", "--prerelease", "--format", "json"),
		directory = #Some(directory),
		variables = arrays.of(("DOTNET_NOLOGO", "1")),
	)
	finished = catch(() { runner.run(command, "") })
		|> (#Ok(finished)) { finished }
		 & (#Error(commands.#NotStarted(..))) {
			refusals.refuse("The program '" <> dotnet <> "' was not found. Install it and make sure that it is on the path.")
		 }
	@if(
		finished.status == 0,
		(),
		refusals.refuse("'dotnet package search' failed:\n" <> strings.trim(finished.output <> finished.errors)),
	)
	searched = catch(() { schemas.parse(answer, finished.output) })
		|> (#Ok(searched)) { searched }
		 & (#Error(_ : json.#InvalidJson | schemas.#Invalid)) {
			refusals.refuse("'dotnet package search' wrote what is not its JSON:\n" <> strings.trim(finished.output))
		 }
	packages = arrays.flat_map(searched.search_result, (result) { result.packages })
	problems = arrays.flat_map(searched.search_result, (result) {
		arrays.map(options.to_array(result.problems) |> arrays.concat, (problem) { problem.text })
	})
	// A source that fails could have newer versions, and restoring the project would fail on it as well.
	@if(arrays.is_empty(problems), (), refusals.refuse("Searching for '" <> id <> "' failed. " <> strings.join(problems, " ")))
	arrays.first(packages)
	|> (#None()) { refusals.refuse("No source of nuget.config has a package '" <> id <> "'.") }
	 & (#Some(first)) {
		#Listing(id = first.id, versions = arrays.distinct(arrays.map(packages, (package) { package.version })))
	 }
}
