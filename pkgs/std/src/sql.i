// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Databases that are queried with SQL. A driver opens one for the time of a function: 'std/sqlite', which needs no
// server, or the packages 'postgresql' and 'mysql'. What follows is the same for all of them:
//
//     sqlite.open("library.db", () {
//         sql.migrate(("create book", "create table book (id integer primary key, title text not null)"))
//         added = sql.execute("insert into book (title) values (?)", "Emma")
//         print(show(sql.query("select * from book where id = ?", added.id)))
//     })
//
// A statement takes its values as parameters, written '?', so that data is never read as SQL. 'all' and 'first' read
// rows with a schema, by the names of the columns. The database itself runs scripts, and transactions, whose changes
// happen together or not at all:
//
//     move = (from : Int, to : Int) <- (db : #Sql) {
//         db.transaction(() {
//             _ = sql.execute("update account set total = total - 1 where id = ?", from)
//             sql.execute("update account set total = total + 1 where id = ?", to).changed
//         })
//     }
//
// Names are quoted with '"' and texts with "'" in every database, as the standard says.

(
	std/arrays,
	(Bytes) = std/bytes,
	(#Clock) = std/clock,
	(if, show) = std/core,
	decimals = (#Decimal) = std/decimal,
	std/encoding,
	(catch, raise) = std/failures,
	std/hashes,
	(#Null, Json) = std/json,
	(csharp) = std/languages,
	(#Map) = std/maps,
	(#None, #Some, Option) = std/options,
	std/pools,
	std/regex,
	(#Error, #Ok) = std/results,
	data = std/schema,
	std/scopes,
	std/states,
	std/strings,
	(#Instant) = std/time,
)

(
	Value,
	#Answer(..),
	#Sql(..),
	#Busy(..),
	#Violation(..),
	#Unreachable(..),
	#Rejected(..),
	#Mismatch(..),
	Constraint,
	SqlError,
	#Driver(..),
	#Connection(..),
	#Dialect(..),
	Kind,
	quoted,
	on_conflict,
	Isolation,
	#Usual(..),
	#Snapshot(..),
	#Serializable(..),
	open,
	rows,
	query,
	all,
	first,
	each,
	execute,
	or_panic,
	exclusively,
	migrate,
	from_json,
	to_json,
	record_of,
	kind_of,
)

--- csharp pure
using System;
using System.Threading;
using System.Threading.Tasks;

// A value that a function can replace for its task, and for the tasks that it starts, until it returns.
sealed class Ambient(object usual)
{
    public readonly AsyncLocal<object> Replaced = new();
    public object Value => Replaced.Value ?? usual;
}

public static object Local(object value) => new Ambient(value);

public static object ValueOf(object local) => ((Ambient)local).Value;

public static async ValueTask<R> During<R>(object local, object value, Func<ValueTask<R>> body)
{
    ((Ambient)local).Replaced.Value = value;
    return await body();
}

--- i
// A value of a column, or of a parameter. What a database has beyond these is a text, a time is one of ISO 8601, a
// boolean is 0 or 1, and a decimal number is a text of its digits. An instant and a decimal can be parameters, and each
// database receives them in the way in which it compares times and numbers.
Value = Int | Float | String | Bytes | #Instant | #Decimal | #Null

// What a statement gives: the names of the columns and the rows, how many rows it changed, and the id of the row that
// was inserted last, if the database tells it. PostgreSQL does not, but every statement can end with 'returning id'.
#Answer = (columns = Array[String], rows = Array[Array[Value]], changed = Int, id = Int)

// Another transaction was in the way for too long, or both waited for each other. Trying again can succeed.
#Busy = (message = String)

// A constraint does not allow the change. A program can answer to one that is expected, such as a name that is taken:
//
//     catch(() { add_member(name) }) |> (#Error(sql.#Violation(constraint = "unique", ..))) { "It is taken." } & ...
#Violation = (message = String, constraint = Constraint)

Constraint = "unique" | "foreign key" | "not null" | "check" | "other"

// The database cannot be reached, or the connection to it was lost. Whether the last statement ran is not known then.
#Unreachable = (message = String)

// The statement or the database is not acceptable: a syntax error, an unknown table, or a file that is not a database.
#Rejected = (message = String)

// A row does not fit the schema that it is read with.
#Mismatch = (issues = Array[data.#Issue])

SqlError = #Busy | #Violation | #Unreachable | #Rejected | #Mismatch

// The database that statements go to, which a driver provides, such as 'sqlite.open'.
#Sql = (
	// Runs one statement with its values. 'all', 'first', 'query', 'rows', and 'execute' are more convenient.
	run = (String, Array[Value]) <- (#Fail[SqlError]) -> #Answer,
	// Runs one statement and calls a function with its rows as they come, some at a time. 'each' is more convenient.
	stream = [N](String, Array[Value], (#Answer) <- (..N) -> ()) <- (..N, #Fail[SqlError]) -> (),
	// Runs several statements, separated by ';', which take no values.
	script = (String) <- (#Fail[SqlError]) -> (),
	// Runs a function in a transaction: what it does with the database is kept when it returns, and undone when it
	// fails. That includes the tasks that it starts, which cannot use the database once it has returned. A transaction
	// inside another one is a savepoint of it.
	transaction = [A, N](() <- (..N) -> A, isolation : Isolation = _) <- (..N, #Fail[SqlError]) -> A,
	// How this database writes what differs from the others.
	dialect = #Dialect,
)

// What a transaction sees of others that run at the same time: what they have finished, as the database usually does it;
// nothing that was finished after its first statement; or nothing that could not also have happened with one
// transaction after the other. The last two can fail with '#Busy', and then the transaction has to run again.
Isolation = #Usual | #Snapshot | #Serializable

#Usual = ()
#Snapshot = ()
#Serializable = ()

// ---- What a driver provides ----

// A way to a database: how to connect to it, and its dialect.
#Driver = (connect = () <- (#Fail[SqlError]) -> #Connection, dialect = #Dialect)

// A connection, which one task uses at a time. It receives no instants, but the texts that the dialect makes of them, and
// decimals as the dialect makes them. A statement that is cancelled leaves it as it was, or not working.
#Connection = (
	run    = (String, Array[Value]) <- (#Fail[SqlError]) -> #Answer,
	stream = [N](String, Array[Value], (#Answer) <- (..N) -> ()) <- (..N, #Fail[SqlError]) -> (),
	script = (String) <- (#Fail[SqlError]) -> (),
	// Whether it can be used again after nobody has used it for so many milliseconds.
	works = (Int) -> Bool,
	close = () -> (),
)

// How a database writes what differs from the others.
#Dialect = (
	// "sqlite", "postgresql", or "mysql".
	name = String,
	// The statements that begin a transaction and keep its changes.
	begin  = (Isolation) -> String,
	commit = String,
	// The statements before and after what only one program can do at a time, in a transaction.
	lock   = String,
	unlock = String,
	// Whether a query locks rows with 'for update'. A database whose transactions take turns has no use for that.
	locks_rows = Bool,
	// Whether 'insert', 'update', and 'delete' can end with 'returning'.
	returning = Bool,
	// What follows 'insert into table' for a row that is only its key.
	no_values = String,
	// The type of a column, whose texts have at most so many characters if the number is not 0, and that of a key that
	// the database numbers.
	kind = (Kind, Int) -> String,
	key  = String,
	// Whether a table declares its indexes itself, as 'index name (columns)'. The others have a statement for each.
	declares_indexes = Bool,
	// What follows the parentheses of 'create table'.
	options = String,
	// Whether a column of the database, whose type is the second, holds what one of the first type does.
	fits = (String, String) -> Bool,
	// How a text is written in a statement, and how bytes are, given their hexadecimal digits.
	text  = (String) -> String,
	bytes = (String) -> String,
	// How an instant is written as a text, as a pattern of 'time.format'.
	time = String,
	// What a connection receives for a decimal: its text, or the decimal itself if the driver sends it as a number.
	decimal = (decimals.#Decimal) -> Value,
	// A query for the columns of a table, whose name is its value: the name of each, its type, whether it is never
	// NULL, and whether it is the key, as 0 or 1.
	columns = String,
	// A query for the indexes of a table, whose name is its value: the name of the index, whether it is unique, as 0 or
	// 1, and the name of a column, a row for each column in order.
	indexes = String,
	// A query for the foreign keys of a table, whose name is its value: the column, and the table and the column that it
	// refers to.
	foreign_keys = String,
	// Whether 'alter table' can add a foreign key to a column that is there.
	alters_keys = Bool,
	// What follows an 'insert' to change the row that is there instead: the columns whose values are taken, and the
	// changes, or to leave it as it is if there are none. For the latter it can be empty, and then the violation tells
	// that there is such a row. 'proposed' is the value that a column would have received.
	instead  = (Array[String], Array[String]) -> String,
	proposed = (String) -> String,
)

// What a column holds.
Kind = "integer" | "boolean" | "float" | "decimal" | "text" | "bytes" | "json" | "time" | "date" | "uuid"

// 'text' of the databases that have it as the standard does.
quoted = (text : String) -> String { "'" <> strings.replace(text, "'", "''") <> "'" }

// 'instead' of the databases that write it as "on conflict", where 'proposed' is a column of the row "excluded".
on_conflict = (keys : Array[String], changes : Array[String]) -> String {
	" on conflict (" <> strings.join(keys, ", ") <> ") do "
		<> @if(arrays.is_empty(changes), "nothing", "update set " <> strings.join(changes, ", "))
}

// ---- Sessions ----

// The connections that a task uses: those of the database, or the one of the transaction that it is in.
#Session = (connections = pools.#Pool[#Connection, SqlError], depth = Int, is_alone = Bool)

// The only connection is reading rows, so nothing else can happen on it.
#Reading = ()

// Opens a database through its driver and calls 'body' with it. At most 'connections' statements run at once.
open = [A, N](driver : #Driver, body : () <- (..N, #Sql) -> A, connections : Int = 8) -> A {
	pools.run(
		driver.connect,
		(connection : #Connection) { connection.close() },
		(all : pools.#Pool[#Connection, SqlError]) -> A {
			// A database that cannot be opened is refused before the function runs.
			lent(all, (_ : #Connection) { () })
			body() <- (service(driver.dialect, local(#Session(connections = all, depth = 0, is_alone = connections == 1))))
		},
		size  = connections,
		works = (connection : #Connection, idle : Int) -> Bool { connection.works(idle) },
	)
}

// Calls 'work' with a connection.
lent = [A, N](
	connections : pools.#Pool[#Connection, SqlError],
	work        : (#Connection) <- (..N) -> A,
) <- (fail : #Fail[SqlError]) -> A {
	connections.use(work) <- (#Fail(
		raise = (problem : SqlError | pools.#Full | pools.#Ended) -> Never {
			problem
			|> (_ : pools.#Full) { fail.raise(#Busy(message = "Every connection is in use.")) }
			 & (_ : pools.#Ended) {
				fail.raise(#Rejected(message = "The transaction that this task belongs to has ended."))
			 }
			 & (other) { fail.raise(other) }
		},
	))
}

session = (current : Any) <- (fail : #Fail[SqlError]) -> #Session {
	value_of(current)
	|> (found : #Session) -> #Session { found }
	 & (_) -> #Session {
		fail.raise(#Rejected(message = "The function that takes the rows of a statement cannot use the same connection."))
	 }
}

service = (dialect : #Dialect, current : Any) <- (clock : #Clock) -> #Sql {
	#Sql(
		run = (statement : String, values : Array[Value]) <- (_ : #Fail[SqlError]) -> #Answer {
			lent(session(current).connections, (connection : #Connection) -> #Answer { connection.run(statement, written(dialect, values)) })
		},
		stream = [N](
			statement : String,
			values    : Array[Value],
			take      : (#Answer) <- (..N) -> (),
		) <- (_ : #Fail[SqlError]) {
			here = session(current)
			lent(here.connections, (connection : #Connection) {
				connection.stream(statement, written(dialect, values), (part : #Answer) {
					@if(here.is_alone, during(current, #Reading(), () { take(part) }), take(part))
				})
			})
		},
		script = (statements : String) <- (_ : #Fail[SqlError]) {
			lent(session(current).connections, (connection : #Connection) { connection.script(statements) })
		},
		transaction = [A, N](body : () <- (..N) -> A, isolation : Isolation = #Usual()) <- (_ : #Fail[SqlError]) -> A {
			here = session(current)
			point = "savepoint i" <> show(here.depth)
			(begin, keep, undo) = @if(
				here.depth == 0,
				(dialect.begin(isolation), dialect.commit, "rollback"),
				(point, "release " <> point, "rollback to " <> point <> "; release " <> point),
			)
			lent(here.connections, (connection : #Connection) -> A {
				atomic(connection, begin, keep, undo, () -> A {
					// Its tasks take turns, and none of them can use the connection once 'body' has returned.
					pools.run(
						() { connection },
						(_ : #Connection) { () },
						(only : pools.#Pool[#Connection, SqlError]) -> A {
							during(current, #Session(connections = only, depth = here.depth + 1, is_alone = #True()), body)
						},
						size = 1,
					) <- (clock)
				})
			})
		},
		dialect = dialect,
	)
}

// The values with each instant as a text, and each decimal as the dialect sends it.
written = (dialect : #Dialect, values : Array[Value]) -> Array[Value] {
	@if(
		arrays.exists(values, (value : Value) -> Bool { value |> (_ : #Instant | #Decimal) { #True() } & (_) { #False() } }),
		arrays.map(values, (value : Value) -> Value {
			value
			|> (moment : #Instant) -> Value { time.format(moment, dialect.time) }
			 & (number : #Decimal) -> Value { dialect.decimal(number) }
			 & (other) -> Value { other }
		}),
		values,
	)
}

// Runs 'body' between the statements 'begin' and 'keep', and runs 'undo' unless all of them succeed.
atomic = [A, N](
	connection : #Connection,
	begin      : String,
	keep       : String,
	undo       : String,
	body       : () <- (..N) -> A,
) <- (_ : #Fail[SqlError]) -> A {
	states.cell(#False(), (is_kept : () -> Bool, put : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) -> A {
		scopes.ensure(
			() {
				connection.script(begin)
				result = body()
				connection.script(keep)
				put(#True())
				result
			},
			() { @if(is_kept(), (), attempted(connection, undo)) },
		)
	})
}

// The database can have ended the transaction itself, so what it says does not matter.
attempted = (connection : #Connection, statements : String) {
	catch(() { connection.script(statements) }) |> (_) { () }
}

// The rows of a query, each with its values in the order of the columns.
rows = (statement : String, ..values : Value) <- (db : #Sql) -> Array[Array[Value]] {
	db.run(statement, arrays.of(..values)).rows
}

// The rows of a query, each with its values by the names of the columns.
query = (statement : String, ..values : Value) <- (db : #Sql) -> Array[#Map[String, Value]] {
	answer = db.run(statement, arrays.of(..values))
	arrays.map(answer.rows, (found : Array[Value]) -> #Map[String, Value] {
		maps.of_array(arrays.zip(answer.columns, found))
	})
}

// The rows of a query, read with a schema: a record takes the columns by their names, a tuple by their positions, and
// any other schema reads the only column.
all = [A](row : data.#Schema[A], statement : String, ..values : Value) <- (db : #Sql) -> Array[A] {
	answer = db.run(statement, arrays.of(..values))
	arrays.map(answer.rows, reader(row, answer.columns))
}

// The first row of a query, read as by 'all', if there is one.
first = [A](row : data.#Schema[A], statement : String, ..values : Value) -> Option[A] {
	arrays.get(all(row, statement, ..values), 0)
}

// Calls a function with each row of a query, read as by 'all', and never holds more than some of them, however many there
// are:
//
//     sql.each(schema.string, (title) { print(title) }, "select title from book")
//
// The function has to use another connection for statements of its own, so it cannot run any in a transaction.
each = [A, N](
	row       : data.#Schema[A],
	take      : (A) <- (..N) -> (),
	statement : String,
	..values : Value,
) <- (db : #Sql) {
	db.stream(statement, arrays.of(..values), (part : #Answer) {
		read = reader(row, part.columns)
		arrays.each(part.rows, (found : Array[Value]) { take(read(found)) })
	})
}

// Runs a statement that changes data, such as 'insert', and tells how many rows it changed and the id of the new one.
execute = (statement : String, ..values : Value) <- (db : #Sql) -> (changed = Int, id = Int) {
	answer = db.run(statement, arrays.of(..values))
	(changed = answer.changed, id = answer.id)
}

// Runs 'body', stops with what the database raises, and passes every other failure on. It is for a place where the
// database is not expected to fail, such as a handler of a server, in which only that request fails:
//
//     sql.or_panic(() { lend(book, member) })    // raises what 'lend' raises, without 'SqlError'
or_panic = [A, E, N](body : () <- (..N, #Fail[E | SqlError]) -> A) -> A {
	catch(body)
	|> (#Ok(value)) { value }
	 & (#Error(failure)) {
		failure
		|> (broken : SqlError) { panic(show(broken)) }
		 & (other) { raise(other) }
	 }
}

// Runs a function in a transaction, while no other program does so with the same database: what changes tables, which two
// programs cannot always do at the same time. MySQL keeps each change to a table at once.
exclusively = [A, N](body : () <- (..N) -> A) <- (db : #Sql) -> A {
	scripted = (script : String) { @if(script == "", (), db.script(script)) }
	db.transaction(() {
		scripted(db.dialect.lock)
		scopes.ensure(body, () { scripted(db.dialect.unlock) })
	})
}

// Brings the database up to date. Each step has a name and a script that changes the tables, and those that have not run
// on this database yet run in order:
//
//     sql.migrate(
//         ("create book", "create table book (id integer primary key, title text not null)"),
//         ("add the year", "alter table book add column year integer"),
//     )
//
// The database keeps their names and checksums in the table 'i_migrations'. A step is never edited or removed once it
// has run: a change is a new step. Programs that start at the same time wait for each other. The steps run in one
// transaction, except in MySQL, which keeps each change to a table at once, so a step has one such change there.
migrate = (..steps : (String, String)) <- (db : #Sql, fail : #Fail[SqlError]) {
	wanted = arrays.of(..steps)
	exclusively(() {
		db.script("create table if not exists i_migrations (number integer primary key, name varchar(255) not null, checksum char(64) not null, ran_at timestamp not null default current_timestamp)")
		done = arrays.map(rows("select name, checksum from i_migrations order by number"), (row : Array[Value]) {
			(arrays.at(row, 0), arrays.at(row, 1))
		})
		arrays.each(arrays.range(0, arrays.length(done)), (index : Int) {
			differs(arrays.at(done, index), arrays.get(wanted, index))
			|> (#Some(reason)) { fail.raise(#Rejected(message = "Step " <> show(index + 1) <> " of the database " <> reason)) }
			 & (#None()) { () }
		})
		arrays.each(arrays.range(arrays.length(done), arrays.length(wanted)), (index : Int) {
			(name, script) = arrays.at(wanted, index)
			db.script(script)
			_ = execute(
				"insert into i_migrations (number, name, checksum) values (?, ?, ?)",
				index + 1,
				name,
				checksum(script),
			)
			()
		})
	})
}

checksum = (script : String) -> String { hashes.sha256(script) |> encoding.to_hex }

// Why a step that the database has had, with its name and checksum, is not that of the program.
differs = (done : (Value, Value), wanted : Option[(String, String)]) -> Option[String] {
	named = (name : Value) -> String { name |> (text : String) -> String { "'" <> text <> "'" } & (_) -> String { "''" } }
	wanted
	|> (#None()) -> Option[String] { #Some("is " <> named(done.0) <> ", which the program does not have.") }
	 & (#Some(step)) -> Option[String] {
		@if(
			done.0 != step.0,
			#Some("is " <> named(done.0) <> ", but that of the program is " <> named(step.0) <> "."),
			@if(
				done.1 == checksum(step.1),
				#None(),
				#Some("is " <> named(done.0) <> ", whose script has changed since it ran. A change is a new step."),
			),
		)
	 }
}

// What a column holds whose values a schema of this shape describes: objects, arrays, unions, and a choice of values of
// several kinds are JSON.
kind_of = (shape : data.Shape) -> Kind {
	shape
	|> (_ : data.#Integer) -> Kind { "integer" }
	 & (_ : data.#Boolean) -> Kind { "boolean" }
	 & (_ : data.#Number) -> Kind { "float" }
	 & (_ : data.#Text) -> Kind { "text" }
	 & (data.#Noted(inner, note)) -> Kind {
		note
		|> (data.#Format("byte")) -> Kind { "bytes" }
		 & (data.#Format("date-time")) -> Kind { "time" }
		 & (data.#Format("date")) -> Kind { "date" }
		 & (data.#Format("uuid")) -> Kind { "uuid" }
		 & (data.#Format("decimal")) -> Kind { "decimal" }
		 & (_) -> Kind { kind_of(inner) }
	 }
	 & (data.#Named(_, _, inner)) -> Kind { kind_of(inner) }
	 & (data.#Lazy(make)) -> Kind { kind_of(make()) }
	 & (data.#Nullable(inner)) -> Kind { kind_of(inner) }
	 & (data.#Choice(values)) -> Kind {
		kinds = arrays.distinct(arrays.map(values, (value : Json) -> Kind {
			value
			|> (_ : Int) -> Kind { "integer" }
			 & (_ : Bool) -> Kind { "boolean" }
			 & (_ : Float) -> Kind { "float" }
			 & (_ : String) -> Kind { "text" }
			 & (_) -> Kind { "json" }
		}))
		@if(arrays.length(kinds) == 1, arrays.at(kinds, 0), "json")
	 }
	 & (_) -> Kind { "json" }
}

// The value of a column that holds what a schema of this shape writes as this JSON.
from_json = (value : Json, shape : data.Shape) -> Value {
	value |> (_ : #Null) -> Value { #Null() } & (given) -> Value { stored(given, kind_of(shape)) }
}

// What makes the JSON that a schema of this shape reads from the values of a column.
to_json = (shape : data.Shape) -> (Value) -> Json {
	load = loaded(kind_of(shape))
	(value : Value) -> Json {
		value
		|> (_ : #Null) -> Json { #Null() }
		 & (moment : #Instant) -> Json { time.format(moment) }
		 & (number : #Decimal) -> Json { decimals.text(number) }
		 & (given) -> Json { load(given) }
	}
}

stored = (value : Json, kind : Kind) -> Value {
	kind
	|> ("json") -> Value { json.stringify(value) }
	 & (_) -> Value {
		value
		|> (flag : Bool) -> Value { @if(flag, 1, 0) }
		 & (number : Int) -> Value { number }
		 & (number : Float) -> Value { number }
		 & (text : String) -> Value {
			kind
			|> ("bytes") -> Value { decoded(text) }
			 & ("time") -> Value { instant(text) }
			 & ("decimal") -> Value { number_of(text) }
			 & (_) -> Value { text }
		 }
		 & (_) -> Value { json.stringify(value) }
	 }
}

// The bytes of a text in Base64.
decoded = (text : String) -> Value { encoding.from_base64(text) |> (#Some(found)) { found } & (#None()) { text } }

// The decimal of a text. A text that writes none stays a text.
number_of = (text : String) -> Value { decimals.parse(text) |> (#Some(found)) { found } & (#None()) { text } }

// The instant of a text in ISO 8601. One that is more exact than an instant stays a text.
instant = (text : String) -> Value {
	@if(regex.is_match(text, "\\.[0-9]{4}"), text, { time.parse(text) |> (#Some(found)) { found } & (#None()) { text } })
}

loaded = (kind : Kind) -> (Int | Float | String | Bytes) -> Json {
	kind
	|> ("boolean") {
		(value : Int | Float | String | Bytes) -> Json {
			value |> (number : Int) -> Json { number != 0 } & (other) -> Json { plain(other) }
		}
	}
	 & ("json") {
		(value : Int | Float | String | Bytes) -> Json {
			value |> (text : String) -> Json { parsed(text) } & (other) -> Json { plain(other) }
		}
	 }
	 // A database gives the sum of integers as a decimal, which it writes as a text.
	 & ("integer") { (value : Int | Float | String | Bytes) -> Json { exact(value, strings.parse_int) } }
	 & ("float") { (value : Int | Float | String | Bytes) -> Json { exact(value, held) } }
	 & ("decimal") {
		(value : Int | Float | String | Bytes) -> Json {
			value |> (number : Int) -> Json { show(number) } & (other) -> Json { plain(other) }
		}
	 }
	 & (_) { plain }
}

// The 'Float' of a text, if it holds every digit of it. A decimal with more stays a text, which a schema refuses,
// rather than losing digits without saying so.
held = (text : String) -> Option[Float] {
	strings.parse_float(text)
	|> (#Some(number)) -> Option[Float] {
		decimals.parse(text) == decimals.parse(show(number)) |> (#True()) { #Some(number) } & (#False()) { #None() }
	}
	 & (#None()) -> Option[Float] { #None() }
}

exact = (value : Int | Float | String | Bytes, parse : (String) -> Option[Int | Float]) -> Json {
	value
	|> (text : String) -> Json { parse(text) |> (#Some(number)) -> Json { number } & (#None()) -> Json { text } }
	 & (other) -> Json { plain(other) }
}

plain = (value : Int | Float | String | Bytes) -> Json {
	value
	|> (data : Bytes) -> Json { encoding.to_base64(data) }
	 & (number : Int) -> Json { number }
	 & (number : Float) -> Json { number }
	 & (text : String) -> Json { text }
}

// Text that is not JSON stays text, and the schema says what is wrong with it.
parsed = (text : String) -> Json {
	catch(() { json.parse(text) }) |> (#Ok(found)) -> Json { found } & (#Error(_)) -> Json { text }
}

// The shape under its names.
bare = (shape : data.Shape) -> data.Shape {
	shape
	|> (data.#Named(_, _, inner)) -> data.Shape { bare(inner) }
	 & (data.#Lazy(make)) -> data.Shape { bare(make()) }
	 & (_) -> data.Shape { shape }
}

// What makes the JSON object of the values of these columns, which start at an index of a row. Every row has the same
// names, so their map is made once, and a row only replaces what is in it.
record_of = (columns : Array[(String, data.Shape)]) -> (Array[Value], Int) -> Json {
	places = maps.of_array(arrays.map_indexed(columns, (index : Int, column : (String, data.Shape)) {
		(column.0, (index = index, load = to_json(column.1)))
	}))
	(values : Array[Value], from : Int) -> Json {
		maps.map_values(places, (place : (index = Int, load = (Value) -> Json)) -> Json {
			place.load(arrays.at(values, from + place.index))
		})
	}
}

// What reads the rows that have these columns with a schema.
reader = [A](row : data.#Schema[A], columns : Array[String]) -> (Array[Value]) <- (#Fail[SqlError]) -> A {
	document = bare(row.shape)
		|> (data.#Object(members)) -> (Array[Value]) -> Json {
			record = record_of(arrays.map(columns, (name : String) { (name, member(members, name)) }))
			(found : Array[Value]) -> Json { record(found, 0) }
		}
		 & (data.#Tuple(items)) -> (Array[Value]) -> Json {
			loads = arrays.map(items, to_json)
			(found : Array[Value]) -> Json {
				arrays.map_indexed(found, (index : Int, value : Value) -> Json {
					arrays.get(loads, index) |> (#Some(load)) -> Json { load(value) } & (#None()) -> Json { to_json(data.#Anything())(value) }
				})
			}
		 }
		 & (other) -> (Array[Value]) -> Json {
			load = to_json(other)
			(found : Array[Value]) -> Json { load(arrays.at(found, 0)) }
		 }
	(found : Array[Value]) <- (fail : #Fail[SqlError]) -> A {
		data.validate(row, document(found)) |> (#Ok(made)) { made } & (#Error(issues)) { fail.raise(#Mismatch(issues = issues)) }
	}
}

member = (members : Array[(String, data.Shape)], name : String) -> data.Shape {
	arrays.find(members, (entry : (String, data.Shape)) -> Bool { entry.0 == name })
	|> (#Some(entry)) -> data.Shape { entry.1 }
	 & (#None()) -> data.Shape { data.#Anything() }
}
