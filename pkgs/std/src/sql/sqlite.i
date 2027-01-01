// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// SQLite, the database that comes with the system. A database is a file, or lives in memory for the time of a function,
// which is all that a test needs:
//
//     sqlite.open("library.db", () { sql.all(schemas.string, "select title from book") })
//     sqlite.memory(() { sql.rows("select 1") })
//
// See 'std/sql' for what a function can do with it. SQLite has no decimal numbers: a column of them is
// 'decimaltext collate decimal', which holds the text of each and orders it as the number. Its arithmetic is that of
// 'Float', so compute in the program what must be exact.
//
// A database has one writer at a time: the writers of a program take turns in the order in which they come, so that
// none waits while later ones go first, and readers do not wait. A writer waits for up to five seconds for its turn, or
// for another program, and then fails with '#Busy'. Foreign keys are checked. A transaction is always '#Serializable'.

(
	std/collections/arrays,
	(if) = std/core,
	std/data/decimals,
	(#Null) = std/data/json,
	std/data/strings,
	(raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Sql, SqlError) = std/sql,
)

(
	open,
	memory,
)

Failure = (Int, String) <- (#Fail[SqlError]) -> Never

Rows = Array[Array[sql.Value]]

connect : (String, Failure) <- (#Foreign, #Fail[SqlError]) -> Any = @extern("i_p_sqlite_open", pure = #True())
connect_memory : (Failure) <- (#Fail[SqlError]) -> Any = @extern("i_p_sqlite_memory", pure = #True())
disconnect : (Any) -> () = @extern("i_p_sqlite_close", pure = #True())

run_on : (Any, String, Array[sql.Value], #Null, Failure) <- (#Fail[SqlError]) -> (Array[String], Rows, Int, Int) =
	@extern("i_p_sqlite_run", pure = #True())

stream_on : [N](
	Any,
	String,
	Array[sql.Value],
	#Null,
	(Array[String], Rows) <- (..N) -> (),
	Failure,
) <- (..N, #Fail[SqlError]) -> () = @extern("i_p_sqlite_stream", pure = #True())

script_on : (Any, String, Failure) <- (#Fail[SqlError]) -> () = @extern("i_p_sqlite_script", pure = #True())

// open opens the database in the file at 'path', which is created if it is not there, and calls 'body' with it. At most
// 'connections' statements run at once, and while a transaction writes, others can still read.
open = [A, N](path : String, body : () <- (..N, #Sql) -> A, connections : Int = 8) <- (foreign : #Foreign) -> A {
	open_with(() { connect(path, refuse) <- (foreign) }, body, connections)
}

// memory calls 'body' with a new database in memory, which is gone when 'body' returns.
memory = [A, N](body : () <- (..N, #Sql) -> A) -> A { open_with(() { connect_memory(refuse) }, body, connections = 1) }

// Translate the extended code returned by SQLite into a failure of the library.
refuse = (code : Int, message : String) <- (_ : #Fail[SqlError]) -> Never { raise(failure_of(code, message)) }

// Calls 'body' with a database whose connections 'link' makes.
open_with = [A, N](link : () <- (#Fail[SqlError]) -> Any, body : () <- (..N, #Sql) -> A, connections : Int) -> A {
	driver = sql.#Driver(connect = () { connection(link()) }, dialect = dialect)
	sql.open(driver, body, connections = connections)
}

// The connection of 'std/sql' for a SQLite handle.
connection = (handle : Any) -> sql.#Connection {
	sql.#Connection(
		run = (statement, values) {
			(columns, rows, changed, id) = run_on(handle, statement, values, #Null(), refuse)
			// SQLite says 0 where nothing has been inserted.
			sql.#Answer(columns = columns, rows = rows, changed = changed, id = @if(id == 0, #None(), #Some(id)))
		},
		stream = [N](statement : String, values : Array[sql.Value], action : (sql.#Answer) <- (..N) -> ()) {
			stream_on(handle, statement, values, #Null(), (columns : Array[String], rows : Array[Array[sql.Value]]) {
				action(sql.#Answer(columns = columns, rows = rows, changed = 0, id = #None()))
			}, refuse)
		},
		script = (statements) { script_on(handle, statements, refuse) },
		works  = (_) { #True() },
		close  = () { disconnect(handle) },
	)
}

// The failure that a refusal of SQLite means.
failure_of = (code : Int, message : String) -> SqlError {
	code % 256
	|> (_ : 5 | 6) { sql.#Busy(message = message) }
	 & (19) { sql.#Violation(message = message, constraint = constraint_of(code)) }
	 & (_) { sql.#Rejected(message = message) }
}

// The type of a column of the kind. SQLite limits the length of no text.
type_name = (kind : sql.Kind, _length : Option[Int]) -> String {
	kind
	|> (_ : "integer" | "boolean") { "integer" }
	 & ("float") { "real" }
	 & ("decimal") { decimal_type }
	 & ("bytes") { "blob" }
	 & (_ : "text" | "json" | "time" | "date" | "uuid") { "text" }
}

// A column of decimals, whose values are texts. 'pragma_table_info' does not say the collation of a column, so the name
// of its type does.
decimal_type = "decimaltext collate decimal"

// Affinity is how SQLite keeps and compares the values of a column.
Affinity = "integer" | "text" | "blob" | "real" | "numeric"

// What SQLite makes of the name of a type: the first of these that the name contains decides.
affinities : Array[(String, Affinity)] = arrays.of(
	("int", "integer"),
	("char", "text"),
	("clob", "text"),
	("text", "text"),
	("blob", "blob"),
	("real", "real"),
	("floa", "real"),
	("doub", "real"),
)

affinity = (declaration : String) -> Affinity {
	name = strings.to_lower(declaration)
	arrays.find(affinities, ((part, _)) { strings.contains(name, part) })
	|> (#Some((_, known))) { known }
	 & (#None()) { @if(name == "", "blob", "numeric") }
}

// The constraint that an extended code of SQLite names.
constraint_of : (Int) -> sql.Constraint =
	  (_ : 1555 | 2067) { "unique" }
	& (787) { "foreign key" }
	& (1299) { "not null" }
	& (275) { "check" }
	& (_) { "other" }

// Defined last, because it uses the functions above. Keys are "autoincrement", without which SQLite gives the number of
// the last removed row again, unlike other databases.
dialect = sql.#Dialect(
	name = "sqlite",
	// A writer takes its place at once, so that two cannot wait for each other.
	begin            = (_) { "begin immediate" },
	commit           = "commit",
	lock             = #None(),
	unlock           = #None(),
	locks_rows       = #False(),
	returning        = #True(),
	no_values        = "default values",
	kind             = type_name,
	key              = "integer primary key autoincrement",
	declares_indexes = #False(),
	options          = "",
	fits = (wanted, actual) {
		(wanted_affinity, actual_affinity) = (affinity(wanted), affinity(actual))
		// Without its collation, a column of decimals would compare them as texts.
		@if(
			wanted == decimal_type,
			strings.to_lower(actual) == "decimaltext",
			wanted_affinity == actual_affinity
				|| actual_affinity == "numeric" && { wanted_affinity == "integer" || wanted_affinity == "real" },
		)
	},
	// Times are compared as texts, so all of them have as many digits.
	time    = "yyyy-MM-ddTHH:mm:ss.fffZ",
	decimal = decimals.to_text,
	text    = sql.quoted,
	bytes   = (digits) { "x'" <> digits <> "'" },
	// SQLite does not say of the key that it is never NULL.
	columns      = "select name, type, \"notnull\" or pk > 0, pk > 0 from pragma_table_info(?)",
	indexes      = "select i.name, i.\"unique\", c.name from pragma_index_list(?) i, pragma_index_info(i.name) c where not i.partial order by i.name, c.seqno",
	foreign_keys = "select \"from\", \"table\", \"to\" from pragma_foreign_key_list(?)",
	alters_keys  = #False(),
	instead      = sql.on_conflict,
	proposed     = (column) { "excluded." <> column },
)
