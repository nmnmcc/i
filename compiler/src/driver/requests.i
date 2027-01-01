// SPDX-License-Identifier: GPL-3.0-or-later

// Interpret the command line once. Test options belong to the generated
// runner, and arguments after '--' pass through without interpretation.

(
	Mode,
	Request,
	#Help(..),
	#Version(..),
	#Editor(..),
	#Format(..),
	#Packages(..),
	#Options(..),
	usage,
	parse,
)

// Mode selects an operation on one source file or project.
Mode = "run" | "build" | "publish" | "test" | "check" | "types" | "core" | "emit"

// Request includes commands that do not load a program.
Request = #Help | #Version | #Editor | #Format | #Packages | #Options

// #Help carries the exit status. A missing command exits with status 1.
#Help = (Int)

// #Version requests the version of the compiler.
#Version = ()

// #Editor launches the language server.
#Editor = ()

// #Format carries the paths and flags for the formatter.
#Format = (Array[String])

// #Packages passes the command and arguments to the package manager.
#Packages = (Array[String])

// #Options holds the compiler options and any arguments to pass to the
// program. A test runner puts its own options before these arguments.
#Options = (
	mode      = Mode,
	input     = String,
	output    = String,
	release   = Bool,
	coverage  = Bool,
	watch     = Bool,
	results   = Bool,
	custom    = Bool,
	flags     = Array[String],
	arguments = Array[String],
)

// usage describes the common commands.
usage = strings.join(arrays.of(
	"Usage: i <command> [file | directory] [options]",
	"  run       Compile and run a program. Pass arguments after --.",
	"  build     Write an executable to the project's bin, to out for a file, or to -o DIR.",
	"  publish   Write an optimized executable to publish or to the directory given by -o.",
	"  test      Run the tests in a project. Use --filter for names and --watch to watch inputs.",
	"  check     Check a file or project.",
	"  fmt       Format source files, or list changes with --check. Use - for standard input.",
	"  lsp       Serve an editor over standard input and output.",
	"  types     Print the types of top-level definitions.",
	"  core      Display the checked program in the core language.",
	"  emit      Write the generated C to standard output.",
	"  add, remove, list, why, lock, fetch, update   Manage packages.",
	"  upgrade   Install a version of i.",
	"Use --release for optimization with build or run.",
), "\n")

long = (name : String) -> String {
	name
	|> ("-f") { "--filter" }
	 & ("-v") { "--verbose" }
	 & ("-u") { "--update" }
	 & ("-b") { "--bench" }
	 & ("-c") { "--coverage" }
	 & ("-w") { "--watch" }
	 & (_) { name }
}

number = (arg : String, value : String) <- (_ : #Fail[String]) -> () {
	trimmed = strings.trim_start(value)
	n = strings.parse_int(trimmed)
	n
	|> (#Some(i) ? arg == "--seed" || { i >= 0 && i <= 2147483647 }) { () }
	 & (_) { raise("Invalid value for " <> arg <> ".") }
}

flags = (mode : Mode, args : Array[String]) <- (_ : #Fail[String]) -> Request {
	start = #Options(
		mode      = mode,
		input     = ".",
		output    = "",
		release   = mode == "publish",
		coverage  = #False(),
		watch     = #False(),
		results   = #True(),
		custom    = #False(),
		flags     = arrays.of(),
		arguments = arrays.of(),
	)
	test = mode == "test"
	run = mode == "run" || test
	build = mode == "build" || mode == "publish"
	next = (i : Int, o : #Options, input : Bool) -> Request {
		arrays.get(args, i)
		|> (#None()) { o }
		 & (#Some(s)) {
			arg = @if(test, long(s), s)
			arg
			|> (_ : "--help" | "-h") { #Help(0) }
			 & ("--" ? run) { #Options(..o, arguments = arrays.skip(args, i + 1)) }
			 & ("--native" ? test || mode == "core") { next(i + 1, o, input) }
			 & ("--watch" ? test) { next(i + 1, #Options(..o, watch = #True()), input) }
			 & (_ : "--update" | "--fresh" | "--json" | "--verbose" | "--coverage" | "--bench" ? test) {
				save = arg != "--coverage" && arg != "--bench" && arg != "--update"
				changed = #Options(
					..o,
					release  = o.release || arg == "--bench",
					coverage = o.coverage || arg == "--coverage",
					results  = o.results && save,
					flags    = arrays.append(o.flags, arrays.of(arg)),
				)
				next(i + 1, changed, input)
			 }
			 & (_ : "--filter" | "--seed" | "--timeout" | "--results" ? test) {
				value = arrays.get(args, i + 1) |> (#Some(v)) { v } & (#None()) { raise("Expected a value for " <> arg <> ".") }
				@if(arg == "--seed" || arg == "--timeout", number(arg, value), ())
				items = arrays.append(o.flags, arrays.of(arg <> "=" <> value))
				next(i + 2, #Options(..o, custom = o.custom || arg == "--results", flags = items), input)
			 }
			 & ("--release") { next(i + 1, #Options(..o, release = #True()), input) }
			 & (_ : "-o" | "--output" ? build) {
				dir = options.default_value(arrays.get(args, i + 1), "")
				@if(dir == "", raise("Expected an output directory."), next(i + 2, #Options(..o, output = dir), input))
			 }
			 & (_ ? strings.starts_with(arg, "-")) { raise("Unknown option '" <> arg <> "'.") }
			 & (_ ? input) { raise("Expected one source file or project.") }
			 & (_) { next(i + 1, #Options(..o, input = arg), #True()) }
		 }
	}
	next(1, start, #False())
	|> (o : #Options ? o.coverage && o.release) { raise("Coverage requires a debug build.") }
	 & (request) { request }
}

// parse recognizes the command before interpreting any of its arguments.
parse = (args : Array[String]) <- (_ : #Fail[String]) -> Request {
	arrays.first(args)
	|> (#None()) { #Help(1) }
	 & (#Some(_ : "--help" | "help" | "-h")) { #Help(0) }
	 & (#Some(_ : "--version" | "version")) { #Version() }
	 & (#Some("lsp")) { #Editor() }
	 & (#Some("fmt")) { #Format(arrays.skip(args, 1)) }
	 & (#Some(_ : "add" | "remove" | "lock" | "fetch" | "update" | "list" | "why" | "upgrade")) { #Packages(args) }
	 & (#Some(mode : Mode)) { flags(mode, args) }
	 & (#Some(other)) { raise("Unknown command '" <> other <> "'.") }
}
