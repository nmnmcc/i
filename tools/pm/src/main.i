// SPDX-License-Identifier: GPL-3.0-or-later

// The package manager, which the command line 'i' runs for the commands of packages, such as 'i lock'.

(
	pm/commands/locking,
	(#Refused) = pm/refusals,
	std/collections/arrays,
	data = std/data/schema,
	std/rpc,
	std/rpc/cli,
)

given = @data.of((
	directory = data.default(data.string, ".") |> cli.positional |> data.describe("The directory of the project."),
))

refused = rpc.errors(@data.of[#Refused]())

lock = rpc.mutation(
	"lock",
	given,
	data.nothing,
	refused,
	summary = "Chooses versions for what i.toml asks, records them in i.lock, and fetches them.",
)

fetch = rpc.mutation("fetch", given, data.nothing, refused, summary = "Fetches what i.lock records.")

main = () -> Int {
	cli.commands("i", "Manages the packages of a project.", arrays.of(
		rpc.handle(lock, (input) { locking.lock(input.directory) }),
		rpc.handle(fetch, (input) { locking.fetch(input.directory) }),
	))
}
