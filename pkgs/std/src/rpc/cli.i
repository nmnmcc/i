// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The command line of a program, from the procedures of 'std/rpc' that it offers. The input of a procedure is the
// arguments of a command, and its schema makes the parser, the help, the messages about what is wrong, and the
// completions of the shell:
//
//     greet = rpc.mutation("greet", @schemas.of((
//         name  = cli.positional(schemas.string) |> schemas.describe("Whom to greet."),
//         times = schemas.default(schemas.int, 1) |> cli.short("n"),
//     )), schemas.nothing, summary = "Greets somebody.")
//
//     hello = (input : (name = String, times = Int)) <- (console : #Console) -> () { ... }
//
//     main = () -> Int { cli.run(rpc.handle(greet, hello)) }
//
// 'run' makes a program of one procedure, and 'commands' one with a command for each procedure, whose names '.' groups,
// as 'remote.add' for 'tool remote add'. A member is the option '--member-name', with '-' for '_', and takes a value,
// as in '--port 80' or '--port=80'; a 'bool' is a flag, which '--no-name' sets to false; a sequence takes the option
// once for each element; a member of a record inside adds its name, as in '--database-url'; and what 'positional' marks
// is given without a name, in the order of the members. '--' ends the options.
//
// The program prints what the procedure returns, or each item of a subscription, as JSON, and a string as it is. The
// status is 0, 1 if the procedure raises one of its errors, and 2 if the arguments are wrong, as for the commands of Go.
// An error that has a member 'message', a string for a person to read, is printed as that message alone.
// '--help' explains a command, and '--completions bash', 'zsh', or 'fish' writes what the shell needs to complete it.

