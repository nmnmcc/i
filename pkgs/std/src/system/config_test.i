// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(if) = std/core,
	std/data/schema,
	std/data/strings,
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
)

settings = @schema.of((
	port     = schema.default(schema.int, 8080),
	hosts    = schema.array(schema.string),
	debug    = schema.optional(schema.bool),
	mode     = schema.one_of("fast", "safe"),
	database = @schema.of((url = schema.string, pool = schema.int |> schema.minimum(1))),
	limits   = schema.optional(@schema.of((rate = schema.float))),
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
		arrays.find(given, (pair) { pair.0 == name }) |> options.map((pair : (String, String)) { pair.1 })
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
	schema.#Invalid(issues) = testing.raises(() { process.fixed(arrays.of(), wrong, () { config.load(settings) }) })
	testing.equal(
		strings.lines(schema.report(issues)),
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
	testing.equal(config.from(schema.int, variable, prefix = "PORT"), 80)
	testing.equal(config.from(schema.optional(schema.int), variable, prefix = "HOST"), #None())
	testing.equal(
		testing.raises(() { config.from(schema.int, variable, prefix = "HOST") }),
		schema.#Invalid(issues = arrays.of(schema.#Issue(path = "HOST", message = "This variable is required."))),
	)
}
