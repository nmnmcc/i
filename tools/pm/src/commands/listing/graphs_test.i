// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/commands/listing/graphs,
	(#Refused) = pm/refusals,
)

(
	a_build_lists_what_it_takes_and_why,
	a_build_that_cannot_be_listed_is_refused,
)

digest = strings.repeat("1", 64)

lock_text = strings.join(arrays.of(
	"version = 1",
	"",
	"[[package]]",
	"name = \"colors\"",
	"git = \"https://example.com/colors\"",
	"version = \"1.2.0\"",
	"commit = \"" <> strings.repeat("1", 40) <> "\"",
	"hash = \"sha256:" <> digest <> "\"",
	"",
), "\n")

assets = "{\"targets\": {\"net11.0\": {\"Lib.Json/2.0.0\": {\"type\": \"package\", \"dependencies\": {\"Base\": \"1.0.0\"}}, \"Base/1.0.0\": {\"type\": \"package\"}}}}"

// The project 'app', which takes a package of every kind, its lock, and what NuGet restored.
project = arrays.of[(String, files.Contents)](
	("app/i.toml", "name = \"app\"\n\n[dependencies]\ncolors = { git = \"https://example.com/colors\", version = \"^1.0.0\" }\ntools = { toolchain = true }\nlib = { path = \"../lib\" }\n\"Lib.Json\" = \"^2.0.0\"\n"),
	("app/i.lock", lock_text),
	("app/obj/project.assets.json", assets),
	("cache/colors-" <> digest <> "/i.toml", "name = \"colors\"\n\n[dependencies]\n\"Base\" = \"1.0.0\"\n"),
	("lib/i.toml", "name = \"lib\"\n\n[dependencies]\ncolors = { git = \"https://example.com/colors\", version = \"^1.0.0\" }\n"),
	("pkgs/tools/i.toml", "name = \"tools\"\n"),
)

a_build_lists_what_it_takes_and_why = () {
	answered = files.memory(project, () {
		build = graphs.graph("app", "cache", "pkgs")
		(graphs.listed(build), graphs.chains(build, "base"), graphs.chains(build, "colors"))
	})
	(listed, base, colors) = answered.value
	testing.equal(listed, arrays.of(
		"Base 1.0.0      NuGet (through Lib.Json)",
		"colors 1.2.0    git https://example.com/colors",
		"lib             directory ../lib",
		"Lib.Json 2.0.0  NuGet",
		"tools           toolchain",
	))
	testing.equal(base, arrays.of("app -> colors 1.2.0 -> Base 1.0.0", "app -> lib -> colors 1.2.0 -> Base 1.0.0", "app -> Lib.Json 2.0.0 -> Base 1.0.0"))
	testing.equal(colors, arrays.of("app -> colors 1.2.0", "app -> lib -> colors 1.2.0"))
}

a_build_that_cannot_be_listed_is_refused = () {
	manifest = "name = \"app\"\n[dependencies]\ncolors = { git = \"https://example.com/colors\", version = \"1.0.0\" }\n"
	graphed = (given : Array[(String, files.Contents)]) {
		files.memory(given, () { testing.raises(() { graphs.graph("app", "cache", "pkgs") }) }).value
	}
	testing.equal(
		graphed(arrays.of(("app/i.toml", manifest))),
		#Refused(message = "'i.lock' does not record 'colors'. Run 'i lock'."),
	)
	garbled = arrays.of[(String, files.Contents)](("app/i.toml", "name = \"app\"\n"), ("app/obj/project.assets.json", "{"))
	testing.contains(graphed(garbled).message, "'app/obj/project.assets.json' is not valid JSON: ")
}
