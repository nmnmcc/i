// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The driver of MySQL and MariaDB, for 'std/sql' and 'std/sql/orm':
//
//     mysql.open("mysql://ada:secret@localhost/library", () { sql.all(schemas.string, "select title from book") })
//
// Its connections use the SQL of the standard, as the other databases do: "name" is a name, 'text' is a text in which a
// backslash is only a backslash, and '||' joins texts. Times are in UTC.
//
// A statement that changes a table, such as 'create table', ends the transaction in which it runs, and MySQL keeps what
// came before. A transaction that ended in this way fails, so that nobody relies on it.

(
	open,
)

Failure = (Int, String) <- (#Fail[SqlError]) -> Never

Rows = Array[Array[sql.Value]]

connect : (String, Bool, Failure) <- (#Network, #Fail[SqlError]) -> Any =
	@extern("i_my_open", "libmariadb", pure = #True())

disconnect : (Any) -> () = @extern("i_my_close", pure = #True())
works : (Any, Int) -> Bool = @extern("i_my_works", pure = #True())

run_on : (Any, String, Array[Any], json.#Null, Failure) <- (#Fail[SqlError]) -> (Array[String], Rows, Int, Int) =
	@extern("i_my_run", pure = #True())

stream_on : [N](
	Any,
	String,
	Array[Any],
	json.#Null,
	(Array[String], Rows) <- (..N) -> (),
	Failure,
) <- (..N, #Fail[SqlError]) -> () = @extern("i_my_stream", pure = #True())

script_on : (Any, String, Failure) <- (#Fail[SqlError]) -> () = @extern("i_my_script", pure = #True())

// open calls 'body' with the database of 'url', "mysql://user:password@host:port/database", which can end with the
// parameters that the programs of MySQL have for encryption and other settings, such as "?ssl-mode=VERIFY_IDENTITY". At
// most 'connections' statements run at once. It raises 'sql.#Unreachable' before 'body' runs where the database cannot
// be reached.
//
// Each connection prepares the statements that it runs often, which saves the server from reading them again, unless
// 'prepared' is '#False()'.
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

refuse = (code : Int, message : String) <- (_ : #Fail[SqlError]) -> Never { raise(problem(code, message)) }

connection = (handle : Any) -> sql.#Connection {
	sql.#Connection(
		run = (statement, values) {
			(columns, rows, changed, id) = run_on(handle, statement, sent(values), json.#Null(), refuse)
			sql.#Answer(columns = columns, rows = rows, changed = changed, id = @if(id == 0, #None(), #Some(id)))
		},
		stream = [N](statement : String, values : Array[sql.Value], action : (sql.#Answer) <- (..N) -> ()) {
			stream_on(handle, statement, sent(values), json.#Null(), (columns : Array[String], rows : Rows) {
				action(sql.#Answer(columns = columns, rows = rows, changed = 0, id = #None()))
			}, refuse)
		},
		script = (statements) { script_on(handle, statements, refuse) },
		works  = (idle) { works(handle, idle) },
		close  = () { disconnect(handle) },
	)
}

// A pair distinguishes a decimal parameter from a text.
sent = (values : Array[sql.Value]) -> Array[Any] {
	arrays.map(values, (value) {
		value |> (number : decimals.#Decimal) { (decimal = decimals.to_text(number)) } & (other) { other }
	})
}

// See the references of the error messages of MySQL and MariaDB.
problem = (number : Int, message : String) -> SqlError {
	violation = (constraint : sql.Constraint) { sql.#Violation(message = message, constraint = constraint) }
	number
	|> (_ : 1062 | 1586) { violation("unique") }
	 & (_ : 1216 | 1217 | 1451 | 1452) { violation("foreign key") }
	 & (_ : 1048 | 1364) { violation("not null") }
	 & (_ : 3819 | 4025) { violation("check") }
	 & (_ : 1020 | 1205 | 1213 | 1317 | 1969 | 3024 | 3572) { sql.#Busy(message = message) }
	 & (_ : 0 | 1040 | 1053 | 1203 | 1927) { sql.#Unreachable(message = message) }
	 & (_) { sql.#Rejected(message = message) }
}

// An index holds at most 768 characters of a text, so there is nothing to gain from a longer 'varchar', and a row can
// hold only a few of them.
type_of = (kind : sql.Kind, longest : Option[Int]) -> String {
	kind
	|> ("integer") { "bigint" }
	 & ("boolean") { "boolean" }
	 & ("float") { "double" }
	 // The most digits that MySQL keeps, 35 of them before the point.
	 & ("decimal") { "decimal(65, 30)" }
	 & ("text") {
		longest |> (#Some(length) ? length <= 768) { "varchar(" <> show(length) <> ")" } & (_) { "longtext" }
	 }
	 & ("bytes") { "longblob" }
	 // The type 'json' of MySQL changes what it holds, so that a value is not equal to itself any more.
	 & ("json") { "longtext" }
	 & ("time") { "datetime(6)" }
	 & ("date") { "date" }
	 & ("uuid") { "char(36)" }
}

// The types that hold the same values for a program. A type that is in none of them, such as an enumeration, is read
// and written as a text.
families = arrays.of(
	arrays.of("bigint", "int", "mediumint", "smallint", "tinyint", "year"),
	arrays.of("boolean", "bool"),
	arrays.of("double", "float"),
	arrays.of("decimal", "numeric"),
	arrays.of("longblob", "mediumblob", "blob", "tinyblob", "varbinary", "binary"),
	arrays.of("datetime", "timestamp"),
	arrays.of("date"),
)

// The family of a type, or nothing for the types that are read and written as a text.
family = (type : String) -> Option[Int] {
	// MySQL has no other boolean than this.
	name = @if(type == "tinyint(1)", "boolean", strings.trim(regex.replace(type, "\\([^)]*\\)| unsigned| zerofill", "")))
	arrays.find_index(families, (members) { arrays.contains(members, name) })
}

// The SQL of a text. MySQL cannot read its own copy of a default that has a quotation mark or a backslash, such as
// "('it''s')".
literal = (text : String) -> String {
	@if(
		regex.is_match(text, "['\\\\]"),
		"convert(x'" <> encoding.to_hex(encoding.to_utf8(text)) <> "' using utf8mb4)",
		sql.quoted(text),
	)
}

dialect = sql.#Dialect(
	name = "mysql",
	begin = (isolation) {
		level = isolation
			|> (_ : sql.#Usual) { "" }
			 & (_ : sql.#Snapshot) { "set transaction isolation level repeatable read; " }
			 & (_ : sql.#Serializable) { "set transaction isolation level serializable; " }
		level <> "start transaction; savepoint i_transaction"
	},
	// The savepoint is not there any more when a statement has ended the transaction.
	commit = "release savepoint i_transaction; commit",
	// A lock belongs to the server, so its name has that of the database. Changes to tables end the transaction.
	lock = #Some("do get_lock(sha1(concat('i_migrations ', database())), 1000000)"),
	unlock = #Some(
		"do release_lock(sha1(concat('i_migrations ', database()))); start transaction; savepoint i_transaction",
	),
	locks_rows       = #True(),
	returning        = #False(),
	no_values        = "() values ()",
	kind             = type_of,
	key              = "bigint auto_increment primary key",
	declares_indexes = #True(),
	// Texts are equal only if they have the same characters, as in the other databases. The first comment is for MySQL,
	// and the second is for MariaDB, which has another name for it.
	options = " character set utf8mb4 /*!80017 collate utf8mb4_0900_bin */ /*M!100200 collate utf8mb4_nopad_bin */",
	fits    = (wanted, actual) { family(wanted) == family(actual) },
	text    = literal,
	bytes   = (digits) { "x'" <> digits <> "'" },
	time    = "yyyy-MM-dd HH:mm:ss.fff",
	// The driver sends it as a number: with a text, MySQL compares some expressions of decimals as two 'Float' values.
	decimal = (number) -> sql.Value { number },
	columns = strings.join(
		arrays.of(
			"select column_name, column_type, is_nullable = 'NO', column_key = 'PRI' from information_schema.columns",
			"where table_schema = database() and table_name = ? order by ordinal_position",
		),
		" ",
	),
	indexes = strings.join(
		arrays.of(
			"select index_name, 1 - non_unique, column_name from information_schema.statistics",
			"where table_schema = database() and table_name = ? order by index_name, seq_in_index",
		),
		" ",
	),
	foreign_keys = strings.join(
		arrays.of(
			"select column_name, referenced_table_name, referenced_column_name from information_schema.key_column_usage",
			"where table_schema = database() and table_name = ? and referenced_table_name is not null",
		),
		" ",
	),
	alters_keys = #True(),
	// A row that is there already is a violation. MySQL can ignore it only together with other mistakes.
	instead = (_keys, changes) {
		@if(arrays.is_empty(changes), #None(), #Some(" on duplicate key update " <> strings.join(changes, ", ")))
	},
	proposed = (column) { "values(" <> column <> ")" },
)
