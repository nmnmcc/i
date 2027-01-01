// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The driver of PostgreSQL, for 'std/sql' and 'std/sql/orm':
//
//     postgresql.open("postgresql://ada:secret@localhost/library", () {
//         sql.all(schemas.string, "select title from book")
//     })
//
// A statement has its parameters as '?', and an operator that contains a question mark is written with two, as in
// "tags ?? 'new'". PostgreSQL decides from the statement what type a parameter has, as it does for a literal in quotes.
//
// When a statement fails in a transaction, PostgreSQL refuses the ones that follow, and a function that returns
// nevertheless fails instead of losing its changes unnoticed. To go on after a failure, such as that of a name that is
// taken, make what can fail a transaction of its own, which is a savepoint of the outer one.

(
	open,
)

Failure = (String, String) <- (#Fail[SqlError]) -> Never

Rows = Array[Array[sql.Value]]

connect : (String, Bool, Failure) <- (#Network, #Fail[SqlError]) -> Any = @extern("i_pg_open", "libpq", pure = #True())
disconnect : (Any) -> () = @extern("i_pg_close", pure = #True())
works : (Any, Int) -> Bool = @extern("i_pg_works", pure = #True())

run_on : (Any, String, Array[Any], json.#Null, Failure) <- (#Fail[SqlError]) -> (Array[String], Rows, Int, Int) =
	@extern("i_pg_run", pure = #True())

stream_on : [N](
	Any,
	String,
	Array[Any],
	json.#Null,
	(Array[String], Rows) <- (..N) -> (),
	Failure,
) <- (..N, #Fail[SqlError]) -> () = @extern("i_pg_stream", pure = #True())

script_on : (Any, String, Failure) <- (#Fail[SqlError]) -> () = @extern("i_pg_script", pure = #True())

// open calls 'body' with the database of 'url', "postgresql://user:password@host:port/database", which can end with the
// parameters of 'libpq' for encryption and other settings, such as "?sslmode=verify-full". At most 'connections'
// statements run at once. It raises 'sql.#Unreachable' before 'body' runs where the database cannot be reached.
//
// Each connection prepares the statements that it runs often, which saves the server from reading them again. A program
// that reaches PostgreSQL through something that gives each transaction another connection sets 'prepared' to
// '#False()'.
open = [A, N](
	url         : String,
	body        : () <- (..N, #Sql) -> A,
	connections : Int = 8,
	prepared    : Bool = #True(),
) <- (network : #Network) -> A {
	driver = sql.#Driver(
		connect = () { connection(connect(url, prepared, refuse) <- (network)) },
		dialect = dialect,
	)
	sql.open(driver, body, connections = connections)
}

refuse = (code : String, message : String) <- (_ : #Fail[SqlError]) -> Never { raise(problem(code, message)) }

connection = (handle : Any) -> sql.#Connection {
	sql.#Connection(
		run = (statement, values) {
			(columns, rows, changed, _) = run_on(handle, statement, values, json.#Null(), refuse)
			sql.#Answer(columns = columns, rows = rows, changed = changed, id = #None())
		},
		stream = [N](statement : String, values : Array[sql.Value], action : (sql.#Answer) <- (..N) -> ()) {
			stream_on(handle, statement, values, json.#Null(), (columns : Array[String], rows : Rows) {
				action(sql.#Answer(columns = columns, rows = rows, changed = 0, id = #None()))
			}, refuse)
		},
		script = (statements) { script_on(handle, statements, refuse) },
		works  = (idle) { works(handle, idle) },
		close  = () { disconnect(handle) },
	)
}

// See appendix A of the documentation of PostgreSQL. The first two characters of a SQLSTATE are its class.
problem = (state : String, message : String) -> SqlError {
	violation = (constraint : sql.Constraint) { sql.#Violation(message = message, constraint = constraint) }
	state
	|> ("23505") { violation("unique") }
	 & (_ : "23503" | "23001") { violation("foreign key") }
	 & ("23502") { violation("not null") }
	 & ("23514") { violation("check") }
	 & (_ : "40001" | "40P01" | "55P03" | "57014") { sql.#Busy(message = message) }
	 & (_) {
		strings.slice(state, 0, 2)
		|> ("23") { violation("other") }
		 & (_ : "08" | "53" | "57") { sql.#Unreachable(message = message) }
		 & (_) { sql.#Rejected(message = message) }
	 }
}

type_of = (kind : sql.Kind, longest : Option[Int]) -> String {
	kind
	|> ("integer") { "bigint" }
	 & ("boolean") { "boolean" }
	 & ("float") { "double precision" }
	 & ("decimal") { "numeric" }
	 & ("text") { longest |> (#Some(length)) { "varchar(" <> show(length) <> ")" } & (#None()) { "text" } }
	 & ("bytes") { "bytea" }
	 & ("json") { "jsonb" }
	 & ("time") { "timestamp with time zone" }
	 & ("date") { "date" }
	 & ("uuid") { "uuid" }
}

// The types that hold the same values for a program. A type that is in none of them, such as an enumeration, is read
// and written as a text.
families = arrays.of(
	arrays.of("bigint", "integer", "smallint"),
	arrays.of("boolean"),
	arrays.of("double precision", "real"),
	arrays.of("numeric", "decimal"),
	arrays.of("bytea"),
	arrays.of("jsonb", "json"),
	arrays.of("timestamp with time zone", "timestamp without time zone"),
	arrays.of("date"),
	arrays.of("uuid"),
)

// The family of a type, or nothing for the types that are read and written as a text.
family = (type : String) -> Option[Int] {
	name = strings.trim(regex.replace(type, "\\([^)]*\\)", ""))
	arrays.find_index(families, (members) { arrays.contains(members, name) })
}

dialect = sql.#Dialect(
	name = "postgresql",
	begin =
		  (_ : sql.#Usual) { "begin" }
		& (_ : sql.#Snapshot) { "begin isolation level repeatable read" }
		& (_ : sql.#Serializable) { "begin isolation level serializable" },
	// After a statement that failed, 'commit' alone would undo the transaction and succeed.
	commit = "select 1; commit",
	// The number stands for the migrations of i.
	lock             = #Some("select pg_advisory_xact_lock(7596549421863)"),
	unlock           = #None(),
	locks_rows       = #True(),
	returning        = #True(),
	no_values        = "default values",
	kind             = type_of,
	key              = "bigint generated by default as identity primary key",
	declares_indexes = #False(),
	options          = "",
	fits             = (wanted, actual) { family(wanted) == family(actual) },
	text             = sql.quoted,
	bytes            = (digits) { "'\\x" <> digits <> "'::bytea" },
	time             = "yyyy-MM-ddTHH:mm:ss.fffZ",
	decimal          = (number) { decimals.to_text(number) },
	columns = strings.join(
		arrays.of(
			"select a.attname::text, format_type(a.atttypid, a.atttypmod), a.attnotnull, exists (",
			"select from pg_index i where i.indrelid = a.attrelid and i.indisprimary and i.indkey::text = a.attnum::text)",
			"from pg_attribute a",
			"where a.attrelid = to_regclass(quote_ident(?)) and a.attnum > 0 and not a.attisdropped order by a.attnum",
		),
		" ",
	),
	// Indexes on expressions and partial indexes do not show what is asked for.
	indexes = strings.join(
		arrays.of(
			"select c.relname::text, i.indisunique::int, a.attname::text from pg_index i",
			"join pg_class c on c.oid = i.indexrelid",
			"join unnest(i.indkey::int2[]) with ordinality k(number, position) on true",
			"join pg_attribute a on a.attrelid = i.indrelid and a.attnum = k.number",
			"where i.indrelid = to_regclass(quote_ident(?)) and i.indpred is null and i.indexprs is null",
			"order by 1, k.position",
		),
		" ",
	),
	foreign_keys = strings.join(
		arrays.of(
			"select a.attname::text, t.relname::text, b.attname::text from pg_constraint c",
			"join pg_class t on t.oid = c.confrelid",
			"join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]",
			"join pg_attribute b on b.attrelid = c.confrelid and b.attnum = c.confkey[1]",
			"where c.conrelid = to_regclass(quote_ident(?)) and c.contype = 'f' and array_length(c.conkey, 1) = 1",
		),
		" ",
	),
	alters_keys = #True(),
	instead     = sql.on_conflict,
	proposed    = (column) { "excluded." <> column },
)
