// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Databases that are queried with SQL. A driver opens one for the time of a function: 'std/sql/sqlite', which needs no
// server, or the packages 'postgresql' and 'mysql'. What follows is the same for all of them:
//
//     sqlite.open("library.db", () {
//         sql.migrate(("create book", "create table book (id integer primary key, title text not null)"))
//         added = sql.execute("insert into book (title) values (?)", "Emma")
//         print(show(sql.query("select * from book where id = ?", options.or_panic(added.id))))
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
// What goes wrong with a database is a failure of 'SqlError', which 'or_panic' turns into a panic where nothing can
// answer it. Names are quoted with '"' and texts with "'" in every database, as the standard says.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/pools,
	std/concurrency/scopes,
	std/concurrency/states,
	(bound, if, show) = std/core,
	(Bytes) = std/data/bytes,
	(#Decimal) = std/data/decimals,
	std/data/encoding,
	std/data/hashes,
	(#Null, Json) = std/data/json,
	std/data/regex,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Clock) = std/system/clock,
	(#Instant) = std/system/time,
)

(
	Value,
	#Answer(..),
	#Busy(..),
	#Violation(..),
	Constraint,
	#Unreachable(..),
	#Rejected(..),
	#Mismatch(..),
	SqlError,
	#Sql(..),
	Isolation,
	#Usual(..),
	#Snapshot(..),
	#Serializable(..),
	#Driver(..),
	#Connection(..),
	#Dialect(..),
	Kind,
	quoted,
	on_conflict,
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
	kind_of,
	from_json,
	to_json,
	record_of,
)

--- csharp pure
using System;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;

public static object Local(object value) => new Ambient(value);

public static object ValueOf(object local) => ((Ambient)local).Value;

public static ValueTask<A> Bind<A>(object local, object value, Func<ValueTask<A>> body) =>
    ((Ambient)local).During(value, body);

--- i
// Value is what a column holds, and what a parameter of a statement can be. What a database has beyond these is a text:
// a time is one of ISO 8601, a boolean is 0 or 1, and a decimal number is a text of its digits. An instant and a
// decimal can be parameters, and each database receives them in the way in which it compares times and numbers.
Value = Int | Float | String | Bytes | #Instant | #Decimal | #Null

// An #Answer is what a statement gives: the names of the columns and the rows, how many rows it changed, and the id of
// the row that was inserted last, if the database tells it. PostgreSQL does not, but every statement can end with
// 'returning id'.
#Answer = (columns = Array[String], rows = Array[Array[Value]], changed = Int, id = Option[Int])

// #Busy says that another transaction was in the way for too long, that both waited for each other, or that every
// connection stayed in use. Trying again can succeed.
#Busy = (message = String)

// #Violation says that a constraint does not allow the change. A program can answer one that it expects, such as a name
// that is taken:
//
//     catch(() { add_member(name) }) |> (#Error(sql.#Violation(constraint = "unique", ..))) { "It is taken." } & ...
#Violation = (message = String, constraint = Constraint)

// Constraint is the kind of a constraint of a table.
Constraint = "unique" | "foreign key" | "not null" | "check" | "other"

// #Unreachable says that the database cannot be reached, or that the connection to it was lost. Whether the last
// statement ran is not known then.
#Unreachable = (message = String)

// #Rejected says that the statement or the database is not acceptable: a syntax error, an unknown table, or a file that
// is not a database.
#Rejected = (message = String)

// #Mismatch says that a row does not fit the schema that it is read with.
#Mismatch = (issues = Array[schemas.#Issue])

// SqlError is what a database raises.
SqlError = #Busy | #Violation | #Unreachable | #Rejected | #Mismatch

// A #Sql is the database that statements go to, which a driver provides, such as 'sqlite.open'.
#Sql = (
	// run runs one statement with its values. 'all', 'first', 'query', 'rows', and 'execute' are more convenient.
	run = (String, Array[Value]) <- (#Fail[SqlError]) -> #Answer,
	// stream runs one statement and calls a function with its rows as they come, some at a time. 'each' is more
	// convenient.
	stream = [N](String, Array[Value], (#Answer) <- (..N) -> ()) <- (..N, #Fail[SqlError]) -> (),
	// script runs several statements, separated by ';', which take no values.
	script = (String) <- (#Fail[SqlError]) -> (),
	// transaction runs a function in a transaction: what it does with the database is kept when it returns, and undone
	// when it fails. That includes the tasks that it starts, which cannot use the database once it has returned: one
	// that does, as a task can that is started in a scope outside the transaction, makes the program panic. A
	// transaction inside another one is a savepoint of it.
	transaction = [A, N](() <- (..N) -> A, isolation : Isolation = _) <- (..N, #Fail[SqlError]) -> A,
	// dialect is how this database writes what differs from the others.
	dialect = #Dialect,
)

// Isolation is what a transaction sees of the others that run at the same time: with '#Usual', what they have finished,
// as the database usually does it; with '#Snapshot', nothing that was finished after its first statement; and with
// '#Serializable', nothing that could not also have happened with one transaction after the other. The last two can
// fail with '#Busy', and then the transaction has to run again.
Isolation = #Usual | #Snapshot | #Serializable

#Usual = ()
#Snapshot = ()
#Serializable = ()

// ---- What a driver provides ----

// A #Driver is a way to a database: how to connect to it, and its dialect.
#Driver = (connect = () <- (#Fail[SqlError]) -> #Connection, dialect = #Dialect)

// A #Connection is a connection to a database, which one task uses at a time. It receives no instants, but the texts
// that the dialect makes of them, and decimals as the dialect makes them. A statement that is cancelled leaves it as it
// was, or not working.
#Connection = (
	// run runs one statement with its values.
	run = (String, Array[Value]) <- (#Fail[SqlError]) -> #Answer,
	// stream runs one statement and calls a function with its rows as they come, some at a time.
	stream = [N](String, Array[Value], (#Answer) <- (..N) -> ()) <- (..N, #Fail[SqlError]) -> (),
	// script runs several statements, separated by ';', which take no values.
	script = (String) <- (#Fail[SqlError]) -> (),
	// works reports whether the connection can be used again after nobody has used it for so many milliseconds.
	works = (Int) -> Bool,
	// close closes the connection.
	close = () -> (),
)

// A #Dialect is how a database writes what differs from the others.
#Dialect = (
	// name is "sqlite", "postgresql", or "mysql".
	name = String,
	// begin gives the statements that begin a transaction, and commit those that keep its changes.
	begin  = (Isolation) -> String,
	commit = String,
	// lock and unlock are the statements before and after what only one program can do at a time, in a transaction, if
	// the database needs any.
	lock   = Option[String],
	unlock = Option[String],
	// locks_rows says whether a query locks rows with 'for update'. A database whose transactions take turns has no use
	// for that.
	locks_rows = Bool,
	// returning says whether 'insert', 'update', and 'delete' can end with 'returning'.
	returning = Bool,
	// no_values follows 'insert into table' for a row that is only its key.
	no_values = String,
	// kind gives the type of a column of a kind, whose texts have at most so many characters if a number is given, and
	// key that of a key that the database numbers.
	kind = (Kind, Option[Int]) -> String,
	key  = String,
	// declares_indexes says whether a table declares its indexes itself, as 'index name (columns)'. The others have a
	// statement for each.
	declares_indexes = Bool,
	// options follows the parentheses of 'create table'.
	options = String,
	// fits reports whether a column of the database, whose type is 'actual', holds what one of the type 'wanted' does.
	fits = (wanted : String, actual : String) -> Bool,
	// text writes a text in a statement, and bytes writes bytes, given their hexadecimal digits.
	text  = (String) -> String,
	bytes = (String) -> String,
	// time is how an instant is written as a text, as a pattern of 'time.format'.
	time = String,
	// decimal gives what a connection receives for a decimal: its text, or the decimal itself if the driver sends it as
	// a number.
	decimal = (#Decimal) -> Value,
	// columns is a query for the columns of a table, whose name is its value: the name of each, its type, whether it is
	// never NULL, and whether it is the key, as 0 or 1.
	columns = String,
	// indexes is a query for the indexes of a table, whose name is its value: the name of the index, whether it is
	// unique, as 0 or 1, and the name of a column, a row for each column in order.
	indexes = String,
	// foreign_keys is a query for the foreign keys of a table, whose name is its value: the column, and the table and
	// the column that it refers to.
	foreign_keys = String,
	// alters_keys says whether 'alter table' can add a foreign key to a column that is there.
	alters_keys = Bool,
	// instead follows an 'insert' to change the row that is there instead, given the columns whose values are taken and
	// the changes, or to leave it as it is if there are none. For the latter it can be '#None', and then the violation
	// tells that there is such a row. proposed gives the value that a column would have received.
	instead  = (keys : Array[String], changes : Array[String]) -> Option[String],
	proposed = (String) -> String,
)

// Kind is what a column holds.
Kind = "integer" | "boolean" | "float" | "decimal" | "text" | "bytes" | "json" | "time" | "date" | "uuid"

// quoted returns 'text' as a literal of SQL, as the databases write it that do so as the standard does. It is the
// 'text' of their dialects.
quoted = (text : String) -> String { "'" <> strings.replace(text, "'", "''") <> "'" }

// on_conflict is the 'instead' of the databases that write it as "on conflict", where 'proposed' is a column of the row
// "excluded". The row is there already if it has the values of the columns 'keys'.
on_conflict = (keys : Array[String], changes : Array[String]) -> Option[String] {
	clause = @if(arrays.is_empty(changes), "nothing", "update set " <> strings.join(changes, ", "))
	#Some(" on conflict (" <> strings.join(keys, ", ") <> ") do " <> clause)
}

// ---- Sessions ----

// #Session is where the statements of a task go: the connections of the database, or the one of the transaction that it
// is in. 'depth' counts the transactions around it, 'is_alone' says that there is only one connection, and 'has_ended'
// reports whether the database is closed, or the transaction has ended.
#Session = (connections = pools.#Pool[#Connection, SqlError], depth = Int, is_alone = Bool, has_ended = () -> Bool)

// #Reading says that the only connection is reading rows, so nothing else can happen on it.
#Reading = ()

// open opens a database through 'driver' and calls 'body' with it. At most 'connections' statements run at once, and
// one that waits too long for a connection raises '#Busy'; a 'connections' below 1 panics. A database that cannot be
// opened is refused before 'body' runs. Once 'body' has returned, the database is closed, and a task that still uses it
// makes the program panic.
open = [A, N](driver : #Driver, body : () <- (..N, #Sql) -> A, connections : Int = 8) -> A {
	pools.run(
		driver.connect,
		(connection) { connection.close() },
		(pool) {
			// A database that cannot be opened is refused before the function runs.
			lend(pool, (_) { () })
			track_end((has_ended) {
				here = #Session(connections = pool, depth = 0, is_alone = connections == 1, has_ended = has_ended)
				body() <- (service(driver.dialect, local(here)))
			})
		},
		size  = connections,
		works = (connection, idle) { connection.works(idle) },
	)
}

// Calls 'body' with a function that reports whether 'body' has ended.
track_end = [A, N](body : (() -> Bool) <- (..N) -> A) -> A {
	states.cell[Bool, _](#False(), (has_ended, put, _) {
		scopes.ensure(() { body(has_ended) }, () { put(#True()) })
	})
}

// Calls 'body' with a connection.
lend = [A, N](
	connections : pools.#Pool[#Connection, SqlError],
	body        : (#Connection) <- (..N) -> A,
) <- (fail : #Fail[SqlError]) -> A {
	// 'bound' gives 'body' the services of this call, so its failures go to the caller and not to the '#Fail' below,
	// which only answers those of the pool.
	kept = bound(body)
	connections.use(kept) <- (#Fail(
		raise = (failure : SqlError | pools.#Full) -> Never {
			failure
			|> (_ : pools.#Full) { fail.raise(#Busy(message = "Every connection is in use.")) }
			 & (other : SqlError) { fail.raise(other) }
		},
	))
}

// The connections of a session. A task that uses them after their database is closed, or their transaction has ended,
// was not waited for, which is a mistake of the program.
connections_of = (here : #Session) -> pools.#Pool[#Connection, SqlError] {
	@if(
		here.has_ended(),
		panic(
			@if(
				here.depth == 0,
				"sql.open: the database is closed, because the function that was given to 'open' has returned. Wait for the task in that function.",
				"sql.transaction: the task uses the database of a transaction that has ended. Wait for the task in the transaction, as 'tasks.both' does, or start it outside the transaction.",
			),
		),
		here.connections,
	)
}

// The session of the task that runs. A function that takes the rows of the only connection has none.
session = (current : Any) <- (_ : #Fail[SqlError]) -> #Session {
	value_of(current)
	|> (here : #Session) { here }
	 & (_) {
		raise(#Rejected(message = "The function that takes the rows of a statement cannot use the same connection."))
	 }
}

// The '#Sql' of a database, whose statements go to the connections of the session that 'current' holds.
service = (dialect : #Dialect, current : Any) <- (clock : #Clock) -> #Sql {
	#Sql(
		run = (statement, values) {
			lend(connections_of(session(current)), (connection) { connection.run(statement, convert(values, dialect)) })
		},
		stream = [N](statement : String, values : Array[Value], action : (#Answer) <- (..N) -> ()) {
			here = session(current)
			lend(connections_of(here), (connection) {
				connection.stream(statement, convert(values, dialect), (part : #Answer) {
					@if(here.is_alone, bind(current, #Reading(), () { action(part) }), action(part))
				})
			})
		},
		script = (statements) { lend(connections_of(session(current)), (connection) { connection.script(statements) }) },
		transaction = [A, N](body : () <- (..N) -> A, isolation : Isolation = #Usual()) {
			here = session(current)
			point = "savepoint i" <> show(here.depth)
			(begin, keep, undo) = @if(
				here.depth == 0,
				(dialect.begin(isolation), dialect.commit, "rollback"),
				(point, "release " <> point, "rollback to " <> point <> "; release " <> point),
			)
			lend(connections_of(here), (connection) {
				transact(connection, begin, keep, undo, () {
					// Its tasks take turns, and none of them can use the connection once 'body' has returned.
					pools.run(
						() { connection },
						(_) { () },
						(only) {
							track_end((has_ended) {
								inside = #Session(connections = only, depth = here.depth + 1, is_alone = #True(), has_ended = has_ended)
								bind(current, inside, body)
							})
						},
						size = 1,
					) <- (clock)
				})
			})
		},
		dialect = dialect,
	)
}

// The values with each instant and each decimal as the dialect sends it.
convert = (values : Array[Value], dialect : #Dialect) -> Array[Value] {
	// Most statements have neither, and then the array is not copied.
	@if(
		arrays.exists(values, (value) { value |> (_ : #Instant | #Decimal) { #True() } & (_) { #False() } }),
		arrays.map(values, (value : Value) -> Value {
			value
			|> (moment : #Instant) { time.format(moment, dialect.time) }
			 & (number : #Decimal) { dialect.decimal(number) }
			 & (other : Int | Float | String | Bytes | #Null) { other }
		}),
		values,
	)
}

// Runs 'body' between the statements 'begin' and 'keep', and runs 'undo' unless all of them succeed.
transact = [A, N](
	connection : #Connection,
	begin      : String,
	keep       : String,
	undo       : String,
	body       : () <- (..N) -> A,
) <- (_ : #Fail[SqlError]) -> A {
	states.cell[Bool, _](#False(), (is_kept, put, _) {
		scopes.ensure(
			() {
				connection.script(begin)
				result = body()
				connection.script(keep)
				put(#True())
				result
			},
			() { @if(is_kept(), (), attempt(connection, undo)) },
		)
	})
}

// Runs statements and drops their failure: the database can have ended the transaction itself, so what it says does not
// matter.
attempt = (connection : #Connection, statements : String) {
	catch(() { connection.script(statements) }) |> (#Ok(_)) { () } & (#Error(_ : SqlError)) { () }
}

// rows returns the rows of a query, each with its values in the order of the columns.
rows = (statement : String, ..values : Value) <- (db : #Sql) -> Array[Array[Value]] {
	db.run(statement, arrays.of(..values)).rows
}

// query returns the rows of a query, each with its values by the names of the columns.
query = (statement : String, ..values : Value) <- (db : #Sql) -> Array[#Map[String, Value]] {
	answer = db.run(statement, arrays.of(..values))
	arrays.map(answer.rows, (row) { maps.from_array(arrays.zip(answer.columns, row)) })
}

// all returns the rows of a query, read with the schema 'row': a record takes the columns by their names, a tuple by
// their positions, and any other schema reads the only column. A row that does not fit raises '#Mismatch'.
all = [A](row : schemas.#Schema[A], statement : String, ..values : Value) <- (db : #Sql) -> Array[A] {
	answer = db.run(statement, arrays.of(..values))
	arrays.map(answer.rows, reader(row, answer.columns))
}

// first returns the first row of a query, read as by 'all', if there is one.
first = [A](row : schemas.#Schema[A], statement : String, ..values : Value) -> Option[A] {
	arrays.get(all(row, statement, ..values), 0)
}

// each calls 'action' with the rows of a query, one after the other, read as by 'all', and never holds more than some
// of them, however many there are:
//
//     sql.each(schemas.string, print, "select title from book")
//
// 'action' has to use another connection for statements of its own, so it cannot run any in a transaction.
each = [A, N](
	row       : schemas.#Schema[A],
	action    : (A) <- (..N) -> (),
	statement : String,
	..values : Value,
) <- (db : #Sql) -> () {
	db.stream(statement, arrays.of(..values), (part : #Answer) {
		read = reader(row, part.columns)
		arrays.each(part.rows, (cells) { action(read(cells)) })
	})
}

// execute runs a statement that changes data, such as 'insert', and returns how many rows it changed and the id of the
// new one, if the database tells it.
execute = (statement : String, ..values : Value) <- (db : #Sql) -> (changed = Int, id = Option[Int]) {
	answer = db.run(statement, arrays.of(..values))
	(changed = answer.changed, id = answer.id)
}

// or_panic runs 'body', panics with what the database raises, and passes every other failure on. It is for a place
// where the database is not expected to fail, such as a handler of a server, in which only that request fails:
//
//     sql.or_panic(() { lend(book, member) })    // raises what 'lend' raises, without 'SqlError'
or_panic = [A, E, N](body : () <- (..N, #Fail[E | SqlError]) -> A) -> A {
	catch(body)
	|> (#Ok(value)) { value }
	 & (#Error(failure : SqlError)) { panic(show(failure)) }
	 & (#Error(failure)) { raise(failure) }
}

// exclusively runs 'body' in a transaction, while no other program does so with the same database: for what changes
// tables, which two programs cannot always do at the same time. MySQL keeps each change to a table at once.
exclusively = [A, N](body : () <- (..N) -> A) <- (db : #Sql) -> A {
	run_if_any = (statements : Option[String]) { options.each(statements, db.script) }
	db.transaction(() {
		run_if_any(db.dialect.lock)
		scopes.ensure(body, () { run_if_any(db.dialect.unlock) })
	})
}

// migrate brings the database up to date. Each step has a name and a script that changes the tables, and those that
// have not run on this database yet run in order:
//
//     sql.migrate(
//         ("create book", "create table book (id integer primary key, title text not null)"),
//         ("add the year", "alter table book add column year integer"),
//     )
//
// The database keeps their names and checksums in the table 'i_migrations'. A step is never edited or removed once it
// has run: a change is a new step. Where the steps of the database are not those of the program, it raises '#Rejected'.
// Programs that start at the same time wait for each other. The steps run in one transaction, except in MySQL, which
// keeps each change to a table at once, so a step has one such change there.
migrate = (..steps : (String, String)) <- (db : #Sql, _ : #Fail[SqlError]) -> () {
	wanted = arrays.of(..steps)
	exclusively(() {
		db.script("create table if not exists i_migrations (number integer primary key, name varchar(255) not null, checksum char(64) not null, ran_at timestamp not null default current_timestamp)")
		ran = arrays.map(rows("select name, checksum from i_migrations order by number"), (row) {
			(arrays.at(row, 0), arrays.at(row, 1))
		})
		arrays.each(arrays.indexed(ran), ((index, step)) {
			difference(step, arrays.get(wanted, index))
			|> (#Some(reason)) { raise(#Rejected(message = "Step " <> show(index + 1) <> " of the database " <> reason)) }
			 & (#None()) { () }
		})
		arrays.each(arrays.skip(arrays.indexed(wanted), arrays.length(ran)), ((index, (name, script))) {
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

// Why a step that the database has had, with its name and checksum, is not that of the program, if it is not.
difference = (ran : (Value, Value), step : Option[(String, String)]) -> Option[String] {
	name_of = (name : Value) -> String { name |> (text : String) { "'" <> text <> "'" } & (_) { "''" } }
	step
	|> (#None()) { #Some("is " <> name_of(ran.0) <> ", which the program does not have.") }
	 & (#Some(wanted)) {
		@if(
			ran.0 != wanted.0,
			#Some("is " <> name_of(ran.0) <> ", but that of the program is " <> name_of(wanted.0) <> "."),
			@if(
				ran.1 == checksum(wanted.1),
				#None(),
				#Some("is " <> name_of(ran.0) <> ", whose script has changed since it ran. A change is a new step."),
			),
		)
	 }
}

// ---- Columns and JSON ----

// kind_of returns what a column holds whose values a schema of this shape describes: objects, arrays, unions, and a
// choice of values of several kinds are JSON.
kind_of : (shape : schemas.Shape) -> Kind =
	  (_ : schemas.#Integer) { "integer" }
	& (_ : schemas.#Boolean) { "boolean" }
	& (_ : schemas.#Number) { "float" }
	& (_ : schemas.#Text) { "text" }
	& (schemas.#Noted(inner, note)) {
		note
		|> (schemas.#Format("byte")) { "bytes" }
		 & (schemas.#Format("date-time")) { "time" }
		 & (schemas.#Format("date")) { "date" }
		 & (schemas.#Format("uuid")) { "uuid" }
		 & (schemas.#Format("decimal")) { "decimal" }
		 & (_) { kind_of(inner) }
	}
	& (schemas.#Named(shape = inner, ..)) { kind_of(inner) }
	& (schemas.#Lazy(make)) { kind_of(make()) }
	& (schemas.#Nullable(inner)) { kind_of(inner) }
	& (schemas.#Choice(values)) {
		kinds = arrays.distinct(arrays.map(values, (value) {
			value
			|> (_ : Int) { "integer" }
			 & (_ : Bool) { "boolean" }
			 & (_ : Float) { "float" }
			 & (_ : String) { "text" }
			 & (_ : #Null | Array[Json] | #Map[String, Json]) { "json" }
		}))
		@if(arrays.length(kinds) == 1, arrays.at(kinds, 0), "json")
	}
	& (_shape : schemas.#Anything | schemas.#Sequence | schemas.#Dictionary | schemas.#Object | schemas.#Tuple | schemas.#Union) {
		"json"
	}

// from_json returns the value of a column that holds what a schema of this shape writes as 'value'.
from_json = (value : Json, shape : schemas.Shape) -> Value {
	value |> (_ : #Null) { #Null() } & (other) { column_value(other, kind_of(shape)) }
}

// to_json returns what makes the JSON that a schema of this shape reads from the values of a column.
to_json = (shape : schemas.Shape) -> (Value) -> Json {
	load = loader(kind_of(shape))
	read : (Value) -> Json =
		  (_ : #Null) { #Null() }
		& (moment : #Instant) { time.format(moment) }
		& (number : #Decimal) { decimals.to_text(number) }
		& (other : Int | Float | String | Bytes) { load(other) }
	read
}

// The value of a column of the kind that holds what 'value' says.
column_value = (value : Json, kind : Kind) -> Value {
	@if(kind == "json", json.stringify(value), {
		value
		|> (flag : Bool) { @if(flag, 1, 0) }
		 & (number : Int) { number }
		 & (number : Float) { number }
		 & (text : String) { text_value(text, kind) }
		 & (_ : #Null | Array[Json] | #Map[String, Json]) { json.stringify(value) }
	})
}

// The value of a column of the kind for a text.
text_value : (String, Kind) -> Value =
	  (text, "bytes") { bytes_or_text(text) }
	& (text, "time") { instant_or_text(text) }
	& (text, "decimal") { decimal_or_text(text) }
	& (text, _ : "integer" | "boolean" | "float" | "text" | "json" | "date" | "uuid") { text }

// The bytes of a text in Base64. A text that writes none stays a text.
bytes_or_text = (text : String) -> Value { options.default_value(encoding.from_base64(text), text) }

// The decimal of a text. A text that writes none stays a text.
decimal_or_text = (text : String) -> Value { options.default_value(decimals.parse(text), text) }

// The instant of a text in ISO 8601. One that is more exact than an instant stays a text.
instant_or_text = (text : String) -> Value {
	@if(regex.is_match(text, "\\.[0-9]{4}"), text, options.default_value(time.parse(text), text))
}

// What reads the cells of a column of the kind as JSON.
loader : (Kind) -> (Int | Float | String | Bytes) -> Json =
	  ("boolean") { boolean_json }
	& ("json") { document_json }
	// A database gives the sum of integers as a decimal, which it writes as a text.
	& ("integer") { (cell) { number_json(cell, strings.parse_int) } }
	& ("float") { (cell) { number_json(cell, exact_float) } }
	& ("decimal") { decimal_json }
	& (_ : "text" | "bytes" | "time" | "date" | "uuid") { plain_json }

boolean_json : (Int | Float | String | Bytes) -> Json = (number : Int) { number != 0 } & (cell) { plain_json(cell) }

// Text that is not JSON stays text, and the schema says what is wrong with it.
document_json : (Int | Float | String | Bytes) -> Json =
	  (text : String) {
		catch(() { json.parse(text) }) |> (#Ok(document)) { document } & (#Error(_ : json.#InvalidJson)) { text }
	  }
	& (cell) { plain_json(cell) }

decimal_json : (Int | Float | String | Bytes) -> Json = (number : Int) { show(number) } & (cell) { plain_json(cell) }

// The number of a cell, which 'parse' reads where the database writes it as a text.
number_json = (cell : Int | Float | String | Bytes, parse : (String) -> Option[Int | Float]) -> Json {
	cell
	|> (text : String) { parse(text) |> (#Some(number)) { number } & (#None()) { text } }
	 & (other) { plain_json(other) }
}

// The 'Float' of a text, if it holds every digit of it. A decimal with more stays a text, which a schema refuses,
// rather than losing digits without saying so.
exact_float = (text : String) -> Option[Float] {
	strings.parse_float(text) |> options.filter((number) { decimals.parse(text) == decimals.parse(show(number)) })
}

// A cell as it is, with bytes in Base64.
plain_json : (Int | Float | String | Bytes) -> Json =
	  (data : Bytes) { encoding.to_base64(data) }
	& (number : Int | Float) { number }
	& (text : String) { text }

// The shape without its names.
bare : (schemas.Shape) -> schemas.Shape =
	  (schemas.#Named(shape = inner, ..)) { bare(inner) }
	& (schemas.#Lazy(make)) { bare(make()) }
	& (shape) { shape }

// record_of returns what makes the JSON object of the values of these columns, which start at an index of a row. Every
// row has the same names, so their map is made once, and a row only replaces what is in it.
record_of = (columns : Array[(String, schemas.Shape)]) -> (Array[Value], Int) -> Json {
	places = maps.from_array(arrays.map_indexed(columns, (index, (name, shape)) {
		(name, (index = index, load = to_json(shape)))
	}))
	(values : Array[Value], from : Int) -> Json {
		maps.map(places, (place) { place.load(arrays.at(values, from + place.index)) })
	}
}

// What reads the rows that have these columns with a schema.
reader = [A](row : schemas.#Schema[A], columns : Array[String]) -> (Array[Value]) <- (#Fail[SqlError]) -> A {
	document = bare(row.shape)
		|> (schemas.#Object(members)) -> (Array[Value]) -> Json {
			record = record_of(arrays.map(columns, (name) { (name, shape_of(members, name)) }))
			(values) { record(values, 0) }
		}
		 & (schemas.#Tuple(items)) -> (Array[Value]) -> Json {
			loads = arrays.map(items, to_json)
			(values) {
				arrays.map_indexed(values, (index, value) {
					arrays.get(loads, index) |> (#Some(load)) { load(value) } & (#None()) { to_json(schemas.#Anything())(value) }
				})
			}
		 }
		 & (shape) -> (Array[Value]) -> Json {
			load = to_json(shape)
			(values) { load(arrays.at(values, 0)) }
		 }
	(values) {
		schemas.validate(row, document(values))
		|> (#Ok(value)) { value }
		 & (#Error(issues)) { raise(#Mismatch(issues = issues)) }
	}
}

// The shape of the member with the name, or of anything if there is none.
shape_of = (members : Array[(String, schemas.Shape)], name : String) -> schemas.Shape {
	arrays.find(members, ((label, _)) { label == name })
	|> (#Some((_, shape))) { shape }
	 & (#None()) { schemas.#Anything() }
}
