// SPDX-License-Identifier: GPL-3.0-or-later

// The package manager, which the command line 'i' runs for the commands of packages, such as 'i lock'.

(
	pm/commands/editing,
	pm/commands/listing,
	pm/commands/locking,
	pm/commands/upgrading,
	pm/refusals,
	std/rpc/cli,
)

directory_input = @schemas.of((
	directory = schemas.default(schemas.string, ".") |> cli.positional |> schemas.describe("The directory of the project."),
))

refused = rpc.errors(@schemas.of[refusals.#Refused]())

project = schemas.default(schemas.string, ".") |> schemas.describe("The directory of the project.")

add_input = @schemas.of((
	packages = schemas.array(schemas.string)
		|> schemas.min_items(1)
		|> cli.positional
		|> schemas.describe("Git repositories, directories or packages of the toolchain. Use '@' to select a version."),
	project   = project,
	directory = schemas.optional(schemas.string) |> schemas.describe("The directory of the package in its git repository."),
))

remove_input = @schemas.of((
	packages = schemas.array(schemas.string)
		|> schemas.min_items(1)
		|> cli.positional
		|> schemas.describe("The names of the dependencies."),
	project = project,
))

update_input = @schemas.of((
	packages = schemas.array(schemas.string)
		|> cli.positional
		|> schemas.describe("The dependencies to update, or all of them if none is named."),
	project = project,
))

upgrade_input = @schemas.of((
	version = schemas.optional(schemas.string)
		|> cli.positional
		|> schemas.describe("The version to install, or the latest one if none is named."),
))

list_input = @schemas.of((project = project))

why_input = @schemas.of((
	package = schemas.string |> cli.positional |> schemas.describe("The name of a package."),
	project = project,
))

lock = rpc.mutation(
	"lock",
	directory_input,
	schemas.nothing,
	refused,
	summary = "Chooses versions for what i.toml asks, records them in i.lock, and fetches them.",
)

fetch = rpc.mutation("fetch", directory_input, schemas.nothing, refused, summary = "Fetches what i.lock records.")

add = rpc.mutation(
	"add",
	add_input,
	schemas.nothing,
	refused,
	summary = "Adds dependencies to i.toml, or changes them, and locks.",
)

remove = rpc.mutation("remove", remove_input, schemas.nothing, refused, summary = "Takes dependencies out of i.toml, and locks.")

update = rpc.mutation("update", update_input, schemas.nothing, refused, summary = "Takes the newest versions that i.toml allows.")

list = rpc.query("list", list_input, schemas.nothing, refused, summary = "Lists the packages that the build takes.")

why = rpc.query("why", why_input, schemas.nothing, refused, summary = "Shows what brings a package into the build.")

upgrade = rpc.mutation(
	"upgrade",
	upgrade_input,
	schemas.nothing,
	refused,
	summary = "Installs the latest version of i, or a given one.",
)

commands = () -> Int {
	cli.commands("i", "Manages the packages of a project.", arrays.of(
		rpc.handle(lock, (input) { locking.lock(input.directory) }),
		rpc.handle(fetch, (input) { locking.fetch(input.directory) }),
		rpc.handle(add, (input) { editing.run_add(input.project, input.packages, options.default_value(input.directory, "")) }),
		rpc.handle(remove, (input) { editing.run_remove(input.project, input.packages) }),
		rpc.handle(update, (input) { editing.run_update(input.project, input.packages) }),
		rpc.handle(list, (input) { listing.run_list(input.project) }),
		rpc.handle(why, (input) { listing.run_why(input.project, input.package) }),
		rpc.handle(upgrade, (input) { upgrading.run_upgrade(input.version) }),
	))
}

main = () <- (process : #Process) -> Int {
	args = process.arguments()
	@if(arrays.first(args) == #Some("--sources") && arrays.length(args) == 2, {
		catch(() { listing.packages(arrays.at(args, 1)) })
		|> (#Ok(_)) { 0 }
		 & (#Error(refusals.#Refused(message))) {
			print(message)
			1
		 }
	}, commands())
}
