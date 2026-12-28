// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(show) = std/core,
	std/data/schemas,
	std/data/strings,
	(raise) = std/failures,
	std/rpc,
	std/rpc/cli,
	console = (#Console) = std/system/console,
	process = (#Process) = std/system/process,
	std/testing,
)

(
	the_members_are_options_and_places,
	flags_short_names_and_lists,
	records_inside_add_their_names,
	wrong_arguments_say_what_is_wrong,
	an_error_of_the_procedure_ends_with_status_1,
	an_error_with_a_message_is_printed_as_the_message,
	help_explains_the_arguments,
	a_sequence_that_needs_elements_is_required,
	commands_are_the_procedures_by_their_names,
	completions_follow_from_the_description,
)

#Missing = (name = String)

greeting = @schemas.of((
	name  = cli.positional(schemas.string) |> schemas.describe("Whom to greet."),
	times = schemas.default(schemas.int |> schemas.minimum(1), 1) |> cli.short("n") |> schemas.describe("How often."),
	loud  = schemas.bool |> cli.short("l"),
	style = schemas.default(schemas.one_of("plain", "fancy"), "plain"),
	extra = schemas.array(schemas.string),
))

greet = rpc.mutation("greet", greeting, schemas.string, rpc.errors(@schemas.of[#Missing](), status = 404), summary = "Greets somebody.")

greeted = rpc.handle(greet, (input) {
	input.name == "nobody" |> (#True()) { raise(#Missing(name = input.name)) } & (#False()) { show(input) }
})

// Runs a command line with these arguments, and returns its status and what it wrote to each stream.
ran = (arguments : Array[String], line : () <- (#Console, #Process) -> Int) -> (Int, String, String) {
	captured = console.capture("", () { process.fixed(arguments, arrays.of(), line) })
	(captured.value, captured.output, captured.errors)
}

// Runs the command of 'greet' with these arguments.
on_greet = (..arguments : String) -> (Int, String, String) {
	ran(arrays.of(..arguments), () { cli.run(greeted) })
}

the_members_are_options_and_places = () {
	given = "(extra = arrays.of(), loud = #False(), name = \"Ada\", style = \"plain\", times = 1)\n"
	testing.equal(on_greet("Ada"), (0, given, ""))
	testing.equal(on_greet("--times=2", "Ada", "--style", "fancy").1, "(extra = arrays.of(), loud = #False(), name = \"Ada\", style = \"fancy\", times = 2)\n")
	// The last time that an option is given counts, and '--' ends the options.
	testing.equal(on_greet("-n", "2", "-n=3", "--", "--loud").1, "(extra = arrays.of(), loud = #False(), name = \"--loud\", style = \"plain\", times = 3)\n")
}

flags_short_names_and_lists = () {
	loud = (arguments : Array[String]) { strings.contains(ran(arguments, () { cli.run(greeted) }).1, "loud = #True()") }
	testing.equal(arrays.map(arrays.of(arrays.of("a", "--loud"), arrays.of("-l", "a"), arrays.of("a", "--loud", "--no-loud")), loud), arrays.of(#True(), #True(), #False()))
	testing.equal(on_greet("a", "--extra", "x,y", "--extra", "-5").1, "(extra = arrays.of(\"x,y\", \"-5\"), loud = #False(), name = \"a\", style = \"plain\", times = 1)\n")
}

records_inside_add_their_names = () {
	connect = rpc.query("connect", @schemas.of((database = @schemas.of((url = schemas.string, pool = schemas.optional(schemas.int))), tags = schemas.array(schemas.int))), schemas.anything)
	line = () { cli.run(rpc.handle(connect, (input) { show(input) })) }
	testing.equal(ran(arrays.of("--database-url", "db", "--tags", "1", "--tags", "2"), line).1, "(database = (pool = #None(), url = \"db\"), tags = arrays.of(1, 2))\n")
	testing.equal(ran(arrays.of(), line).2, "error: --database-url is required.\nUsage: connect [options]\nRun 'connect --help' for more.\n")
}

wrong_arguments_say_what_is_wrong = () {
	first = (..arguments : String) { strings.lines(ran(arrays.of(..arguments), () { cli.run(greeted) }).2) }
	wrong = (..arguments : String) { (on_greet(..arguments).0, arrays.at(first(..arguments), 0)) }
	testing.equal(wrong(), (2, "error: <name> is required."))
	testing.equal(wrong("a", "--times", "x"), (2, "error: --times: Expected an integer, but found a string."))
	testing.equal(wrong("a", "--times", "0"), (2, "error: --times: Expected at least 1."))
	testing.equal(wrong("a", "--style", "loud"), (2, "error: --style: Expected one of \"plain\", \"fancy\"."))
	testing.equal(wrong("a", "--colour"), (2, "error: Unknown option '--colour'."))
	testing.equal(wrong("a", "b"), (2, "error: Unexpected argument 'b'."))
	testing.equal(wrong("a", "--times"), (2, "error: Option '--times' needs a value."))
	testing.equal(wrong("a", "--no-loud=1"), (2, "error: Option '--no-loud' takes no value."))
	testing.equal(on_greet("a", "--colour").2, "error: Unknown option '--colour'.\nUsage: greet [options] <name>\nRun 'greet --help' for more.\n")
}

an_error_of_the_procedure_ends_with_status_1 = () {
	testing.equal(on_greet("nobody"), (1, "", "error: #Missing(name = \"nobody\")\n"))
}

#Closed = (message = String)

closing = rpc.mutation("open", @schemas.of(()), schemas.nothing, rpc.errors(@schemas.of[#Closed](), status = 423))

an_error_with_a_message_is_printed_as_the_message = () {
	shut = rpc.handle(closing, (_) { raise(#Closed(message = "The library is closed on Sundays.")) })
	testing.equal(ran(arrays.of(), () { cli.run(shut) }), (1, "", "error: The library is closed on Sundays.\n"))
}

help_explains_the_arguments = () {
	expected = strings.join(arrays.of(
		"Greets somebody.",
		"",
		"Usage: greet [options] <name>",
		"",
		"Arguments:",
		"  <name>  Whom to greet. (required)",
		"",
		"Options:",
		"  -n, --times <int>          How often. (default: 1)",
		"  -l, --loud",
		"      --style <plain|fancy>  (default: plain)",
		"      --extra <text>",
		"  -h, --help                 Shows this help.",
		"",
	), "\n")
	testing.equal(on_greet("--help"), (0, expected, ""))
	testing.equal(on_greet("a", "-h"), (0, expected, ""))
}

commands_are_the_procedures_by_their_names = () {
	add = rpc.mutation("remote.add", @schemas.of((url = cli.positional(schemas.string))), schemas.nothing, summary = "Adds a remote.")
	remove = rpc.mutation("remote.remove", @schemas.of((url = cli.positional(schemas.string))), schemas.nothing, summary = "Removes a remote.")
	count = rpc.query("count", schemas.nothing, schemas.int, summary = "Counts.")
	line = () {
		cli.commands("tool", "Keeps remotes.", arrays.of(
			rpc.handle(add, (_) { () }),
			rpc.handle(remove, (_) { () }),
			rpc.handle(count, (_) { 2 }),
		))
	}
	on = (..arguments : String) { ran(arrays.of(..arguments), line) }
	testing.equal(on("count"), (0, "2\n", ""))
	testing.equal(on("remote", "add", "x"), (0, "", ""))
	testing.equal(on("remote", "add").2, "error: <url> is required.\nUsage: tool remote add [options] <url>\nRun 'tool remote add --help' for more.\n")
	listing = "Keeps remotes.\n\nUsage: tool <command> [options]\n\nCommands:\n  remote add     Adds a remote.\n  remote remove  Removes a remote.\n  count          Counts.\n\nRun 'tool <command> --help' for the options of a command.\n"
	testing.equal(on(), (2, "", listing))
	testing.equal(on("--help"), (0, listing, ""))
	testing.check(strings.contains(on("remote", "--help").1, "Usage: tool remote <command> [options]\n\nCommands:\n  add     Adds a remote.\n  remove  Removes a remote.\n"), "A group lists its commands.")
	testing.equal(on("remot", "add").2, "error: Unknown command 'remot'.\nUsage: tool <command>\nRun 'tool --help' for more.\n")
	testing.equal(arrays.at(strings.lines(on("remote", "drop").2), 0), "error: Unknown command 'remote drop'.")
}

completions_follow_from_the_description = () {
	bash = on_greet("--completions", "bash").1
	testing.check(strings.contains(bash, "complete -o default -F _greet greet\n"), "The function is registered.")
	testing.check(strings.contains(bash, "--style) COMPREPLY=($(compgen -W \"plain fancy\" -- \"$current\")); return;;"), "Choices complete a value.")
	testing.check(strings.contains(bash, "compgen -W \"--times --loud --style --extra --help\""), "The options complete.")
	testing.check(strings.starts_with(on_greet("--completions=zsh").1, "autoload -U +X bashcompinit && bashcompinit\n"), "zsh reads the script of bash.")
	testing.check(strings.contains(on_greet("--completions", "fish").1, "complete -c greet -s n -l times -r -d 'How often.'\n"), "fish has an entry for each option.")
	testing.equal(on_greet("--completions", "tcsh").0, 2)
}

a_sequence_that_needs_elements_is_required = () {
	names = schemas.array(schemas.string) |> schemas.min_items(1) |> cli.positional
	gather = rpc.mutation("gather", @schemas.of((names = names)), schemas.nothing)
	usage = ran(arrays.of(), () { cli.run(rpc.handle(gather, (_) { () })) }).2
	testing.equal(arrays.at(strings.lines(usage), 1), "Usage: gather [options] <names>...")
}
