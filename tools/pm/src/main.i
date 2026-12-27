// SPDX-License-Identifier: GPL-3.0-or-later

// The package manager, which the command line 'i' runs for the commands of packages, such as 'i lock'.

(
	pm/commands/editing,
	pm/commands/listing,
	pm/commands/locking,
	pm/commands/upgrading,
	(#Refused) = pm/refusals,
	std/collections/arrays,
	data    = std/data/schema,
	options = std/options,
	std/rpc,
	std/rpc/cli,
)

given = @data.of((
	directory = data.default(data.string, ".") |> cli.positional |> data.describe("The directory of the project."),
))

refused = rpc.errors(@data.of[#Refused]())

project = data.default(data.string, ".") |> data.describe("The directory of the project.")

adding = @data.of((
	packages = data.array(data.string)
		|> data.min_items(1)
		|> cli.positional
		|> data.describe("NuGet packages, git repositories, directories, or packages of the toolchain, each with '@' and a version if you like."),
	project   = project,
	directory = data.optional(data.string) |> data.describe("The directory of the package in its git repository."),
))

removing = @data.of((
	packages = data.array(data.string)
		|> data.min_items(1)
		|> cli.positional
		|> data.describe("The names of the dependencies."),
	project = project,
))

updating = @data.of((
	packages = data.array(data.string)
		|> cli.positional
		|> data.describe("The dependencies to update, or all of them if none is named."),
	project = project,
))

upgrading_given = @data.of((
	version = data.default(data.string, "")
		|> cli.positional
		|> data.describe("The version to install, or the latest one if none is named."),
))

listing_given = @data.of((project = project))

asking = @data.of((
	package = data.string |> cli.positional |> data.describe("The name of a package."),
	project = project,
))

lock = rpc.mutation(
	"lock",
	given,
	data.nothing,
	refused,
	summary = "Chooses versions for what i.toml asks, records them in i.lock, and fetches them.",
)

fetch = rpc.mutation("fetch", given, data.nothing, refused, summary = "Fetches what i.lock records.")

add = rpc.mutation("add", adding, data.nothing, refused, summary = "Adds dependencies to i.toml, or changes them, and locks.")

remove = rpc.mutation("remove", removing, data.nothing, refused, summary = "Takes dependencies out of i.toml, and locks.")

update = rpc.mutation("update", updating, data.nothing, refused, summary = "Takes the newest versions that i.toml allows.")

list = rpc.query("list", listing_given, data.nothing, refused, summary = "Lists the packages that the build takes.")

why = rpc.query("why", asking, data.nothing, refused, summary = "Shows what brings a package into the build.")

upgrade = rpc.mutation("upgrade", upgrading_given, data.nothing, refused, summary = "Installs the latest version of i, or a given one.")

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
