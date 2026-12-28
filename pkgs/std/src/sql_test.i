// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/collections/maps,
	std/concurrency/queues,
	std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(if, show) = std/core,
	std/data/bytes,
	(#Null) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(csharp) = std/languages,
	(#None, #Some) = std/options,
	(#Error, #Ok) = std/results,
	(#Sql) = std/sql,
	std/sql/drivers,
	std/sql/sqlite,
	(#Clock) = std/system/clock,
	(#Console) = std/system/console,
	(#Files) = std/system/files,
	(#Random) = std/system/random,
	std/system/time,
	std/testing,
)

(
	a_value_comes_back_as_it_was,
	a_statement_says_what_it_changed,
	a_row_is_read_by_the_names_of_its_columns,
	a_row_is_read_with_a_schema,
	a_refusal_has_a_kind,
	a_script_runs_its_statements_in_order,
	a_transaction_happens_as_a_whole,
	a_transaction_can_be_a_part_of_another,
	a_cancelled_transaction_is_undone,
	a_panic_undoes_a_transaction,
	transactions_inside_one_do_not_mix,
	a_database_from_outside_is_that_of_the_transaction,
	a_task_does_not_outlive_its_transaction,
	a_task_does_not_outlive_its_database,
	steps_run_once,
	a_failed_step_changes_nothing,
	steps_wait_for_each_other,
	a_violation_names_its_constraint,
	rows_come_one_after_the_other,
	a_known_statement_sees_a_changed_table,
	a_file_keeps_what_was_written,
	tasks_change_a_file_at_the_same_time,
	a_reader_does_not_wait_for_a_writer,
	a_statement_can_be_cancelled,
	a_file_that_is_no_database_is_refused,
	a_failure_can_be_a_panic,
	sqlite_does_what_every_driver_does,
)

--- csharp
using System.IO;

public static string MakeDirectory() => Directory.CreateTempSubdirectory("i-test-").FullName.Replace('\\', '/');

public static void RemoveDirectory(string path) => Directory.Delete(path, true);

--- i
// Runs 'body' with the real file system and the path of a file that is not there yet.
on_disk = [E](
	body : (String) <- (#Fail[E], #Files, #Clock, #Console, #Random, #Foreign, testing.#Test) -> (),
) <- (_ : testing.#Test, _ : #Foreign) -> () {
	testing.real(() {
		directory = make_directory()
		scopes.ensure(() { body(directory <> "/a.db") }, () { remove_directory(directory) })
	})
}

// The kind of a failure. What SQLite says about it differs between versions.
kind =
	  (_ : sql.#Busy) { "busy" }
	& (_ : sql.#Violation) { "violation" }
	& (_ : sql.#Rejected) { "rejected" }
	& (_ : sql.#Unreachable) { "unreachable" }
	& (_ : sql.#Mismatch) { "mismatch" }

// The constraint that refused a statement. Another failure fails the test.
constraint_of : (sql.SqlError) <- (#Fail[String]) -> sql.Constraint =
	  (sql.#Violation(constraint, ..)) { constraint }
	& (other) { testing.fail("Expected '#Violation', but got " <> show(other) <> ".") }

count = () { sql.first(schemas.int, "select count(*) from point") }

// A table with the numbers from 1 to 3.
with_points = [A, N](body : () <- (..N, #Sql) -> A) {
	sqlite.memory(() <- (db : #Sql) {
		db.script("create table point (x integer primary key); insert into point values (1), (2), (3)")
		body()
	})
}

a_value_comes_back_as_it_was = () {
	sqlite.memory(() <- (db : #Sql) {
		db.script("create table kept (value any)")
		testing.each(
			arrays.of(
				0,
				-9223372036854775807,
				9007199254740993,
				2.5,
				-0.1,
				"",
				"it's",
				"é😀\n",
				"a\u{0}b",
				bytes.empty(),
				bytes.from_array(arrays.of(0, 255)),
				#Null(),
			),
			(value : sql.Value) {
				_ = sql.execute("delete from kept")
				_ = sql.execute("insert into kept values (?)", value)
				testing.equal(sql.rows("select value from kept"), arrays.of(arrays.of(value)))
			},
		)
	})
}

a_statement_says_what_it_changed = () {
	with_points(() {
		testing.equal(sql.execute("insert into point values (?)", 7), (changed = 1, id = #Some(7)))
		testing.equal(sql.execute("update point set x = x * 10").changed, 4)
		testing.equal(sql.execute("delete from point where x = 5").changed, 0)
		testing.equal(sql.execute("select 1").changed, 0)
	})
}

a_row_is_read_by_the_names_of_its_columns = () {
	with_points(() {
		found = sql.query("select x, x * 2 as twice from point where x > ? order by x", 1)
		testing.equal(arrays.map(found, (row) { maps.get(row, "twice") }), arrays.of(#Some(4), #Some(6)))
		testing.equal(sql.query("select x from point where x > 5"), arrays.of())
	})
}

a_row_is_read_with_a_schema = () {
	sqlite.memory(() <- (db : #Sql) {
		db.script("create table book (title text, year integer, read integer, tags text, note text)")
		_ = sql.execute("insert into book values (?, ?, ?, ?, ?)", "Emma", 1815, 1, "[\"novel\"]", #Null())
		book = @schemas.of((
			title = schemas.string,
			read  = schemas.bool,
			tags  = schemas.array(schemas.string),
			note  = schemas.optional(schemas.string),
		))
		// The columns have an order of their own, and more of them do not matter.
		expected = (title = "Emma", read = #True(), tags = arrays.of("novel"), note = #None())
		testing.equal(sql.all(book, "select * from book"), arrays.of(expected))
		testing.equal(sql.all(@schemas.of((schemas.int, schemas.string)), "select year, title from book"), arrays.of((1815, "Emma")))
		testing.equal(sql.first(schemas.string, "select title from book"), #Some("Emma"))
		testing.equal(sql.first(schemas.string, "select title from book where year = 0"), #None())
		testing.equal(
			testing.raises(() { sql.all(schemas.string, "select year from book") }),
			sql.#Mismatch(issues = arrays.of(schemas.#Issue(path = "$", message = "Expected a string, but found an integer."))),
		)
	})
}

a_refusal_has_a_kind = () {
	sqlite.memory(() <- (db : #Sql) {
		db.script("create table one (x integer not null unique); create table two (x references one (x)); insert into one values (1)")
		testing.each(
			arrays.of(
				("insert into one values (1)", "violation"),
				("insert into one values (null)", "violation"),
				("insert into two values (9)", "violation"),
				("select * from nowhere", "rejected"),
				("select 1; select 2", "rejected"),
				("select ?", "rejected"),
				("not sql", "rejected"),
				("", "rejected"),
				("  -- nothing", "rejected"),
			),
			((statement, expected)) { testing.equal(kind(testing.raises(() { sql.rows(statement) })), expected) },
		)
		testing.equal(sql.rows("select 1;  -- one statement"), arrays.of(arrays.of(1)))
	})
}

a_script_runs_its_statements_in_order = () {
	with_points(() <- (db : #Sql) {
		db.script("")
		db.script("delete from point where x = 1; ; delete from point where x = 2;\n-- the end")
		testing.equal(count(), #Some(1))
		// Only a transaction undoes what came before a statement that fails.
		testing.equal(kind(testing.raises(() { db.script("delete from point; not sql; insert into point values (1)") })), "rejected")
		testing.equal(count(), #Some(0))
	})
}

a_transaction_happens_as_a_whole = () {
	with_points(() <- (db : #Sql) {
		testing.equal(
			testing.raises(() {
				db.transaction(() {
					_ = sql.execute("delete from point")
					testing.equal(count(), #Some(0))
					raise("changed my mind")
				})
			}),
			"changed my mind",
		)
		testing.equal(count(), #Some(3))
		testing.equal(db.transaction(() { sql.execute("delete from point where x = 1").changed }), 1)
		testing.equal(count(), #Some(2))
	})
}

a_transaction_can_be_a_part_of_another = () {
	with_points(() <- (db : #Sql) {
		db.transaction(() {
			_ = sql.execute("delete from point where x = 1")
			testing.equal(
				testing.raises(() {
					db.transaction(() {
						_ = sql.execute("delete from point")
						raise("not that")
					})
				}),
				"not that",
			)
			testing.equal(count(), #Some(2))
			db.transaction(() { db.transaction(() { db.script("delete from point where x = 2") }) })
		})
		testing.equal(count(), #Some(1))
		// The whole takes its parts with it.
		_ = testing.raises(() {
			db.transaction(() {
				db.transaction(() { db.script("delete from point") })
				raise("nothing at all")
			})
		})
		testing.equal(count(), #Some(1))
	})
}

a_cancelled_transaction_is_undone = () <- (clock : #Clock) {
	with_points(() <- (db : #Sql) {
		testing.equal(
			tasks.timeout(time.seconds(1), () {
				db.transaction(() {
					db.script("delete from point")
					clock.sleep(5000)
				})
			}),
			#None(),
		)
		testing.equal(count(), #Some(3))
	})
}

a_panic_undoes_a_transaction = () {
	with_points(() <- (db : #Sql) {
		testing.equal(
			testing.panics(() {
				db.transaction(() {
					db.script("delete from point")
					panic("on purpose")
				})
			}),
			"on purpose",
		)
		testing.equal(count(), #Some(3))
	})
}

// Each undoes only what it did itself, although all of them share the connection of the transaction around them.
transactions_inside_one_do_not_mix = () <- (clock : #Clock) {
	sqlite.memory(() <- (db : #Sql) {
		db.script("create table point (x integer primary key)")
		outcomes = db.transaction(() {
			tasks.map(arrays.range(0, 20), (n) {
				catch(() {
					db.transaction(() {
						_ = sql.execute("insert into point values (?)", n)
						clock.sleep(n % 3)
						@if(n % 2 == 0, (), raise("odd"))
					})
				})
			})
		})
		testing.equal(outcomes, arrays.init(20, (n) { @if(n % 2 == 0, #Ok(()), #Error("odd")) }))
		testing.equal(sql.all(schemas.int, "select x from point order by x"), arrays.init(10, (n) { n * 2 }))
	})
}

// Whichever name it has, a task that is in a transaction uses the connection of it.
a_database_from_outside_is_that_of_the_transaction = () {
	with_points(() <- (outer : #Sql) {
		testing.equal(
			testing.raises(() {
				outer.transaction(() <- (inner : #Sql) {
					outer.script("delete from point where x = 1")
					inner.transaction(() { outer.script("delete from point where x = 2") })
					testing.equal(count(), #Some(1))
					raise("changed my mind")
				})
			}),
			"changed my mind",
		)
		testing.equal(count(), #Some(3))
	})
}

// It would use a connection that serves somebody else by then.
a_task_does_not_outlive_its_transaction = () {
	with_points(() <- (db : #Sql) {
		testing.equal(
			testing.panics(() {
				scopes.run(() {
					after = queues.unbounded[String]()
					late = db.transaction(() {
						tasks.start(() {
							_ = after.take()
							db.script("delete from point")
						})
					})
					after.offer("now")
					late.await()
				})
			}),
			"sql.transaction: the task uses the database of a transaction that has ended. Wait for the task in the transaction, as 'tasks.both' does, or start it outside the transaction.",
		)
		testing.equal(count(), #Some(3))
	})
}

a_task_does_not_outlive_its_database = () {
	testing.equal(
		testing.panics(() {
			scopes.run(() {
				after = queues.unbounded[String]()
				late = sqlite.memory(() {
					tasks.start(() {
						_ = after.take()
						sql.rows("select 1")
					})
				})
				after.offer("now")
				late.await()
			})
		}),
		"sql.open: the database is closed, because the function that was given to 'open' has returned. Wait for the task in that function.",
	)
}

steps_run_once = () {
	sqlite.memory(() <- (db : #Sql) {
		create = ("create entry", "create table entry (body text not null)")
		rate = ("rate entries", "alter table entry add column stars integer not null default 0")
		sql.migrate(create)
		sql.migrate(create)
		db.script("insert into entry values ('kept')")
		sql.migrate(create, rate)
		testing.equal(sql.rows("select body, stars from entry"), arrays.of(arrays.of("kept", 0)))
		testing.equal(
			testing.raises(() { sql.migrate(create) }),
			sql.#Rejected(message = "Step 2 of the database is 'rate entries', which the program does not have."),
		)
		testing.equal(
			testing.raises(() { sql.migrate(create, ("add a title", "alter table entry add column title text")) }),
			sql.#Rejected(message = "Step 2 of the database is 'rate entries', but that of the program is 'add a title'."),
		)
		testing.equal(
			testing.raises(() { sql.migrate(("create entry", "create table entry (text text not null)"), rate) }),
			sql.#Rejected(message = "Step 1 of the database is 'create entry', whose script has changed since it ran. A change is a new step."),
		)
	})
}

a_failed_step_changes_nothing = () {
	sqlite.memory(() {
		create = ("create kept", "create table kept (x)")
		testing.equal(kind(testing.raises(() { sql.migrate(create, ("fail", "not sql")) })), "rejected")
		testing.equal(kind(testing.raises(() { sql.rows("select * from kept") })), "rejected")
		sql.migrate(create, ("fill kept", "insert into kept values (1)"))
		testing.equal(sql.rows("select x from kept"), arrays.of(arrays.of(1)))
	})
}

// Programs that start together do not run a step twice.
steps_wait_for_each_other = () {
	on_disk((path) {
		_ = tasks.map(arrays.range(0, 8), (_) {
			sqlite.open(path, () {
				sql.migrate(("create total", "create table total (n integer)"), ("start", "insert into total values (0)"))
			})
		})
		testing.equal(sqlite.open(path, () { sql.first(schemas.int, "select count(*) from total") }), #Some(1))
	})
}

a_violation_names_its_constraint = () {
	sqlite.memory(() <- (db : #Sql) {
		db.script("create table a (x integer primary key, y text not null unique, z integer references a (x) check (z < 9))")
		db.script("insert into a values (1, 'taken', null)")
		refusal = (statement : String) { constraint_of(testing.raises(() { sql.execute(statement) })) }
		testing.equal(refusal("insert into a values (1, 'b', null)"), "unique")
		testing.equal(refusal("insert into a values (2, 'taken', null)"), "unique")
		testing.equal(refusal("insert into a values (2, null, null)"), "not null")
		testing.equal(refusal("insert into a values (2, 'b', 3)"), "foreign key")
		testing.equal(refusal("insert into a values (2, 'b', 10)"), "check")
	})
}

rows_come_one_after_the_other = () {
	sqlite.memory(() <- (db : #Sql) {
		db.script("create table point (x integer)")
		db.script("with recursive n(i) as (select 1 union all select i + 1 from n where i < 1000) insert into point select i from n")
		(_, total) = states.run(0, () <- (sum : states.#State[Int]) {
			sql.each(schemas.int, (x) { sum.put(sum.get() + x) }, "select x from point where x > ?", 0)
		})
		testing.equal(total, 500500)
		// It can stop before the end, and the connection is free again.
		testing.equal(testing.raises(() { sql.each(schemas.int, raise, "select x from point order by x") }), 1)
		testing.equal(count(), #Some(1000))
		testing.equal(
			kind(testing.raises(() { sql.each(schemas.int, (_) { db.script("delete from point") }, "select x from point") })),
			"rejected",
		)
		testing.equal(count(), #Some(1000))
	})
}

// A statement that is kept for the next time follows a change of its table.
a_known_statement_sees_a_changed_table = () {
	sqlite.memory(() <- (db : #Sql) {
		db.script("create table a (x); insert into a values (1)")
		read = () { sql.query("select * from a") }
		testing.equal(read(), arrays.of(maps.from_array(arrays.of(("x", 1)))))
		db.script("alter table a add column y default 2")
		testing.equal(read(), arrays.of(maps.from_array(arrays.of(("x", 1), ("y", 2)))))
	})
}

a_file_keeps_what_was_written = () {
	on_disk((path) {
		written = sqlite.open(path, () <- (db : #Sql) {
			db.script("create table point (x)")
			sql.execute("insert into point values (1)").changed
		})
		testing.equal(written, 1)
		testing.equal(sqlite.open(path, count), #Some(1))
	})
}

// A transaction that reads and then writes sees what the others have written.
tasks_change_a_file_at_the_same_time = () {
	on_disk((path) {
		sqlite.open(path, () <- (db : #Sql) {
			db.script("create table total (n integer); insert into total values (0)")
			read = () { options.or_panic(sql.first(schemas.int, "select n from total")) }
			// More writers than the pool has connections, and few enough that even a slow disk takes them all before
			// one has waited too long.
			_ = tasks.map(arrays.range(0, 4), (_) {
				db.transaction(() {
					before = read()
					sql.execute("update total set n = ?", before + 1).changed
				})
			}, concurrency = 4)
			testing.equal(read(), 4)
		}, connections = 2)
	})
}

a_reader_does_not_wait_for_a_writer = () {
	on_disk((path) {
		sqlite.open(path, () <- (db : #Sql) {
			db.script("create table point (x)")
			writes = queues.unbounded[String]()
			has_read = queues.unbounded[String]()
			_ = tasks.both(
				() {
					db.transaction(() {
						db.script("insert into point values (1)")
						writes.offer("now")
						_ = has_read.take()
						()
					})
				},
				() {
					_ = writes.take()
					testing.equal(count(), #Some(0))
					has_read.offer("done")
				},
			)
			testing.equal(count(), #Some(1))
		})
	})
}

a_statement_can_be_cancelled = () {
	testing.real(() {
		with_points(() {
			endless = "with recursive n(i) as (select 1 union all select i + 1 from n) select count(*) from n"
			testing.equal(tasks.timeout(time.milliseconds(20), () { sql.rows(endless) }), #None())
			testing.equal(count(), #Some(3))
		})
	})
}

a_file_that_is_no_database_is_refused = () {
	on_disk((path) <- (files : #Files) {
		files.write(path, strings.repeat("This is not a database. ", 100))
		testing.equal(kind(testing.raises(() { sqlite.open(path, count) })), "rejected")
		testing.equal(kind(testing.raises(() { sqlite.open(path <> "/none/a.db", count) })), "rejected")
		testing.equal(
			testing.panics(() { sqlite.open(path, count, connections = 0) }),
			"pools.run: 'size' must be greater than 0.",
		)
	})
}

a_failure_can_be_a_panic = () {
	sqlite.memory(() {
		testing.equal(sql.or_panic(() { sql.rows("select 1") }), arrays.of(arrays.of(1)))
		testing.equal(testing.raises(() { sql.or_panic(() { raise("mine") }) }), "mine")
		testing.contains(testing.panics(() { sql.or_panic(() { sql.rows("select * from nowhere") }) }), "nowhere")
	})
}

sqlite_does_what_every_driver_does = () {
	on_disk((path) { sqlite.open(path, drivers.verify) })
}
