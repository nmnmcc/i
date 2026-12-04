//// Strict CSV rows, following RFC 4180 and Go encoding/csv.
//// CRLF is normalized to LF, including inside quoted fields. Blank lines
//// are skipped; spaces are data. Errors use one-based scalar line/column.
//// Streams consume chunks only on demand, retain at most one row plus the
//// current chunk, and end after the first error. Pulls are replayable.
////
//// Stability: experimental. Since: 1.0.0. Tracking: docs/design/std-v3.md#icsv.
(
	i/core
	i/fail
	i/list
	i/string
	i/dict
	i/json
	i/schema
	i/stream
	(Option, Some, None) = i/option
)

(
	Options
	CsvError(..)
	options
	defaults
	parse
	parse_with
	parse_header
	print
	print_with
	rows
	records
	decode
)

Options = (delimiter = Int, fields = Int, crlf = Bool)

CsvError = (line = Int, column = Int, reason = String)

/// Comma delimiter, infer row width, LF output.
defaults = () -> Options { Options(delimiter = 44, fields = 0, crlf = False()) }

_options_result = (delimiter : String, fields : Int, crlf : Bool) -> Result(
	Options,
	CsvError,
) {
	core.codepoints(delimiter) |>
		([c]) {
			n = core.codepoint_to_int(c)
			{ n == 0 || n == 34 || n == 10 || n == 13 || n == 65533 } |>
				(True()) {
					Error(
						CsvError(
							line = 1,
							column = 1,
							reason = "invalid delimiter",
						),
					)
				}
				& (False()) {
					Ok(Options(delimiter = n, fields = fields, crlf = crlf))
				}
		}
		& (_) {
			Error(
				CsvError(
					line = 1,
					column = 1,
					reason = "delimiter must be one scalar",
				),
			)
		}
}

Cursor(E, N) = (List(Int), stream.Stream(String, E, N), Int, Int)

raw = <E, N>(cursor : Cursor(E, N)) -> (Option(Int), Cursor(E, N)) {
	Cursor(pending, source, line, column) = cursor
	pending |>
		([c, ..rest]) {
			(l, k) = { c == 10 } |>
				(True()) { (line + 1, 1) }
				& (False()) { (line, column + 1) }
			(Some(c), Cursor(rest, source, l, k))
		}
		& ([]) {
			stream.pull(source) |>
				(stream.Done()) {
					(None(), Cursor([], stream.new(), line, column))
				}
				& (stream.Next(chunk, tail)) {
					raw(
						Cursor(
							list.map(
								core.codepoints(chunk),
								core.codepoint_to_int,
							),
							tail,
							line,
							column,
						),
					)
				}
		}
}

next = <E, N>(cursor : Cursor(E, N)) -> (Option(Int), Cursor(E, N)) {
	(c, tail) = raw(cursor)
	c |>
		(Some(13)) {
			(d, after) = raw(tail)
			d |>
				(Some(10)) { (Some(10), after) }
				& (None()) { (c, after) }
				& (Some(value)) {
					// Keep the already-pulled chunk. Replaying tail here would repeat a
					// source effect when a bare CR falls at the end of a chunk.
					Cursor(pending, source, _, _) = after
					Cursor(_, _, line, column) = tail
					(c, Cursor([value, ..pending], source, line, column))
				}
		}
		& (_) { (c, tail) }
}

text = (reversed : List(Int)) -> String {
	core.concat(
		list.map(list.reverse(reversed), (c) {
			<<c:u(32)>> |>
				(<<p:utf32be_codepoint>>) { core.from_codepoints([p]) }
				& (_) { panic("csv: scalar invariant") }
		}),
	)
}

ReadRow = (List(String), Int)

cursor_line = <E, N>(cursor : Cursor(E, N)) -> Int {
	Cursor(_, _, line, _) = cursor
	line
}

