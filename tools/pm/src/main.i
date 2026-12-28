// SPDX-License-Identifier: GPL-3.0-or-later

// The package manager, which the command line 'i' runs for the commands of packages, such as 'i lock'.

(
	pm/commands/editing,
	pm/commands/listing,
	pm/commands/locking,
	pm/commands/upgrading,
	(#Refused) = pm/refusals,
	std/collections/arrays,
	std/data/schemas,
	options = std/options,
	std/rpc,
	std/rpc/cli,
)

given = @schemas.of((
	directory = schemas.default(schemas.string, ".") |> cli.positional |> schemas.describe("The directory of the project."),
))

refused = rpc.errors(@schemas.of[#Refused]())

project = schemas.default(schemas.string, ".") |> schemas.describe("The directory of the project.")

adding = @schemas.of((
	packages = schemas.array(schemas.string)
		|> schemas.min_items(1)
		|> cli.positional
		|> schemas.describe("NuGet packages, git repositories, directories, or packages of the toolchain, each with '@' and a version if you like."),
	project   = project,
	directory = schemas.optional(schemas.string) |> schemas.describe("The directory of the package in its git repository."),
))

removing = @schemas.of((
	packages = schemas.array(schemas.string)
		|> schemas.min_items(1)
		|> cli.positional
		|> schemas.describe("The names of the dependencies."),
	project = project,
))

updating = @schemas.of((
	packages = schemas.array(schemas.string)
		|> cli.positional
		|> schemas.describe("The dependencies to update, or all of them if none is named."),
	project = project,
))

upgrading_given = @schemas.of((
	version = schemas.default(schemas.string, "")
		|> cli.positional
		|> schemas.describe("The version to install, or the latest one if none is named."),
))

listing_given = @schemas.of((project = project))

asking = @schemas.of((
	package = schemas.string |> cli.positional |> schemas.describe("The name of a package."),
	project = project,
))

lock = rpc.mutation(
	"lock",
	given,
	schemas.nothing,
	refused,
	summary = "Chooses versions for what i.toml asks, records them in i.lock, and fetches them.",
)

fetch = rpc.mutation("fetch", given, schemas.nothing, refused, summary = "Fetches what i.lock records.")

add = rpc.mutation("add", adding, schemas.nothing, refused, summary = "Adds dependencies to i.toml, or changes them, and locks.")

remove = rpc.mutation("remove", removing, schemas.nothing, refused, summary = "Takes dependencies out of i.toml, and locks.")

update = rpc.mutation("update", updating, schemas.nothing, refused, summary = "Takes the newest versions that i.toml allows.")

list = rpc.query("list", listing_given, schemas.nothing, refused, summary = "Lists the packages that the build takes.")

why = rpc.query("why", asking, schemas.nothing, refused, summary = "Shows what brings a package into the build.")

upgrade = rpc.mutation("upgrade", upgrading_given, schemas.nothing, refused, summary = "Installs the latest version of i, or a given one.")

main = () -> Int {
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
