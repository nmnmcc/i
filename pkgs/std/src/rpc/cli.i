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
// status is 0, 1 if the procedure raises one of its errors, and 2 if the arguments are wrong, as for the commands of
// Go. An error that has a member 'message', a string for a person to read, is printed as that message alone.
// '--help' explains a command, and '--completions bash', 'zsh', or 'fish' writes what the shell needs to complete it.

(
	std/collections/arrays,
	(#Cons, #Nil, List) = std/collections/lists,
	(#Map) = std/collections/maps,
	(if, not) = std/core,
	(Json) = std/data/json,
	std/data/math,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	std/rpc,
	(#Console) = std/system/console,
	(#Process) = std/system/process,
)

(
	positional,
	short,
	run,
	commands,
)

// positional returns a schema whose value is given by its place on the command line, without a name, in the order of
// the members of the input.
positional = [A](schema : schemas.#Schema[A]) -> schemas.#Schema[A] { schemas.keyword(schema, "x-positional", #True()) }

// short returns a schema whose value can also be given after a name of one letter, as in '-v' or '-n 3'. It panics if
// 'letter' is not one letter.
short = [A](schema : schemas.#Schema[A], letter : String) -> schemas.#Schema[A] {
	@if(
		strings.length(letter) == 1,
		schemas.keyword(schema, "x-short", letter),
		panic("cli.short: '" <> letter <> "' is not one letter."),
	)
}

// run makes a program of the one procedure of 'handler': it runs it with the arguments of the program, and returns the
// status to end with.
run = [N](handler : rpc.#Handler[(..N)]) <- (_ : #Console, process : #Process) -> Int {
	arguments = process.arguments()
	name = handler.about.name
	script_of(name, arrays.of((arrays.of[String](), handler.about)), arguments)
	|> (#Some(write_script)) { write_script() }
	 & (#None()) { execute(handler, name, arguments) }
}

// commands makes a program with a command for each procedure: it runs the command that the arguments of the program
// name with the rest of them, and returns the status to end with. 'name' and 'summary' are those of the program.
commands = [N](name : String, summary : String, handlers : Array[rpc.#Handler[(..N)]]) <- (
	_       : #Console,
	process : #Process,
) -> Int {
	_ = rpc.by_name(handlers)
	known = arrays.map(handlers, (handler : rpc.#Handler[(..N)]) -> (Array[String], rpc.#Handler[(..N)]) {
		(strings.split(handler.about.name, "."), handler)
	})
	arguments = process.arguments()
	described = arrays.map(known, ((path, handler)) { (path, handler.about) })
	script_of(name, described, arguments)
	|> (#Some(write_script)) { write_script() }
	 & (#None()) {
		words = arrays.take_while(arguments, (argument) { not(strings.starts_with(argument, "-")) })
		// The command whose name the arguments begin with, and the longest of them if there are several.
		chosen = arrays.fold(known, #None(), (
			best : Option[(Array[String], rpc.#Handler[(..N)])],
			(path : Array[String], handler : rpc.#Handler[(..N)]),
		) -> Option[(Array[String], rpc.#Handler[(..N)])] {
			longer = best |> (#Some((other, _))) { arrays.length(path) > arrays.length(other) } & (#None()) { #True() }
			@if(is_prefix(path, words) && longer, #Some((path, handler)), best)
		})
		chosen
		|> (#Some((path, handler))) {
			execute(handler, name <> " " <> strings.join(path, " "), arrays.skip(arguments, arrays.length(path)))
		}
		 & (#None()) { explain_group(name, summary, described, words, arguments) }
	 }
}

// explain_group answers what follows a group of commands, or nothing: the commands under the group, and their
// summaries. It returns the status to end with.
explain_group = (
	name      : String,
	summary   : String,
	described : Array[(Array[String], rpc.#About)],
	words     : Array[String],
	arguments : Array[String],
) <- (console : #Console) -> Int {
	under = arrays.filter(described, ((path, _)) { is_prefix(words, path) })
	program = strings.join(arrays.append(arrays.of(name), words), " ")
	@if(arrays.is_empty(under), {
		// Up to the first word that leads nowhere.
		known = arrays.take_while(arrays.range(1, arrays.length(words) + 1), (length) {
			arrays.exists(described, ((path, _)) { is_prefix(arrays.take(words, length), path) })
		})
		unknown = strings.join(arrays.take(words, arrays.length(known) + 1), " ")
		reject(name, "Usage: " <> name <> " <command>", "Unknown command '" <> unknown <> "'.")
	}, {
		rows = arrays.map(under, ((path, about)) {
			(strings.join(arrays.skip(path, arrays.length(words)), " "), about.summary)
		})
		text = sections(arrays.of(
			summary,
			"Usage: " <> program <> " <command> [options]",
			"Commands:\n" <> table(rows),
			"Run '" <> program <> " <command> --help' for the options of a command.",
		))
		asks_for_help = arrays.contains(arguments, "--help") || arrays.contains(arguments, "-h")
		@if(asks_for_help, {
			console.write(text)
			0
		}, {
			console.write_error(text)
			2
		})
	})
}

// is_prefix reports whether 'words' begins with the words of 'prefix'.
is_prefix = (prefix : Array[String], words : Array[String]) -> Bool {
	arrays.length(prefix) <= arrays.length(words) && arrays.take(words, arrays.length(prefix)) == prefix
}

// ---- One command ----

// A #Parameter is what the command line knows of a member of the input.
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

// parameters_of returns the parameters of an input. One that is not a record is the only argument.
parameters_of = (input : schemas.Shape) -> Array[#Parameter] {
	schemas.members(input)
	|> (#Some(members)) { from_members(members, arrays.of(), is_inside_optional = #False()) }
	 & (#None()) {
		only = parameter_of(arrays.of(), input, is_inside_optional = #False())
		arrays.of(#Parameter(..only, name = "value", positional = #True()))
	 }
}

// from_members returns the parameters of the members of a record. A record inside adds the parameters of its own
// members, and 'prefix' is the names that lead to the record.
from_members = (
	members            : Array[(String, schemas.Shape)],
	prefix             : Array[String],
	is_inside_optional : Bool,
) -> Array[#Parameter] {
	arrays.flat_map(members, ((name : String, shape : schemas.Shape)) -> Array[#Parameter] {
		path = arrays.append(prefix, arrays.of(name))
		unwrapped = unwrap(shape)
		unwrapped.shape
		|> (schemas.#Object(inner)) {
			is_omissible = is_inside_optional || unwrapped.optional || options.is_some(unwrapped.default)
			from_members(inner, path, is_inside_optional = is_omissible)
		}
		 & (_) { arrays.of(parameter_of(path, shape, is_inside_optional = is_inside_optional)) }
	})
}

// parameter_of returns the parameter of the member that 'path' leads to. 'is_inside_optional' says that the member is
// in a record that can be left out, so that the member can be as well.
parameter_of = (path : Array[String], shape : schemas.Shape, is_inside_optional : Bool) -> #Parameter {
	unwrapped = unwrap(shape)
	(value_shape, takes) = unwrapped.shape
		|> (schemas.#Sequence(element)) { (unwrap(element).shape, "many") }
		 & (schemas.#Boolean()) { (unwrapped.shape, "flag") }
		 & (_) { (unwrapped.shape, "value") }
	#Parameter(
		path        = path,
		name        = strings.join(arrays.map(path, (part) { strings.replace(part, "_", "-") }), "-"),
		letter      = unwrapped.letter,
		takes       = takes,
		positional  = unwrapped.positional,
		shape       = value_shape,
		description = unwrapped.description,
		default     = unwrapped.default,
		required    = not(is_inside_optional || unwrapped.optional || options.is_some(unwrapped.default)),
		needed      = unwrapped.needed,
	)
}

// An #Unwrapped is a shape without what is noted on it, with the notes that the command line reads.
#Unwrapped = (
	shape       = schemas.Shape,
	description = String,
	default     = Option[Json],
	letter      = Option[String],
	positional  = Bool,
	optional    = Bool,
	needed      = Bool,
)

// unwrap returns a shape without what is noted on it, and the notes that the command line reads.
unwrap : (schemas.Shape) -> #Unwrapped =
	  (schemas.#Noted(inner, note)) {
		unwrapped = unwrap(inner)
		note
		|> (schemas.#Description(text)) { #Unwrapped(..unwrapped, description = text) }
		 & (schemas.#Default(value)) { #Unwrapped(..unwrapped, default = #Some(value)) }
		 & (schemas.#Keyword("x-short", letter : String)) { #Unwrapped(..unwrapped, letter = #Some(letter)) }
		 & (schemas.#Keyword("x-positional", _)) { #Unwrapped(..unwrapped, positional = #True()) }
		 & (schemas.#MinItems(count)) { #Unwrapped(..unwrapped, needed = unwrapped.needed || count > 0) }
		 & (_) { unwrapped }
	  }
	& (schemas.#Nullable(inner)) { #Unwrapped(..unwrap(inner), optional = #True()) }
	& (schemas.#Named(shape = inner, ..)) { unwrap(inner) }
	& (shape) {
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

// execute runs one command with its arguments, and returns the status to end with. 'program' is how the command is
// called.
execute = [N](handler : rpc.#Handler[(..N)], program : String, arguments : Array[String]) <- (console : #Console) -> Int {
	about = handler.about
	parameters = parameters_of(about.input)
	usage = usage_of(program, parameters)
	catch(() {
		read(parameters, arguments, index = 0, #Given(values = maps.empty(), loose = #Nil()))
		|> (#Help()) { #None() }
		 & (collected : #Given) { #Some(input_of(about.input, parameters, place(parameters, collected))) }
	})
	|> (#Error(#InvalidArguments(message))) { reject(program, usage, message) }
	 & (#Ok(#None())) {
		console.write(help(about.summary, usage, parameters))
		0
	 }
	 & (#Ok(#Some(input))) {
		catch(() { handler.accept(input) })
		|> (#Error(schemas.#Invalid(issues))) {
			problems = arrays.map(issues, (issue) { problem(parameters, issue) })
			reject(program, usage, strings.join(problems, "\nerror: "))
		}
		 & (#Ok(work)) { answer(about.output, work) }
	 }
}

// answer does the work of a procedure, writes what it answers, and returns the status to end with.
answer = [N](output : schemas.Shape, work : ((Json) -> ()) <- (..N, #Fail[rpc.#Failed]) -> ()) <- (console : #Console) -> Int {
	silent = schemas.is_nothing(output)
	catch(() {
		work((value) { @if(silent, (), console.write(text_of(value) <> "\n")) })
	})
	|> (#Ok(_)) { 0 }
	 & (#Error(rpc.#Failed(message = message, error = error, ..))) {
		told = json.get(error, "message") |> (#Some(text : String)) { text } & (_) { message }
		console.write_error("error: " <> told <> "\n")
		1
	 }
}

// text_of returns a value as the program prints it: a string as it is, and anything else as JSON.
text_of : (Json) -> String = (text : String) { text } & (other) { json.stringify(other) }

// reject writes what is wrong with the arguments, and how to get help, and returns the status to end with.
reject = (program : String, usage : String, message : String) <- (console : #Console) -> Int {
	console.write_error("error: " <> message <> "\n" <> usage <> "\nRun '" <> program <> " --help' for more.\n")
	2
}

// ---- Reading arguments ----

// #Given is the texts that the arguments give to each parameter, by its place among them, and those without a name.
// Both lists have the last text first.
#Given = (values = #Map[Int, List[String]], loose = List[String])

// #Help says that the arguments ask for help.
#Help = ()

// #InvalidArguments says what is wrong with the arguments.
#InvalidArguments = (message = String)

// read collects what the arguments from 'index' on give to the parameters.
read = (
	parameters : Array[#Parameter],
	arguments  : Array[String],
	index      : Int,
	collected  : #Given,
) <- (_ : #Fail[#InvalidArguments]) -> #Given | #Help {
	@if(index >= arrays.length(arguments), collected, {
		argument = arrays.at(arguments, index)
		argument
		|> ("--") {
			rest = arrays.skip(arguments, index + 1)
			#Given(..collected, loose = arrays.fold(rest, collected.loose, (loose, text) { #Cons(text, loose) }))
		}
		 & (_) {
			is_option = strings.starts_with(argument, "-") && argument != "-" && not(is_number(argument))
			@if(
				is_option,
				read_option(parameters, arguments, index, argument, collected),
				read(parameters, arguments, index + 1, #Given(..collected, loose = #Cons(argument, collected.loose))),
			)
		 }
	})
}

// read_option collects what the argument at 'index', which names an option, gives to its parameter, and reads on.
read_option = (
	parameters : Array[#Parameter],
	arguments  : Array[String],
	index      : Int,
	argument   : String,
	collected  : #Given,
) <- (_ : #Fail[#InvalidArguments]) -> #Given | #Help {
	(option, attached) = strings.index_of(argument, "=")
		|> (#Some(equals)) { (strings.slice(argument, 0, equals), #Some(strings.skip(argument, equals + 1))) }
		 & (#None()) { (argument, #None()) }
	add = (position : Int, value : String) -> #Given {
		values = #Cons(value, maps.get_or(collected.values, position, #Nil()))
		#Given(..collected, values = maps.insert(collected.values, position, values))
	}
	find(parameters, option)
	|> (#None()) {
		@if(
			option == "--help" || option == "-h",
			#Help(),
			raise(#InvalidArguments(message = "Unknown option '" <> option <> "'.")),
		)
	}
	 & (#Some((position, parameter, negated))) {
		(parameter.takes, attached)
		|> (("flag", #None())) { read(parameters, arguments, index + 1, add(position, @if(negated, "false", "true"))) }
		 & (("flag", #Some(value))) {
			@if(
				negated,
				raise(#InvalidArguments(message = "Option '" <> option <> "' takes no value.")),
				read(parameters, arguments, index + 1, add(position, value)),
			)
		 }
		 & ((_, #Some(value))) { read(parameters, arguments, index + 1, add(position, value)) }
		 & (_) {
			@if(
				index + 1 < arrays.length(arguments),
				read(parameters, arguments, index + 2, add(position, arrays.at(arguments, index + 1))),
				raise(#InvalidArguments(message = "Option '" <> option <> "' needs a value.")),
			)
		 }
	 }
}

// find returns the parameter that an option stands for, with its place, and whether '--no-' negates it.
find = (parameters : Array[#Parameter], option : String) -> Option[(Int, #Parameter, Bool)] {
	named = (wanted : (#Parameter) -> Bool, negated : Bool) -> Option[(Int, #Parameter, Bool)] {
		arrays.find_index(parameters, (parameter : #Parameter) { not(parameter.positional) && wanted(parameter) })
		|> options.map((index : Int) { (index, arrays.at(parameters, index), negated) })
	}
	@if(strings.starts_with(option, "--"), {
		name = strings.skip(option, 2)
		named((parameter) { parameter.name == name }, negated = #False())
		|> (#Some(found)) { #Some(found) }
		 & (#None()) { named((parameter) { parameter.takes == "flag" && "no-" <> parameter.name == name }, negated = #True()) }
	}, named((parameter) { parameter.letter == #Some(strings.skip(option, 1)) }, negated = #False()))
}

// is_number reports whether a text is a number, such as "-1", which is not an option.
is_number = (text : String) -> Bool { options.is_some(strings.parse_float(text)) }

// place returns the texts of each parameter, in the order in which they were given. The arguments without a name go to
// the positional parameters, in their order, and a sequence takes the rest.
place = (parameters : Array[#Parameter], collected : #Given) <- (_ : #Fail[#InvalidArguments]) -> #Map[Int, Array[String]] {
	positions = arrays.filter(arrays.range(0, arrays.length(parameters)), (index) {
		arrays.at(parameters, index).positional
	})
	in_order = (texts : List[String]) -> Array[String] { lists.to_array(lists.reverse(texts)) }
	assign(parameters, positions, in_order(collected.loose), maps.map(collected.values, in_order))
}

// assign adds the arguments without a name to the values of the positional parameters.
assign = (
	parameters : Array[#Parameter],
	positions  : Array[Int],
	loose      : Array[String],
	values     : #Map[Int, Array[String]],
) <- (_ : #Fail[#InvalidArguments]) -> #Map[Int, Array[String]] {
	(arrays.first(loose), arrays.first(positions))
	|> ((#None(), _)) { values }
	 & ((#Some(argument), #None())) { raise(#InvalidArguments(message = "Unexpected argument '" <> argument <> "'.")) }
	 & ((_, #Some(index))) {
		count = @if(arrays.at(parameters, index).takes == "many", arrays.length(loose), 1)
		taken = maps.insert(values, index, arrays.take(loose, count))
		assign(parameters, arrays.skip(positions, 1), arrays.skip(loose, count), taken)
	 }
}

// input_of returns the input of the procedure, as JSON, from the texts of its parameters.
input_of = (shape : schemas.Shape, parameters : Array[#Parameter], values : #Map[Int, Array[String]]) -> Json {
	schemas.members(shape)
	|> (#None()) { converted(arrays.at(parameters, 0), maps.get(values, 0)) |> options.default_value(json.#Null()) }
	 & (#Some(members)) {
		arrays.fold(arrays.range(0, arrays.length(parameters)), records(members), (object : #Map[String, Json], index : Int) {
			parameter = arrays.at(parameters, index)
			converted(parameter, maps.get(values, index))
			|> (#Some(value)) { put(object, parameter.path, value) }
			 & (#None()) { object }
		})
	 }
}

// records returns the records inside the input that must be there, even without any of their members, so that each
// missing one is reported.
records = (members : Array[(String, schemas.Shape)]) -> #Map[String, Json] {
	arrays.fold(members, maps.empty(), (object : #Map[String, Json], (name : String, shape : schemas.Shape)) {
		unwrapped = unwrap(shape)
		unwrapped.shape
		|> (schemas.#Object(inner) ? not(unwrapped.optional || options.is_some(unwrapped.default))) {
			maps.insert(object, name, records(inner))
		}
		 & (_) { object }
	})
}

// put returns the object with the value at the path, and makes the objects on the way.
put = (object : #Map[String, Json], path : Array[String], value : Json) -> #Map[String, Json] {
	name = arrays.at(path, 0)
	@if(arrays.length(path) == 1, maps.insert(object, name, value), {
		inner = maps.get(object, name) |> (#Some(nested : #Map[String, Json])) { nested } & (_) { maps.empty() }
		maps.insert(object, name, put(inner, arrays.skip(path, 1), value))
	})
}

// converted returns the value of a parameter from its texts. A flag that is not given is false, and a sequence that is
// not given is empty, unless the schema says otherwise.
converted = (parameter : #Parameter, texts : Option[Array[String]]) -> Option[Json] {
	texts
	|> (#Some(texts)) {
		parameter.takes
		|> ("many") { #Some(arrays.map(texts, (text) { schemas.from_text(parameter.shape, text) })) }
		 & (_) { #Some(schemas.from_text(parameter.shape, arrays.at(texts, arrays.length(texts) - 1))) }
	}
	 & (#None()) {
		(parameter.required, parameter.takes)
		|> ((#True(), "flag")) { #Some(#False()) }
		 & ((#True(), "many")) { #Some(arrays.of()) }
		 & (_) { #None() }
	 }
}

// problem returns what is wrong, by the names of the command line rather than the places in the data.
problem = (parameters : Array[#Parameter], issue : schemas.#Issue) -> String {
	arrays.find(parameters, (parameter : #Parameter) {
		path = strings.join(arrays.concat(arrays.of(arrays.of("$"), parameter.path)), ".")
		issue.path == path || strings.starts_with(issue.path, path <> "[") || strings.starts_with(issue.path, path <> ".")
	})
	|> (#Some(parameter)) {
		name = shown(parameter)
		@if(issue.message == "This member is required.", name <> " is required.", name <> ": " <> issue.message)
	}
	 & (#None()) { issue.path <> ": " <> issue.message }
}

// ---- Help ----

// shown returns a parameter as the help and the messages name it.
shown = (parameter : #Parameter) -> String {
	@if(parameter.positional, "<" <> parameter.name <> ">", "--" <> parameter.name)
}

// usage_of returns the line that says how a command is called.
usage_of = (program : String, parameters : Array[#Parameter]) -> String {
	places = arrays.choose(parameters, (parameter : #Parameter) -> Option[String] {
		word = "<" <> parameter.name <> ">" <> @if(parameter.takes == "many", "...", "")
		is_mandatory = parameter.required && { parameter.takes != "many" || parameter.needed }
		@if(parameter.positional, #Some(@if(is_mandatory, word, "[" <> word <> "]")), #None())
	})
	"Usage: " <> strings.join(arrays.concat(arrays.of(arrays.of(program, "[options]"), places)), " ")
}

// help returns the text that '--help' writes.
help = (summary : String, usage : String, parameters : Array[#Parameter]) -> String {
	(places, named) = arrays.partition(parameters, (parameter : #Parameter) { parameter.positional })
	arguments = arrays.map(places, (parameter : #Parameter) -> (String, String) { (shown(parameter), explained(parameter)) })
	option_rows = arrays.map(named, (parameter : #Parameter) -> (String, String) {
		letter = parameter.letter |> (#Some(letter)) { "-" <> letter <> ", " } & (#None()) { "    " }
		value = @if(parameter.takes == "flag", "", " " <> placeholder(parameter.shape))
		(letter <> "--" <> parameter.name <> value, explained(parameter))
	})
	sections(arrays.of(
		summary,
		usage,
		@if(arrays.is_empty(arguments), "", "Arguments:\n" <> table(arguments)),
		"Options:\n" <> table(arrays.append(option_rows, arrays.of(("-h, --help", "Shows this help.")))),
	))
}

// explained returns what the help says of a parameter: its description, and its default or that it is required.
explained = (parameter : #Parameter) -> String {
	note = parameter.default
		|> (#Some(value)) { "(default: " <> schemas.to_text(value) <> ")" }
		 & (#None()) { @if(parameter.required && parameter.takes == "value", "(required)", "") }
	strings.trim(parameter.description <> " " <> note)
}

// placeholder returns what stands for the value of an option in the help, such as '<int>'.
placeholder : (schemas.Shape) -> String =
	  (schemas.#Integer()) { "<int>" }
	& (schemas.#Number()) { "<number>" }
	& (schemas.#Text()) { "<text>" }
	& (schemas.#Choice(values)) { "<" <> strings.join(arrays.map(values, schemas.to_text), "|") <> ">" }
	& (_) { "<json>" }

// sections returns the parts that are not empty, with an empty line between them.
sections = (parts : Array[String]) -> String {
	strings.join(arrays.filter(parts, (part) { part != "" }), "\n\n") <> "\n"
}

// table returns the rows as two columns.
table = (rows : Array[(String, String)]) -> String {
	width = arrays.fold(rows, 0, (widest : Int, (left : String, _ : String)) { math.max(widest, strings.length(left)) })
	lines = arrays.map(rows, ((left, right)) {
		strings.trim_end("  " <> strings.pad_end(left, width, " ") <> "  " <> right)
	})
	strings.join(lines, "\n")
}

// ---- Completions ----

// script_of returns what answers '--completions <shell>', if the arguments begin with it: a function that writes the
// script of the shell, and returns the status to end with.
script_of = (
	name      : String,
	described : Array[(Array[String], rpc.#About)],
	arguments : Array[String],
) -> Option[() <- (#Console) -> Int] {
	flag = "--completions="
	requested = arrays.first(arguments)
		|> (#Some("--completions")) { #Some(arrays.get(arguments, 1) |> options.default_value("")) }
		 & (#Some(first) ? strings.starts_with(first, flag)) { #Some(strings.skip(first, strings.length(flag))) }
		 & (_) { #None() }
	requested |> options.map((shell : String) {
		() <- (console : #Console) -> Int {
			completed = arrays.map(described, ((path, about)) {
				#Completed(path = path, summary = about.summary, parameters = parameters_of(about.input))
			})
			shell
			|> ("bash") {
				console.write(bash_script(name, completed))
				0
			}
			 & ("zsh") {
				console.write("autoload -U +X bashcompinit && bashcompinit\n" <> bash_script(name, completed))
				0
			 }
			 & ("fish") {
				console.write(fish_script(name, completed))
				0
			 }
			 & (_) { reject(name, "Usage: " <> name <> " --completions <bash|zsh|fish>", "Unknown shell '" <> shell <> "'.") }
		}
	})
}

// A #Completed is a command as the completions see it.
#Completed = (path = Array[String], summary = String, parameters = Array[#Parameter])

// following returns the names that can follow these words of a command line.
following = (completed : Array[#Completed], words : Array[String]) -> Array[String] {
	arrays.distinct(arrays.choose(completed, (command : #Completed) -> Option[String] {
		@if(is_prefix(words, command.path), arrays.get(command.path, arrays.length(words)), #None())
	}))
}

// prefixes returns the words that lead to a command or to a group of commands.
prefixes = (completed : Array[#Completed]) -> Array[Array[String]] {
	arrays.distinct(arrays.flat_map(completed, (command : #Completed) -> Array[Array[String]] {
		arrays.init(arrays.length(command.path) + 1, (length) { arrays.take(command.path, length) })
	}))
}

// bash_script returns the script that completes the commands in bash, and in zsh with 'bashcompinit'.
bash_script = (name : String, completed : Array[#Completed]) -> String {
	function = "_" <> strings.concat(arrays.map(strings.chars(name), (letter) {
		@if(strings.is_letter(letter) || strings.is_digit(letter), letter, "_")
	}))
	// The longest words first, because a 'case' takes the first pattern that matches.
	cases = arrays.map(
		arrays.sort_by(prefixes(completed), (words) { 0 - arrays.length(words) }),
		(words : Array[String]) -> String {
			start = @if(arrays.is_empty(words), "*", "\"" <> strings.join(words, " ") <> " \"*")
			arrays.find(completed, (command : #Completed) { command.path == words })
			|> (#Some(command)) { bash_command(start, command, following(completed, words)) }
			 & (#None()) {
				words_after = strings.join(arrays.append(following(completed, words), arrays.of("--help")), " ")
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

// bash_command returns the case of the script that completes a command after the pattern 'start'. 'after' is the names
// that can follow the words that lead to the command.
bash_command = (start : String, command : #Completed, after : Array[String]) -> String {
	named = arrays.filter(command.parameters, (parameter : #Parameter) { not(parameter.positional) })
	value_cases = arrays.choose(named, (parameter : #Parameter) -> Option[String] {
		@if(parameter.takes == "flag", #None(), {
			long = "--" <> parameter.name
			flags = parameter.letter |> (#Some(letter)) { "-" <> letter <> "|" <> long } & (#None()) { long }
			// Without a list of choices, the shell completes the names of files.
			reply = parameter.shape
				|> (schemas.#Choice(choices)) {
					"COMPREPLY=($(compgen -W \"" <> strings.join(arrays.map(choices, schemas.to_text), " ") <> "\" -- \"$current\")); "
				}
				 & (_) { "" }
			#Some("\t\t\t" <> flags <> ") " <> reply <> "return;;\n")
		})
	})
	names = arrays.map(named, (parameter : #Parameter) { "--" <> parameter.name })
	words = strings.join(arrays.concat(arrays.of(after, names, arrays.of("--help"))), " ")
	takes_files = arrays.exists(command.parameters, (parameter : #Parameter) { parameter.positional })
	"\t\t" <> start <> ")\n"
		<> @if(arrays.is_empty(value_cases), "", "\t\t\tcase \"$previous\" in\n" <> strings.concat(value_cases) <> "\t\t\tesac\n")
		<> @if(takes_files, "\t\t\t[[ $current == -* ]] || return\n", "")
		<> "\t\t\tCOMPREPLY=($(compgen -W \"" <> words <> "\" -- \"$current\"));;\n"
}

// fish_script returns the script that completes the commands in fish.
fish_script = (name : String, completed : Array[#Completed]) -> String {
	quoted = (text : String) { "'" <> strings.replace(strings.replace(text, "\\", "\\\\"), "'", "\\'") <> "'" }
	seen = (word : String) { "__fish_seen_subcommand_from " <> word }
	// The condition under which the words lead to here, and no further.
	condition = (words : Array[String]) -> String {
		after = following(completed, words)
		reached = arrays.map(words, seen)
		further = @if(arrays.is_empty(after), arrays.of[String](), arrays.of("not " <> seen(strings.join(after, " "))))
		strings.join(arrays.concat(arrays.of(reached, further)), "; and ")
	}
	line = (words : Array[String], rest : String) {
		"complete -c " <> name <> @if(condition(words) == "", "", " -n " <> quoted(condition(words))) <> rest <> "\n"
	}
	groups = arrays.flat_map(prefixes(completed), (words : Array[String]) -> Array[String] {
		arrays.map(following(completed, words), (word : String) -> String {
			path = arrays.append(words, arrays.of(word))
			summary = arrays.find(completed, (command : #Completed) { command.path == path })
				|> (#Some(command)) { command.summary }
				 & (#None()) { "" }
			line(words, " -f -a " <> quoted(word) <> @if(summary == "", "", " -d " <> quoted(summary)))
		})
	})
	flags = arrays.flat_map(completed, (command : #Completed) -> Array[String] {
		named = arrays.filter(command.parameters, (parameter : #Parameter) { not(parameter.positional) })
		arrays.map(named, (parameter : #Parameter) -> String {
			letter = parameter.letter |> (#Some(letter)) { " -s " <> letter } & (#None()) { "" }
			value = @if(parameter.takes == "flag", "", {
				parameter.shape
				|> (schemas.#Choice(choices)) { " -x -a " <> quoted(strings.join(arrays.map(choices, schemas.to_text), " ")) }
				 & (_) { " -r" }
			})
			description = @if(parameter.description == "", "", " -d " <> quoted(parameter.description))
			line(command.path, letter <> " -l " <> parameter.name <> value <> description)
		})
	})
	helps = arrays.map(completed, (command : #Completed) -> String { line(command.path, " -l help -d 'Shows this help.'") })
	strings.concat(arrays.concat(arrays.of(groups, flags, helps)))
}