// Modes: 0 field start, 1 bare field, 2 quoted field, 3 closing quote.
read_row = <E, N>(
	cursor : Cursor(E, N),
	config : Options,
	mode : Int,
	field : List(Int),
	fields : List(String),
	started : Bool,
	startline : Int
) -> Result((Option(ReadRow), Cursor(E, N)), CsvError) {
	Cursor(_, _, line, column) = cursor
	(c, tail) = next(cursor)
	c |>
		(None()) {
			mode |>
				(2) {
					Error(
						CsvError(
							line = line,
							column = column,
							reason = "unterminated quoted field",
						),
					)
				}
				& (_) {
					started |>
						(False()) { Ok((None(), tail)) }
						& (True()) {
							Ok(
								(
									Some(
										ReadRow(
											list.reverse(
												[text(field), ..fields],
											),
											startline,
										),
									),
									tail,
								),
							)
						}
				}
		}
		& (Some(ch)) {
			{ mode == 2 } |>
				(True()) {
					ch |>
						(34) {
							read_row(
								tail,
								config,
								3,
								field,
								fields,
								True(),
								startline,
							)
						}
						& (_) {
							read_row(
								tail,
								config,
								2,
								[ch, ..field],
								fields,
								True(),
								startline,
							)
						}
				}
				& (False()) {
					{ ch == config.delimiter } |>
						(True()) {
							read_row(
								tail,
								config,
								0,
								[],
								[text(field), ..fields],
								True(),
								startline,
							)
						}
						& (False()) {
							ch |>
								(10) {
									started |>
										(False()) {
											read_row(
												tail,
												config,
												0,
												[],
												[],
												False(),
												cursor_line(tail),
											)
										}
										& (True()) {
											Ok(
												(
													Some(
														ReadRow(
															list.reverse(
																[
																	text(field),
																	..fields,
																],
															),
															startline,
														),
													),
													tail,
												),
											)
										}
								}
								& (34) {
									mode |>
										(0) {
											read_row(
												tail,
												config,
												2,
												field,
												fields,
												True(),
												startline,
											)
										}
										& (3) {
											read_row(
												tail,
												config,
												2,
												[34, ..field],
												fields,
												True(),
												startline,
											)
										}
										& (_) {
											Error(
												CsvError(
													line = line,
													column = column,
													reason = "bare quote",
												),
											)
										}
								}
								& (_) {
									mode |>
										(3) {
											Error(
												CsvError(
													line = line,
													column = column,
													reason = "data after closing quote",
												),
											)
										}
										& (_) {
											read_row(
												tail,
												config,
												1,
												[ch, ..field],
												fields,
												True(),
												startline,
											)
										}
								}
						}
				}
		}
}

row_stream = <E, N>(
	cursor : Cursor(E, N),
	config : Options,
	width : Int
) -> stream.Stream(Result(ReadRow, CsvError), E, N) {
	stream.make(() {
		parsed = read_row(
			cursor,
			config,
			0,
			[],
			[],
			False(),
			cursor_line(cursor),
		)
		parsed |>
			(Error(e)) { stream.Next(Error(e), stream.new()) }
			& (Ok((None(), _))) { stream.Done() }
			& (Ok((Some(ReadRow(row, startline)), tail))) {
				n = list.length(row)
				expected = { width == 0 } |>
					(True()) { n }
					& (False()) { width }
				{ expected > 0 && n != expected } |>
					(True()) {
						stream.Next(
							Error(
								CsvError(
									line = startline,
									column = 1,
									reason = "wrong number of fields",
								),
							),
							stream.new(),
						)
					}
					& (False()) {
						stream.Next(
							Ok(ReadRow(row, startline)),
							row_stream(tail, config, expected),
						)
					}
			}
	})
}

/// Parses a stream of arbitrary text chunks, emitting one row per pull.
/// `csv.rows(stream.from_list(["a,", "b\n"]), csv.defaults())`.
rows = <E, N>(
	source : stream.Stream(String, E, N),
	config : Options
) -> stream.Stream(Result(List(String), CsvError), E, N) {
	stream.map(row_stream(Cursor([], source, 1, 1), config, config.fields), (
		result
	) { result |> (Error(e)) { Error(e) } & (Ok(ReadRow(row, _))) { Ok(row) } })
}

_parse_result = (input : String) -> Result(List(List(String)), CsvError) {
	_parse_with_result(input, defaults())
}

_parse_with_result = (input : String, config : Options) -> Result(
	List(List(String)),
	CsvError,
) {
	fail.catch(() {
		stream.fold(
			rows(stream.from_list([input]), config),
			[],
			(acc, row) { [fail.from_result(row), ..acc] },
		)
			|> list.reverse
	})
}

header = (names : List(String), line : Int) -> Result(List(String), CsvError) {
	{ list.length(list.unique(names)) == list.length(names) } |>
		(True()) { Ok(names) }
		& (False()) {
			Error(
				CsvError(line = line, column = 1, reason = "duplicate header"),
			)
		}
}

named = (names : List(String), row : List(String), line : Int) -> Result(
	dict.Dict(String, String),
	CsvError,
) {
	{ list.length(names) != list.length(row) } |>
		(True()) {
			Error(
				CsvError(
					line = line,
					column = 1,
					reason = "header width differs from row",
				),
			)
		}
		& (False()) { Ok(dict.from_list(list.zip(names, row))) }
}

