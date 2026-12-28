// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(if) = std/core,
	std/data/schemas,
	std/data/strings,
	(raise) = std/failures,
	(#None, #Some) = std/options,
	std/system/config,
	std/system/process,
	std/testing,
)

(
	settings_are_read_from_variables,
	everything_that_is_wrong_is_reported,
	the_variables_of_the_process_are_read,
	one_setting_is_read_too,
	a_variable_function_can_raise_a_failure,
)

settings = @schemas.of((
	port     = schemas.default(schemas.int, 8080),
	hosts    = schemas.array(schemas.string),
	debug    = schemas.optional(schemas.bool),
	mode     = schemas.one_of("fast", "safe"),
	database = @schemas.of((url = schemas.string, pool = schemas.int |> schemas.minimum(1))),
	limits   = schemas.optional(@schemas.of((rate = schemas.float))),
))

given = arrays.of(
	("APP_HOSTS", "a.example, b.example"),
	("APP_DEBUG", "true"),
	("APP_MODE", "safe"),
	("APP_DATABASE_URL", "postgres://db"),
	("APP_DATABASE_POOL", "5"),
)

expected = (
	port     = 8080,
	hosts    = arrays.of("a.example", "b.example"),
	debug    = #Some(#True()),
	mode     = "safe",
	database = (url = "postgres://db", pool = 5),
	limits   = #None(),
)

settings_are_read_from_variables = () {
	variable = (name : String) {
		arrays.find(given, ((other, _)) { other == name }) |> options.map(((_, value)) { value })
	}
	testing.equal(config.from(settings, variable, prefix = "APP_"), expected)
}

everything_that_is_wrong_is_reported = () {
	wrong = arrays.of(
		("PORT", "http"),
		("MODE", "slow"),
		("DATABASE_POOL", "0"),
		("LIMITS_RATE", "x"),
	)
	schemas.#Invalid(issues) = testing.raises(() { process.fixed(arrays.of(), wrong, () { config.load(settings) }) })
	testing.equal(
		strings.lines(schemas.report(issues)),
		arrays.of(
			"PORT: Expected an integer, but found a string.",
			"HOSTS: This variable is required.",
			"MODE: Expected one of \"fast\", \"safe\".",
			"DATABASE_URL: This variable is required.",
			"DATABASE_POOL: Expected at least 1.",
			"LIMITS_RATE: Expected a number, but found a string.",
		),
	)
}

the_variables_of_the_process_are_read = () {
	process.fixed(arrays.of(), given, () { testing.equal(config.load(settings, prefix = "APP_"), expected) })
}

one_setting_is_read_too = () {
	variable = (name : String) { @if(name == "PORT", #Some("80"), #None()) }
	testing.equal(config.from(schemas.int, variable, prefix = "PORT"), 80)
	testing.equal(config.from(schemas.optional(schemas.int), variable, prefix = "HOST"), #None())
	testing.equal(
		testing.raises(() { config.from(schemas.int, variable, prefix = "HOST") }),
		schemas.#Invalid(issues = arrays.of(schemas.#Issue(path = "HOST", message = "This variable is required."))),
	)
}

a_variable_function_can_raise_a_failure = () {
	testing.equal(testing.raises(() { config.from(schemas.int, (name) { raise(name) }, prefix = "PORT") }), "PORT")
}