(
	std/collections/arrays,
	maps = (#Map) = std/collections/maps,
	(if, not) = std/core,
	json = (Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch) = std/failures,
	options = (#None, #Some, Option) = std/options,
	(#Error, #Ok, Result) = std/results,
	rpc = (#About, #Failed, #Handler) = std/rpc,
	(#Console) = std/system/console,
	(#Process) = std/system/process,
)

(
	run,
	commands,
	positional,
	short,
)

// A schema whose value is given by its place on the command line, without a name, in the order of the members of the
// input.
positional = [A](schema : schemas.#Schema[A]) -> schemas.#Schema[A] { schemas.keyword(schema, "x-positional", #True()) }

// A schema whose value can also be given after a name of one letter, as in '-v' or '-n 3'.
short = [A](schema : schemas.#Schema[A], letter : String) -> schemas.#Schema[A] {
	strings.length(letter) == 1
	|> (#True()) { schemas.keyword(schema, "x-short", letter) }
	 & (#False()) { panic("cli.short: '" <> letter <> "' is not one letter.") }
}

// Runs the procedure of 'handler' with the arguments of the program, and returns the status to end with.
run = [N](handler : #Handler[(..N)]) <- (_ : #Console, process : #Process) -> Int {
	arguments = process.arguments()
	name = handler.about.name
	script_of(name, arrays.of((arrays.of[String](), handler.about)), arguments)
	|> (#Some(status)) { status() }
	 & (#None()) { execute(handler, name, arguments) }
}

// Runs the command that the arguments of the program name with the rest of them, and returns the status to end with.
// 'name' and 'summary' are those of the program.
commands = [N](name : String, summary : String, handlers : Array[#Handler[(..N)]]) <- (
	_       : #Console,
	process : #Process,
) -> Int {
	_ = rpc.by_name(handlers)
	known = arrays.map(handlers, (handler : #Handler[(..N)]) -> (Array[String], #Handler[(..N)]) {
		(strings.split(handler.about.name, "."), handler)
	})
	arguments = process.arguments()
	described = arrays.map(known, ((path : Array[String], handler : #Handler[(..N)])) -> (Array[String], #About) {
		(path, handler.about)
	})
	script_of(name, described, arguments)
	|> (#Some(status)) { status() }
	 & (#None()) {
		words = arrays.take_while(arguments, (argument : String) { not(strings.starts_with(argument, "-")) })
		// The command whose name the arguments begin with, and the longest of them if there are several.
		found = arrays.fold(known, #None(), (
			best : Option[(Array[String], #Handler[(..N)])],
			(path : Array[String], handler : #Handler[(..N)]),
		) -> Option[(Array[String], #Handler[(..N)])] {
			longer = best |> (#Some((other, _))) { arrays.length(path) > arrays.length(other) } & (#None()) { #True() }
			@if(is_prefix(path, words) && longer, #Some((path, handler)), best)
		})
		found
		|> (#Some((path, handler))) {
			execute(handler, name <> " " <> strings.join(path, " "), arrays.skip(arguments, arrays.length(path)))
		}
		 & (#None()) { group(name, summary, described, words, arguments) }
	 }
}

// What follows a group of commands, or nothing: the commands under it, and their summaries.
group = (
	name      : String,
	summary   : String,
	described : Array[(Array[String], #About)],
	words     : Array[String],
	arguments : Array[String],
) <- (console : #Console) -> Int {
	under = arrays.filter(described, ((path : Array[String], _ : #About)) { is_prefix(words, path) })
	program = strings.join(arrays.append(arrays.of(name), words), " ")
	arrays.is_empty(under)
	|> (#True()) {
		// Up to the first word that leads nowhere.
		known = arrays.take_while(arrays.range(1, arrays.length(words) + 1), (length : Int) {
			arrays.exists(described, ((path : Array[String], _ : #About)) { is_prefix(arrays.take(words, length), path) })
		})
		unknown = strings.join(arrays.take(words, arrays.length(known) + 1), " ")
		wrong(name, "Usage: " <> name <> " <command>", "Unknown command '" <> unknown <> "'.")
	}
	 & (#False()) {
		rows = arrays.map(under, ((path : Array[String], about : #About)) -> (String, String) {
			(strings.join(arrays.skip(path, arrays.length(words)), " "), about.summary)
		})
		text = sections(arrays.of(
			summary,
			"Usage: " <> program <> " <command> [options]",
			"Commands:\n" <> table(rows),
			"Run '" <> program <> " <command> --help' for the options of a command.",
		))
		asks = arrays.contains(arguments, "--help") || arrays.contains(arguments, "-h")
		asks
		|> (#True()) {
			console.write(text)
			0
		}
		 & (#False()) {
			console.write_error(text)
			2
		 }
	 }
}

is_prefix = (start : Array[String], of : Array[String]) -> Bool {
	arrays.length(start) <= arrays.length(of) && arrays.take(of, arrays.length(start)) == start
}

// ---- One command ----

// What the command line knows of a member of the input.
#Parameter = (
	// The names of the members that lead to it. The input of a procedure that is not a record has none.
	path = Array[String],
	// The long name of the option, without '--'.
	name   = String,
	letter = Option[String],
	// Whether it is a flag, takes one value, or one for each element of a sequence.
	takes      = "flag" | "value" | "many",
	positional = Bool,
	// The shape of one value.
	shape       = schemas.Shape,
	description = String,
	default     = Option[Json],
	required    = Bool,
	// Whether it is a sequence that needs at least one element.
	needed = Bool,
)

// The parameters of an input. One that is not a record is the only argument.
parameters_of = (input : schemas.Shape) -> Array[#Parameter] {
	schemas.members(input)
	|> (#Some(members)) { of_members(members, arrays.of(), #False()) }
	 & (#None()) { arrays.of(#Parameter(..parameter(arrays.of(), input, #False()), name = "value", positional = #True())) }
}

of_members = (members : Array[(String, schemas.Shape)], prefix : Array[String], inside_optional : Bool) -> Array[#Parameter] {
	arrays.flat_map(members, ((name : String, shape : schemas.Shape)) -> Array[#Parameter] {
		path = arrays.append(prefix, arrays.of(name))
		found = unwrap(shape)
		found.shape
		|> (schemas.#Object(inner)) {
			of_members(inner, path, inside_optional || found.optional || options.is_some(found.default))
		}
		 & (_) { arrays.of(parameter(path, shape, inside_optional)) }
	})
}

parameter = (path : Array[String], shape : schemas.Shape, optional : Bool) -> #Parameter {
	found = unwrap(shape)
	(one, takes) = found.shape
		|> (schemas.#Sequence(element)) { (unwrap(element).shape, "many") }
		 & (schemas.#Boolean()) { (found.shape, "flag") }
		 & (_) { (found.shape, "value") }
	#Parameter(
		path        = path,
		name        = strings.join(arrays.map(path, (part : String) { strings.replace(part, "_", "-") }), "-"),
		letter      = found.letter,
		takes       = takes,
		positional  = found.positional,
		shape       = one,
		description = found.description,
		default     = found.default,
		required    = not(optional || found.optional || options.is_some(found.default)),
		needed      = found.needed,
	)
}

// A shape without what is noted on it, with the notes that the command line reads.
#Unwrapped = (
	shape       = schemas.Shape,
	description = String,
	default     = Option[Json],
	letter      = Option[String],
	positional  = Bool,
	optional    = Bool,
	needed      = Bool,
)

unwrap = (shape : schemas.Shape) -> #Unwrapped {
	shape
	|> (schemas.#Noted(inner, note)) {
		found = unwrap(inner)
		note
		|> (schemas.#Description(text)) { #Unwrapped(..found, description = text) }
		 & (schemas.#Default(value)) { #Unwrapped(..found, default = #Some(value)) }
		 & (schemas.#Keyword("x-short", letter : String)) { #Unwrapped(..found, letter = #Some(letter)) }
		 & (schemas.#Keyword("x-positional", _)) { #Unwrapped(..found, positional = #True()) }
		 & (schemas.#MinItems(count)) { #Unwrapped(..found, needed = found.needed || count > 0) }
		 & (_) { found }
	}
	 & (schemas.#Nullable(inner)) { #Unwrapped(..unwrap(inner), optional = #True()) }
	 & (schemas.#Named(_, _, inner)) { unwrap(inner) }
	 & (_) {
		#Unwrapped(
			shape       = shape,
			description = "",
			default     = #None(),
			letter      = #None(),
			positional  = #False(),
			optional    = #False(),
			needed      = #False(),
		)
	 }
}

// Runs one command with its arguments. 'program' is how it is called.
execute = [N](handler : #Handler[(..N)], program : String, arguments : Array[String]) <- (console : #Console) -> Int {
	about = handler.about
	parameters = parameters_of(about.input)
	usage = usage_of(program, parameters)
	read(parameters, arguments, 0, #Given(values = maps.empty(), loose = arrays.of()))
	|> (#Help()) {
		console.write(help(about.summary, usage, parameters))
		0
	}
	 & (#Wrong(message)) { wrong(program, usage, message) }
	 & (collected : #Given) {
		place(parameters, collected)
		|> (#Error(message)) { wrong(program, usage, message) }
		 & (#Ok(values)) {
			catch(() { handler.accept(input_of(about.input, parameters, values)) })
			|> (#Error(schemas.#Invalid(issues))) {
				problems = arrays.map(issues, (issue : schemas.#Issue) { problem(parameters, issue) })
				wrong(program, usage, strings.join(problems, "\nerror: "))
			}
			 & (#Ok(work)) { answer(about.output, work) }
		 }
	 }
}

// Does the work of a procedure, and writes what it answers.
answer = [N](output : schemas.Shape, work : ((Json) -> ()) <- (..N, #Fail[#Failed]) -> ()) <- (console : #Console) -> Int {
	silent = schemas.members(output) |> (#Some(members)) { arrays.is_empty(members) } & (#None()) { #False() }
	catch(() {
		work((value : Json) {
			@if(silent, (), console.write(written(value) <> "\n"))
		})
	})
	|> (#Ok(_)) { 0 }
	 & (#Error(#Failed(message = message, error = error, ..))) {
		told = json.get(error, "message") |> (#Some(text : String)) { text } & (_) { message }
		console.write_error("error: " <> told <> "\n")
		1
	 }
}

written = (value : Json) -> String { value |> (text : String) { text } & (other) { json.stringify(other) } }

wrong = (program : String, usage : String, message : String) <- (console : #Console) -> Int {
	console.write_error("error: " <> message <> "\n" <> usage <> "\nRun '" <> program <> " --help' for more.\n")
	2
}

// ---- Reading arguments ----

// The texts that the arguments give to each parameter, by its place among them, and those without a name.
#Given = (values = #Map[Int, Array[String]], loose = Array[String])
#Help = ()
#Wrong = (String)

read = (parameters : Array[#Parameter], arguments : Array[String], at : Int, collected : #Given) -> #Given | #Help | #Wrong {
	at >= arrays.length(arguments)
	|> (#True()) { collected }
	 & (#False()) {
		argument = arrays.at(arguments, at)
		argument
		|> ("--") { #Given(..collected, loose = arrays.concat(arrays.of(collected.loose, arrays.skip(arguments, at + 1)))) }
		 & (_) {
			strings.starts_with(argument, "-") && argument != "-" && not(is_number(argument))
			|> (#True()) { option(parameters, arguments, at, argument, collected) }
			 & (#False()) {
				read(parameters, arguments, at + 1, #Given(..collected, loose = arrays.append(collected.loose, arrays.of(argument))))
			 }
		 }
	 }
}

// An argument that names an option.
option = (
	parameters : Array[#Parameter],
	arguments  : Array[String],
	at         : Int,
	argument   : String,
	collected  : #Given,
) -> #Given | #Help | #Wrong {
	(written, attached) = strings.index_of(argument, "=")
		|> (#Some(equals)) { (strings.slice(argument, 0, equals), #Some(strings.skip(argument, equals + 1))) }
		 & (#None()) { (argument, #None()) }
	add = (index : Int, value : String) -> #Given {
		values = arrays.append(maps.get_or(collected.values, index, arrays.of()), arrays.of(value))
		#Given(..collected, values = maps.insert(collected.values, index, values))
	}
	find(parameters, written)
	|> (#None()) {
		written == "--help" || written == "-h"
		|> (#True()) { #Help() }
		 & (#False()) { #Wrong("Unknown option '" <> written <> "'.") }
	}
	 & (#Some((index, found, negated))) {
		(found.takes, attached)
		|> (("flag", #None())) { read(parameters, arguments, at + 1, add(index, @if(negated, "false", "true"))) }
		 & (("flag", #Some(value))) {
			negated
			|> (#True()) { #Wrong("Option '" <> written <> "' takes no value.") }
			 & (#False()) { read(parameters, arguments, at + 1, add(index, value)) }
		 }
		 & ((_, #Some(value))) { read(parameters, arguments, at + 1, add(index, value)) }
		 & (_) {
			at + 1 < arrays.length(arguments)
			|> (#True()) { read(parameters, arguments, at + 2, add(index, arrays.at(arguments, at + 1))) }
			 & (#False()) { #Wrong("Option '" <> written <> "' needs a value.") }
		 }
	 }
}

// The parameter that a name stands for, with its place, and whether '--no-' negates it.
find = (parameters : Array[#Parameter], written : String) -> Option[(Int, #Parameter, Bool)] {
	named = (matches : (#Parameter) -> Bool, negated : Bool) -> Option[(Int, #Parameter, Bool)] {
		arrays.find_index(parameters, (one : #Parameter) { not(one.positional) && matches(one) })
		|> options.map((index : Int) { (index, arrays.at(parameters, index), negated) })
	}
	strings.starts_with(written, "--")
	|> (#True()) {
		name = strings.skip(written, 2)
		named((one : #Parameter) { one.name == name }, #False())
		|> (#Some(found)) { #Some(found) }
		 & (#None()) { named((one : #Parameter) { one.takes == "flag" && "no-" <> one.name == name }, #True()) }
	}
	 & (#False()) { named((one : #Parameter) { one.letter == #Some(strings.skip(written, 1)) }, #False()) }
}

is_number = (text : String) -> Bool { strings.parse_float(text) |> (#Some(_)) { #True() } & (#None()) { #False() } }

// Gives the arguments without a name to the positional parameters, in their order. A sequence takes the rest.
place = (parameters : Array[#Parameter], collected : #Given) -> Result[#Map[Int, Array[String]], String] {
	positions = arrays.filter(arrays.range(0, arrays.length(parameters)), (index : Int) {
		arrays.at(parameters, index).positional
	})
	assign(parameters, positions, collected.loose, collected.values)
}

assign = (
	parameters : Array[#Parameter],
	positions  : Array[Int],
	loose      : Array[String],
	values     : #Map[Int, Array[String]],
) -> Result[#Map[Int, Array[String]], String] {
	(arrays.first(loose), arrays.first(positions))
	|> ((#None(), _)) { #Ok(values) }
	 & ((#Some(argument), #None())) { #Error("Unexpected argument '" <> argument <> "'.") }
	 & ((_, #Some(index))) {
		count = @if(arrays.at(parameters, index).takes == "many", arrays.length(loose), 1)
		taken = maps.insert(values, index, arrays.take(loose, count))
		assign(parameters, arrays.skip(positions, 1), arrays.skip(loose, count), taken)
	 }
}

// The input of the procedure, as JSON, from the texts of its parameters.
input_of = (shape : schemas.Shape, parameters : Array[#Parameter], values : #Map[Int, Array[String]]) -> Json {
	schemas.members(shape)
	|> (#None()) { converted(arrays.at(parameters, 0), maps.get(values, 0)) |> options.default_value(json.#Null()) }
	 & (#Some(members)) {
		arrays.fold(arrays.range(0, arrays.length(parameters)), records(members), (found : #Map[String, Json], index : Int) {
			one = arrays.at(parameters, index)
			converted(one, maps.get(values, index))
			|> (#Some(value)) { put(found, one.path, value) }
			 & (#None()) { found }
		})
	 }
}

// The records inside the input that must be there, even without any of their members, so that each missing one is
// reported.
records = (members : Array[(String, schemas.Shape)]) -> #Map[String, Json] {
	arrays.fold(members, maps.empty(), (found : #Map[String, Json], (name : String, shape : schemas.Shape)) {
		unwrapped = unwrap(shape)
		unwrapped.shape
		|> (schemas.#Object(inner) ? not(unwrapped.optional || options.is_some(unwrapped.default))) {
			maps.insert(found, name, records(inner))
		}
		 & (_) { found }
	})
}

put = (object : #Map[String, Json], path : Array[String], value : Json) -> #Map[String, Json] {
	name = arrays.at(path, 0)
	arrays.length(path) == 1
	|> (#True()) { maps.insert(object, name, value) }
	 & (#False()) {
		inner = maps.get(object, name) |> (#Some(found : #Map[String, Json])) { found } & (_) { maps.empty() }
		maps.insert(object, name, put(inner, arrays.skip(path, 1), value))
	 }
}

// A flag that is not given is false, and a sequence that is not given is empty, unless the schema says otherwise.
converted = (one : #Parameter, texts : Option[Array[String]]) -> Option[Json] {
	texts
	|> (#Some(texts)) {
		one.takes
		|> ("many") { #Some(arrays.map(texts, (text : String) -> Json { schemas.from_text(one.shape, text) })) }
		 & (_) { #Some(schemas.from_text(one.shape, arrays.at(texts, arrays.length(texts) - 1))) }
	}
	 & (#None()) {
		(one.required, one.takes)
		|> ((#True(), "flag")) { #Some(#False()) }
		 & ((#True(), "many")) { #Some(arrays.of()) }
		 & (_) { #None() }
	 }
}

// What is wrong, by the names of the command line rather than the places in the data.
problem = (parameters : Array[#Parameter], issue : schemas.#Issue) -> String {
	arrays.find(parameters, (one : #Parameter) {
		place = strings.join(arrays.concat(arrays.of(arrays.of("$"), one.path)), ".")
		issue.path == place || strings.starts_with(issue.path, place <> "[") || strings.starts_with(issue.path, place <> ".")
	})
	|> (#Some(one)) {
		name = shown(one)
		issue.message == "This member is required."
		|> (#True()) { name <> " is required." }
		 & (#False()) { name <> ": " <> issue.message }
	}
	 & (#None()) { issue.path <> ": " <> issue.message }
}

// ---- Help ----

shown = (one : #Parameter) -> String { @if(one.positional, "<" <> one.name <> ">", "--" <> one.name) }

usage_of = (program : String, parameters : Array[#Parameter]) -> String {
	places = arrays.choose(parameters, (one : #Parameter) -> Option[String] {
		word = "<" <> one.name <> ">" <> @if(one.takes == "many", "...", "")
		given = one.required && { one.takes != "many" || one.needed }
		@if(one.positional, #Some(@if(given, word, "[" <> word <> "]")), #None())
	})
	"Usage: " <> strings.join(arrays.concat(arrays.of(arrays.of(program, "[options]"), places)), " ")
}

help = (summary : String, usage : String, parameters : Array[#Parameter]) -> String {
	(places, named) = arrays.partition(parameters, (one : #Parameter) { one.positional })
	arguments = arrays.map(places, (one : #Parameter) -> (String, String) { (shown(one), explained(one)) })
	options = arrays.map(named, (one : #Parameter) -> (String, String) {
		letter = one.letter |> (#Some(letter)) { "-" <> letter <> ", " } & (#None()) { "    " }
		value = @if(one.takes == "flag", "", " " <> placeholder(one.shape))
		(letter <> "--" <> one.name <> value, explained(one))
	})
	sections(arrays.of(
		summary,
		usage,
		@if(arrays.is_empty(arguments), "", "Arguments:\n" <> table(arguments)),
		"Options:\n" <> table(arrays.append(options, arrays.of(("-h, --help", "Shows this help.")))),
	))
}

explained = (one : #Parameter) -> String {
	note = one.default
		|> (#Some(value)) { "(default: " <> schemas.to_text(value) <> ")" }
		 & (#None()) { @if(one.required && one.takes == "value", "(required)", "") }
	strings.trim(one.description <> " " <> note)
}

placeholder = (shape : schemas.Shape) -> String {
	shape
	|> (schemas.#Integer()) { "<int>" }
	 & (schemas.#Number()) { "<number>" }
	 & (schemas.#Text()) { "<text>" }
	 & (schemas.#Choice(values)) { "<" <> strings.join(arrays.map(values, schemas.to_text), "|") <> ">" }
	 & (_) { "<json>" }
}

// The parts that are not empty, with an empty line between them.
sections = (parts : Array[String]) -> String {
	strings.join(arrays.filter(parts, (part : String) { part != "" }), "\n\n") <> "\n"
}

table = (rows : Array[(String, String)]) -> String {
	width = arrays.fold(rows, 0, (most : Int, (left : String, _ : String)) {
		@if(strings.length(left) > most, strings.length(left), most)
	})
	lines = arrays.map(rows, ((left : String, right : String)) {
		strings.trim_end("  " <> strings.pad_end(left, width, " ") <> "  " <> right)
	})
	strings.join(lines, "\n")
}

// ---- Completions ----

// What '--completions <shell>' asks for, if the arguments begin with it: what writes the script and gives the status.
script_of = (
	name      : String,
	described : Array[(Array[String], #About)],
	arguments : Array[String],
) -> Option[() <- (#Console) -> Int] {
	wanted = arrays.first(arguments)
		|> (#Some("--completions")) { #Some(arrays.get(arguments, 1) |> options.default_value("")) }
		 & (#Some(first) ? strings.starts_with(first, "--completions=")) { #Some(strings.skip(first, 14)) }
		 & (_) { #None() }
	wanted |> options.map((shell : String) {
		() <- (console : #Console) -> Int {
			commands = arrays.map(described, ((path : Array[String], about : #About)) -> #Completed {
				#Completed(path = path, summary = about.summary, parameters = parameters_of(about.input))
			})
			shell
			|> ("bash") {
				console.write(bash(name, commands))
				0
			}
			 & ("zsh") {
				console.write("autoload -U +X bashcompinit && bashcompinit\n" <> bash(name, commands))
				0
			 }
			 & ("fish") {
				console.write(fish(name, commands))
				0
			 }
			 & (_) { wrong(name, "Usage: " <> name <> " --completions <bash|zsh|fish>", "Unknown shell '" <> shell <> "'.") }
		}
	})
}

#Completed = (path = Array[String], summary = String, parameters = Array[#Parameter])

// The names that can follow these words of a command line.
following = (commands : Array[#Completed], words : Array[String]) -> Array[String] {
	arrays.distinct(arrays.choose(commands, (one : #Completed) -> Option[String] {
		@if(is_prefix(words, one.path), arrays.get(one.path, arrays.length(words)), #None())
	}))
}

// The words that lead to a command or to a group of commands.
prefixes = (commands : Array[#Completed]) -> Array[Array[String]] {
	arrays.distinct(arrays.flat_map(commands, (one : #Completed) -> Array[Array[String]] {
		arrays.init(arrays.length(one.path) + 1, (length : Int) { arrays.take(one.path, length) })
	}))
}

bash = (name : String, commands : Array[#Completed]) -> String {
	function = "_" <> strings.concat(arrays.map(strings.chars(name), (letter : String) {
		@if(strings.is_letter(letter) || strings.is_digit(letter), letter, "_")
	}))
	// The longest words first, because a 'case' takes the first pattern that matches.
	cases = arrays.map(
		arrays.sort_by(prefixes(commands), (words : Array[String]) { 0 - arrays.length(words) }),
		(words : Array[String]) -> String {
			start = arrays.is_empty(words) |> (#True()) { "*" } & (#False()) { "\"" <> strings.join(words, " ") <> " \"*" }
			arrays.find(commands, (one : #Completed) { one.path == words })
			|> (#Some(one)) { bash_command(start, one, following(commands, words)) }
			 & (#None()) {
				words_after = strings.join(arrays.append(following(commands, words), arrays.of("--help")), " ")
				"\t\t" <> start <> ") COMPREPLY=($(compgen -W \"" <> words_after <> "\" -- \"$current\"));;\n"
			 }
		},
	)
	function <> "() {\n"
		<> "\tlocal current=${COMP_WORDS[COMP_CWORD]} previous=${COMP_WORDS[COMP_CWORD-1]}\n"
		<> "\tlocal words=\"${COMP_WORDS[*]:1:COMP_CWORD-1} \"\n"
		<> "\tcase \"$words\" in\n"
		<> strings.concat(cases)
		<> "\tesac\n"
		<> "}\n"
		<> "complete -o default -F " <> function <> " " <> name <> "\n"
}

bash_command = (start : String, one : #Completed, after : Array[String]) -> String {
	named = arrays.filter(one.parameters, (parameter : #Parameter) { not(parameter.positional) })
	values = arrays.choose(named, (parameter : #Parameter) -> Option[String] {
		parameter.takes == "flag"
		|> (#True()) { #None() }
		 & (#False()) {
			long = "--" <> parameter.name
			flags = parameter.letter |> (#Some(letter)) { "-" <> letter <> "|" <> long } & (#None()) { long }
			// Without a list of choices, the shell completes the names of files.
			reply = parameter.shape
				|> (schemas.#Choice(choices)) {
					"COMPREPLY=($(compgen -W \"" <> strings.join(arrays.map(choices, schemas.to_text), " ") <> "\" -- \"$current\")); "
				}
				 & (_) { "" }
			#Some("\t\t\t" <> flags <> ") " <> reply <> "return;;\n")
		 }
	})
	names = arrays.map(named, (parameter : #Parameter) { "--" <> parameter.name })
	words = strings.join(arrays.concat(arrays.of(after, names, arrays.of("--help"))), " ")
	files = arrays.exists(one.parameters, (parameter : #Parameter) { parameter.positional })
	"\t\t" <> start <> ")\n"
		<> @if(arrays.is_empty(values), "", "\t\t\tcase \"$previous\" in\n" <> strings.concat(values) <> "\t\t\tesac\n")
		<> @if(files, "\t\t\t[[ $current == -* ]] || return\n", "")
		<> "\t\t\tCOMPREPLY=($(compgen -W \"" <> words <> "\" -- \"$current\"));;\n"
}

fish = (name : String, commands : Array[#Completed]) -> String {
	quoted = (text : String) { "'" <> strings.replace(strings.replace(text, "\\", "\\\\"), "'", "\\'") <> "'" }
	seen = (word : String) { "__fish_seen_subcommand_from " <> word }
	// The condition under which the words lead to here, and no further.
	condition = (words : Array[String]) -> String {
		after = following(commands, words)
		reached = arrays.map(words, seen)
		further = @if(arrays.is_empty(after), arrays.of[String](), arrays.of("not " <> seen(strings.join(after, " "))))
		strings.join(arrays.concat(arrays.of(reached, further)), "; and ")
	}
	line = (words : Array[String], rest : String) {
		"complete -c " <> name <> @if(condition(words) == "", "", " -n " <> quoted(condition(words))) <> rest <> "\n"
	}
	groups = arrays.flat_map(prefixes(commands), (words : Array[String]) -> Array[String] {
		arrays.map(following(commands, words), (word : String) -> String {
			path = arrays.append(words, arrays.of(word))
			summary = arrays.find(commands, (one : #Completed) { one.path == path })
				|> (#Some(one)) { one.summary }
				 & (#None()) { "" }
			line(words, " -f -a " <> quoted(word) <> @if(summary == "", "", " -d " <> quoted(summary)))
		})
	})
	flags = arrays.flat_map(commands, (one : #Completed) -> Array[String] {
		named = arrays.filter(one.parameters, (parameter : #Parameter) { not(parameter.positional) })
		arrays.map(named, (parameter : #Parameter) -> String {
			letter = parameter.letter |> (#Some(letter)) { " -s " <> letter } & (#None()) { "" }
			value = parameter.takes == "flag"
				|> (#True()) { "" }
				 & (#False()) {
					parameter.shape
					|> (schemas.#Choice(choices)) { " -x -a " <> quoted(strings.join(arrays.map(choices, schemas.to_text), " ")) }
					 & (_) { " -r" }
				 }
			description = @if(parameter.description == "", "", " -d " <> quoted(parameter.description))
			line(one.path, letter <> " -l " <> parameter.name <> value <> description)
		})
	})
	helps = arrays.map(commands, (one : #Completed) -> String { line(one.path, " -l help -d 'Shows this help.'") })
	strings.concat(arrays.concat(arrays.of(groups, flags, helps)))
}