record_stream = <E, N>(
	source : stream.Stream(Result(ReadRow, CsvError), E, N),
	names : List(String)
) -> stream.Stream(Result(dict.Dict(String, String), CsvError), E, N) {
	stream.make(() {
		stream.pull(source) |>
			(stream.Done()) { stream.Done() }
			& (stream.Next(Error(e), _)) { stream.Next(Error(e), stream.new()) }
			& (stream.Next(Ok(ReadRow(row, line)), tail)) {
				named(names, row, line) |>
					(Error(e)) { stream.Next(Error(e), stream.new()) }
					& (Ok(value)) {
						stream.Next(Ok(value), record_stream(tail, names))
					}
			}
	})
}

/// Uses the first row as unique column names. Empty input yields no records.
records = <E, N>(
	source : stream.Stream(String, E, N),
	config : Options
) -> stream.Stream(Result(dict.Dict(String, String), CsvError), E, N) {
	stream.make(() {
		stream.pull(
			row_stream(Cursor([], source, 1, 1), config, config.fields),
		) |>
			(stream.Done()) { stream.Done() }
			& (stream.Next(Error(e), _)) { stream.Next(Error(e), stream.new()) }
			& (stream.Next(Ok(ReadRow(names, line)), tail)) {
				header(names, line) |>
					(Error(e)) { stream.Next(Error(e), stream.new()) }
					& (Ok(keys)) { stream.pull(record_stream(tail, keys)) }
			}
	})
}

_parse_header_result = (input : String, config : Options) -> Result(
	List(dict.Dict(String, String)),
	CsvError,
) {
	fail.catch(() {
		stream.fold(
			records(stream.from_list([input]), config),
			[],
			(acc, row) { [fail.from_result(row), ..acc] },
		)
			|> list.reverse
	})
}

_decode_result = <A, E>(
	codec : schema.Schema(A, E),
	row : dict.Dict(String, String)
) -> Result(A, E) {
	{
		e4_call_arg_0 = codec
		e4_call_arg_1 = json.Object(
			list.map(dict.to_list(row), (entry) {
				(k, v) = entry
				(k, json.Text(v))
			}),
		)
		fail.catch(() { schema.decode(e4_call_arg_0, e4_call_arg_1) })
	}
}

quote = (field : String, delimiter : String, single_empty : Bool) -> String {
	{
		single_empty ||
			string.contains(field, delimiter) ||
			string.contains(field, "\"") ||
			string.contains(field, "\r") ||
			string.contains(field, "\n")
	} |>
		(True()) { "\"" <> string.replace(field, "\"", "\"\"") <> "\"" }
		& (False()) { field }
}

/// Prints minimal quoting, with one LF after every row.
/// `csv.print([["a", "b,c"]])` gives `"a,\"b,c\"\n"`.
print = (rows : List(List(String))) -> String { print_with(rows, defaults()) }

/// Prints with the configured delimiter and LF/CRLF. Empty rows print as `""`.
print_with = (rows : List(List(String)), config : Options) -> String {
	delimiter = text([config.delimiter])
	ending = config.crlf |> (True()) { "\r\n" } & (False()) { "\n" }
	core.concat(
		list.map(rows, (row) {
			values = row |> ([]) { [""] } & (_) { row }
			string.join(
				list.map(values, (field) {
					quote(field, delimiter, values == [""])
				}),
				delimiter,
			) <>
				ending
		}),
	)
}

/// A single scalar delimiter, expected width (0 infer, negative variable),
/// and output line ending. Quotes, NUL, CR, LF, U+FFFD are invalid delimiters.
/// `fail.catch(() { csv.options(";", -1, True) })`.
///
/// Reports failure through `Fail(CsvError)`.
options = (delimiter : String, fields : Int, crlf : Bool) -> Options {
	fail.from_result(_options_result(delimiter, fields, crlf))
}

/// Parses comma-separated text, inferring the width from the first row.
/// `fail.catch(() { csv.parse("a,b\n1,2\n") })` gives `Ok([["a", "b"], ["1", "2"]])`.
///
/// Reports failure through `Fail(CsvError)`.
parse = (input : String) -> List(List(String)) {
	fail.from_result(_parse_result(input))
}

/// Parses with an explicit delimiter and row-width policy.
///
/// Reports failure through `Fail(CsvError)`.
parse_with = (input : String, config : Options) -> List(List(String)) {
	fail.from_result(_parse_with_result(input, config))
}

/// Header-mode convenience parser: `fail.catch(() { csv.parse_header("name\ni\n", csv.defaults()) })`.
///
/// Reports failure through `Fail(CsvError)`.
parse_header = (input : String, config : Options) -> List(
	dict.Dict(String, String),
) { fail.from_result(_parse_header_result(input, config)) }

/// Decodes a named row as a JSON object of strings using an ordinary schema.
/// Compose `schema.string` with `schema.map` for domain conversions.
///
/// Reports failure through `Fail(E)`.
decode = <A, E>(
	codec : schema.Schema(A, E),
	row : dict.Dict(String, String)
) -> A { fail.from_result(_decode_result(codec, row)) }
