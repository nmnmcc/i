// SPDX-License-Identifier: GPL-3.0-or-later

// The versions of NuGet packages in the sources that the 'nuget.config' of a project names. 'live' asks 'dotnet'; tests
// provide versions of their own.

(
	(#Refused) = pm/refusals,
	std/collections/arrays,
	(if) = std/core,
	std/data/regex,
	std/data/schemas,
	std/data/strings,
	(catch) = std/failures,
	options = (#None, #Some) = std/options,
	(#Error, #Ok) = std/results,
	commands = (#Command, #Commands, #NotStarted) = std/system/commands,
	process  = (#Process) = std/system/process,
)

(
	#Found(..),
	#Sources(..),
	live,
)

// A package of the sources, under the name that they give it, with its versions.
#Found = (id = String, versions = Array[String])

#Sources = (
	// The versions of the package of a name, with its pre-releases, or a refusal if no source has it.
	versions = (id : String) <- (#Fail[#Refused]) -> #Found,
)

// The sources that 'dotnet' finds from 'directory'. 'DOTNET_HOST_PATH' names the 'dotnet' that runs the program, which
// need not be on the path.
live = [A, N](directory : String, body : () <- (..N, #Sources) -> A) <- (runner : #Commands, around : #Process) -> A {
	dotnet = around.variable("DOTNET_HOST_PATH") |> options.default_value("dotnet")
	body() <- (#Sources(
		versions = (id : String) <- (_ : #Fail[#Refused]) -> #Found { search(dotnet, directory, id) <- (runner) },
	))
}

problem = @schemas.of((text = schemas.string))

package = @schemas.of((id = schemas.string, version = schemas.string))

source = schemas.renamed(
	@schemas.of((
		source_name = schemas.string,
		packages    = schemas.array(package),
		problems    = schemas.optional(schemas.array(problem)),
	)),
	schemas.camel_case,
)

// The output of 'dotnet package search --format json'.
answer = schemas.renamed(@schemas.of((search_result = schemas.array(source))), schemas.camel_case)

search = (dotnet : String, directory : String, id : String) <- (runner : #Commands, _ : #Fail[#Refused]) -> #Found {
	// A name that starts with '-' would be read as an option.
	@if(
		regex.is_match(id, "^[A-Za-z0-9_][A-Za-z0-9._-]*$"),
		(),
		refusals.refuse("'" <> id <> "' is not a name of a NuGet package."),
	)
	command = #Command(
		program   = dotnet,
		arguments = arrays.of("package", "search", id, "--exact-match", "--prerelease", "--format", "json"),
		directory = directory,
		variables = arrays.of(("DOTNET_NOLOGO", "1")),
	)
	finished = catch(() { runner.run(command, "") })
		|> (#Ok(done)) { done }
		 & (#Error(_ : #NotStarted)) { refusals.refuse("dotnet was not found. Install it and make sure that it is on the path.") }
	@if(finished.status == 0, (), refusals.refuse("'dotnet package search' failed:\n" <> strings.trim(finished.output <> finished.errors)))
	found = catch(() { schemas.parse(answer, finished.output) })
		|> (#Ok(decoded)) { decoded }
		 & (#Error(_)) { refusals.refuse("'dotnet package search' wrote what is not its JSON:\n" <> strings.trim(finished.output)) }
	packages = arrays.flat_map(found.search_result, (one) { one.packages })
	problems = arrays.flat_map(found.search_result, (one) {
		options.to_array(one.problems) |> arrays.concat() |> arrays.map((said) { said.text })
	})
	// A source that fails could have newer versions, and restoring the project would fail on it as well.
	@if(arrays.is_empty(problems), (), refusals.refuse("Searching for '" <> id <> "' failed. " <> strings.join(problems, " ")))
	arrays.first(packages)
	|> (#None()) { refusals.refuse("No source of nuget.config has a package '" <> id <> "'.") }
	 & (#Some(first)) {
		#Found(id = first.id, versions = arrays.distinct(arrays.map(packages, (one) { one.version })))
	 }
}
