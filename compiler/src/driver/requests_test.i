// SPDX-License-Identifier: GPL-3.0-or-later

// Arguments after '--' belong to the program, even if they look like compiler
// flags. The test runner sees its options before these arguments.

(
	(#Help, #Options, parse) = compiler/driver/requests,
)

(
	run_arguments,
	test_arguments,
	invalid_options,
)

options_of = (..args : String) -> #Options {
	parse(arrays.of(..args)) |> (o : #Options) { o } & (_) { panic("Expected a source command.") }
}

run_arguments = () {
	o = options_of("run", "--release", "main.i", "--", "--help", "-o", "path with spaces")
	testing.equal((o.input, o.release), ("main.i", #True()))
	testing.equal(o.arguments, arrays.of("--help", "-o", "path with spaces"))
	testing.equal(options_of("publish", "-o", "x").output, "x")
	testing.equal(options_of("check").input, ".")
	testing.equal(parse(arrays.of("test", "--help")), #Help(0))
	testing.equal(parse(arrays.of()), #Help(1))
}

test_arguments = () {
	o = options_of("test", "-c", "-w", "project", "--seed", "-73", "--timeout", "0", "-f", "a", "-v", "--", "-c")
	testing.equal((o.coverage, o.watch, o.results), (#True(), #True(), #False()))
	testing.equal(o.flags, arrays.of("--coverage", "--seed=-73", "--timeout=0", "--filter=a", "--verbose"))
	testing.equal(o.arguments, arrays.of("-c"))
	testing.equal(options_of("test", "-b").release, #True())
	testing.equal(options_of("test", "--results", "result.json").custom, #True())
}

invalid_options = () {
	reject = (message : String, ..args : String) {
		testing.equal(catch(() { parse(arrays.of(..args)) }), #Error(message))
	}
	reject("Expected one source file or project.", "check", "one", "two")
	reject("Unknown option '-o'.", "run", "-o", "bin")
	reject("Expected an output directory.", "publish", "-o")
	reject("Coverage requires a debug build.", "test", "-b", "-c")
	reject("Invalid value for --timeout.", "test", "--timeout", "2147483648")
	reject("Invalid value for --timeout.", "test", "--timeout", "-1")
	reject("Invalid value for --seed.", "test", "--seed", "9223372036854775808")
	reject("Invalid value for --seed.", "test", "--seed", "+-1")
	reject("Expected a value for --filter.", "test", "-f")
}
