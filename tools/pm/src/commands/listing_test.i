// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/commands/listing,
	(#Refused) = pm/refusals,
	std/collections/arrays,
	std/data/strings,
	(catch) = std/failures,
	(#Error, #Ok) = std/results,
	files = std/system/files,
	std/testing,
)

(
	a_build_lists_what_it_takes_and_why,
)

hash = () -> String { strings.repeat("1", 64) }

lock = () -> String {
	strings.join(arrays.of(
		"version = 1",
		"",
		"[[package]]",
		"name = \"colors\"",
		"git = \"https://example.com/colors\"",
		"version = \"1.2.0\"",
		"commit = \"" <> strings.repeat("1", 40) <> "\"",
		"hash = \"sha256:" <> hash() <> "\"",
		"",
	), "\n")
}

assets = "{\"targets\": {\"net11.0\": {\"Lib.Json/2.0.0\": {\"type\": \"package\", \"dependencies\": {\"Base\": \"1.0.0\"}}, \"Base/1.0.0\": {\"type\": \"package\"}}}}"

a_build_lists_what_it_takes_and_why = () {
	given = arrays.of[(String, files.Contents)](
		("app/i.toml", "name = \"app\"\n\n[dependencies]\ncolors = { git = \"https://example.com/colors\", version = \"^1.0.0\" }\ntools = { toolchain = true }\nlib = { path = \"../lib\" }\n\"Lib.Json\" = \"^2.0.0\"\n"),
		("app/i.lock", lock()),
		("app/obj/project.assets.json", assets),
		("cache/colors-" <> hash() <> "/i.toml", "name = \"colors\"\n\n[dependencies]\n\"Base\" = \"1.0.0\"\n"),
		("lib/i.toml", "name = \"lib\"\n\n[dependencies]\ncolors = { git = \"https://example.com/colors\", version = \"^1.0.0\" }\n"),
		("pkgs/tools/i.toml", "name = \"tools\"\n"),
	)
	answered = files.memory(given, () {
		catch(() {
			found = listing.graph("app", "cache", "pkgs")
			(listing.listed(found), listing.chains(found, "base"), listing.chains(found, "colors"))
		})
	})
	answered.value
	|> (#Error(#Refused(message = message))) { testing.equal(message, "") }
	 & (#Ok((listed, base, colors))) {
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
}
