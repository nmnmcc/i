// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// These tests need a database that is only for them, whose URL is in the environment variable 'I_MYSQL', and another
// one of MariaDB in 'I_MARIADB'. They are skipped without them.

(
	mysql/mysql,
	std/sql/drivers,
)

(
	it_does_what_every_driver_does,
	each_type_has_a_value,
	a_question_mark_is_a_parameter_only_in_a_statement,
	a_value_is_the_same_whether_it_is_prepared,
	a_change_of_a_table_ends_its_transaction,
	a_deadlock_undoes_a_transaction,
	a_lock_can_be_busy,
	texts_are_equal_if_they_have_the_same_characters,
	a_lost_connection_is_replaced,
	a_stream_can_be_cancelled,
	a_database_that_cannot_be_reached_is_a_failure,
	a_url_has_settings,
)

// Runs a function with the real world and the URL of each server.
on_servers = [E](
	body : (String) <- (#Fail[E], #Network, #Clock, #Console, #Random, testing.#Test) -> (),
) <- (_ : testing.#Test) -> () {
	testing.each(arrays.of("I_MYSQL", "I_MARIADB"), (name) {
		testing.real(() <- (process : #Process) {
			process.variable(name)
			|> (#Some(url)) { body(url) }
			 & (#None()) { testing.skip("The environment variable '" <> name <> "' has no URL.") }
		})
	})
}

it_does_what_every_driver_does = () {
	on_servers((url) { mysql.open(url, () { drivers.verify() }) })
}

// Runs a function with the database of each server.
with_servers = (body : () <- (#Fail[SqlError | String], #Sql, #Clock, testing.#Test) -> ()) <- (_ : testing.#Test) -> () {
	on_servers((url) { mysql.open(url, body) })
}

kind : (SqlError) -> String =
	  (_ : sql.#Busy) { "busy" }
	& (sql.#Violation(constraint, ..)) { constraint }
	& (_ : sql.#Rejected) { "rejected" }
	& (_ : sql.#Unreachable) { "unreachable" }
	& (_ : sql.#Mismatch) { "mismatch" }

// The kind of the failure of what a task did, or "" where it succeeded.
outcome_kind : [A](Result[A, SqlError]) -> String = (#Ok(_)) { "" } & (#Error(problem)) { kind(problem) }

value = (expression : String) { arrays.concat(sql.rows("select " <> expression)) |> arrays.first }

each_type_has_a_value = () {
	with_servers(() <- (db : #Sql) {
		types = arrays.of(
			("tinyint", "-7", -7),
			("boolean", "true", 1),
			("smallint unsigned", "65535", 65535),
			("mediumint", "7", 7),
			("int unsigned", "4294967295", 4294967295),
			("bigint", "-9223372036854775808", -9223372036854775807 - 1),
			("bigint unsigned", "9223372036854775807", 9223372036854775807),
			("bigint unsigned", "18446744073709551615", "18446744073709551615"),
			("float", "0.1", 0.1),
			("double", "0.1", 0.1),
			("decimal(65, 3)", "12345678901234567890123456789012345678901234567890.125", "12345678901234567890123456789012345678901234567890.125"),
			("bit(9)", "b'100000001'", 257),
			("year", "2026", 2026),
			("char(3)", "'x'", "x"),
			("enum('x', 'y')", "'y'", "y"),
			("json", "'{\"a\": 1}'", "{\"a\": 1}"),
			("binary(3)", "x'00ff27'", bytes.from_array(arrays.of(0, 255, 39))),
			("tinyblob", "x''", bytes.empty()),
			("date", "'2026-12-24'", "2026-12-24"),
			("time", "'-25:00:01'", "-25:00:01"),
			("time(3)", "'18:30:00.120'", "18:30:00.12"),
			("datetime", "'2026-12-24 18:30:00'", "2026-12-24T18:30:00Z"),
			("datetime(6)", "'2026-12-24 18:30:00.123456'", "2026-12-24T18:30:00.123456Z"),
			("timestamp(3) null", "'2026-12-24 18:30:00.5'", "2026-12-24T18:30:00.5Z"),
			("int", "null", json.#Null()),
		)
		testing.each(types, ((type, literal, expected)) {
			db.script("drop table if exists driver_type; create table driver_type (x " <> type <> "); insert into driver_type values (" <> literal <> ")")
			// A statement that comes again is prepared, and its results have another format.
			rows = arrays.init(3, (_) { sql.rows("select x from driver_type") })
			testing.equal(rows, arrays.repeat(arrays.of(arrays.of(expected)), 3))
		})
		db.script("drop table driver_type")
		row = sql.first(@schemas.of((day = schemas.string, at = time.schema)), "select current_date as day, now(3) as at")
		testing.check(options.is_some(row), "There is no row.")
	})
}

a_question_mark_is_a_parameter_only_in_a_statement = () {
	with_servers(() {
		testing.each(
			arrays.of(
				("select ? || '?'", "a?"),
				("select ? || 'it''s ?'", "ait's ?"),
				("select ? || '\\' || '?'", "a\\?"),
				("select ? || x.\"?\" from (select 'b' as \"?\") x", "ab"),
				("select ? || x.`?` from (select 'b' as `?`) x", "ab"),
				("select ? /* ? */ || 'c'", "ac"),
				("select ? -- ?\n || 'd'", "ad"),
				("select ? # ?\n || 'e';", "ae"),
				("select concat(?, 1--1)", "a2"),
			),
			((statement, expected)) {
				rows = arrays.init(3, (_) { sql.rows(statement, "a") })
				testing.equal(rows, arrays.repeat(arrays.of(arrays.of(expected)), 3))
			},
		)
	})
}

a_value_is_the_same_whether_it_is_prepared = () {
	on_servers((url) {
		read = (prepared : Bool) {
			mysql.open(url, () {
				arrays.init(3, (_) {
					sql.rows(
						"select ?, ?, ?, ?, ?, ?",
						1,
						0.1,
						-2.5,
						"it's \\ \"?\"",
						bytes.from_array(arrays.of(0, 39, 92, 255)),
						json.#Null(),
					)
				})
			}, connections = 1, prepared = prepared)
		}
		row = arrays.of(1, 0.1, -2.5, "it's \\ \"?\"", bytes.from_array(arrays.of(0, 39, 92, 255)), json.#Null())
		testing.equal(read(prepared = #True()), arrays.repeat(arrays.of(row), 3))
		testing.equal(read(prepared = #False()), read(prepared = #True()))
	})
}

a_change_of_a_table_ends_its_transaction = () {
	with_servers(() <- (db : #Sql) {
		db.script("drop table if exists driver_change")
		refused = testing.raises(() { db.transaction(() { db.script("create table driver_change (x integer)") }) })
		testing.equal(
			refused,
			sql.#Rejected(message = "The transaction did not happen as a whole, because a statement such as 'create table' ended it."),
		)
		db.transaction(() { db.script("insert into driver_change values (1)") })
		testing.equal(value("count(*) from driver_change"), #Some(1))
		db.script("drop table driver_change")
	})
}

a_deadlock_undoes_a_transaction = () {
	with_servers(() <- (db : #Sql) {
		db.script("drop table if exists driver_race; create table driver_race (x integer primary key, n integer not null); insert into driver_race values (1, 0), (2, 0), (3, 0)")
		first = queues.unbounded[()]()
		second = queues.unbounded[()]()
		add = (x : Int) { sql.execute("update driver_race set n = n + 1 where x = ?", x).changed }
		// Each holds the row that the other one wants. The one that loses goes on as if nothing had happened.
		worker = (mine : Int, other : Int, ready : () -> (), wait : () -> ()) {
			db.transaction(() {
				_ = add(mine)
				ready()
				wait()
				_ = catch(() { add(other) })
				add(3)
			})
		}
		(one, other) = tasks.both(
			() {
				catch(() {
					worker(1, 2, () { first.offer(()) }, () {
						_ = second.take()
						()
					})
				})
			},
			() {
				catch(() {
					worker(2, 1, () { second.offer(()) }, () {
						_ = first.take()
						()
					})
				})
			},
		)
		testing.equal(arrays.sort(arrays.of(outcome_kind(one), outcome_kind(other))), arrays.of("", "busy"))
		// The one that has won did all of its work, and the other one none.
		testing.equal(sql.rows("select n from driver_race order by x"), arrays.of(arrays.of(1), arrays.of(1), arrays.of(1)))
		db.script("drop table driver_race")
	})
}

a_lock_can_be_busy = () {
	with_servers(() <- (db : #Sql) {
		db.script("drop table if exists driver_lock; create table driver_lock (x integer primary key); insert into driver_lock values (1)")
		held = queues.unbounded[()]()
		seen = queues.unbounded[()]()
		(_, (refused, alive)) = tasks.both(
			() {
				db.transaction(() {
					_ = sql.rows("select x from driver_lock for update")
					held.offer(())
					_ = seen.take()
					()
				})
			},
			() {
				_ = held.take()
				answered = db.transaction(() {
					refused = catch(() { sql.rows("select x from driver_lock for update nowait") })
					// The transaction goes on.
					(refused, value("1"))
				})
				seen.offer(())
				answered
			},
		)
		testing.equal(outcome_kind(refused), "busy")
		testing.equal(alive, #Some(1))
		db.script("drop table driver_lock")
	})
}

texts_are_equal_if_they_have_the_same_characters = () {
	with_servers(() <- (db : #Sql) {
		words = @orm.table("driver_word", (text = schemas.string |> schemas.max_length(20), more = schemas.string), key = "id")
		db.script("drop table if exists driver_word")
		orm.create(words.all, orm.unique(words.text))
		spellings = arrays.of("a", "A", "á", "a ", "\\", "'")
		orm.insert_all(words.all, arrays.map(spellings, (text) { (text = text, more = text) }))
		testing.each(spellings, (spelling) {
			testing.equal(orm.count(orm.from(words.all) |> orm.where(orm.eq(words.text, spelling))), 1)
			testing.equal(orm.count(orm.from(words.all) |> orm.where(orm.eq(words.more, spelling))), 1)
		})
		testing.equal(value("'a' = 'A'"), #Some(0))
		db.script("drop table driver_word")
	})
}

a_lost_connection_is_replaced = () {
	with_servers(() {
		// Only the next statement finds out.
		_ = testing.raises(() { sql.rows("kill connection_id()") })
		testing.equal(kind(testing.raises(() { value("1") })), "unreachable")
		testing.equal(value("1"), #Some(1))
	})
}

a_stream_can_be_cancelled = () {
	with_servers(() <- (clock : #Clock, db : #Sql) {
		db.script("drop table if exists driver_digit; create table driver_digit (d integer primary key); insert into driver_digit values (0), (1), (2), (3), (4), (5), (6), (7), (8), (9)")
		tables = strings.join(arrays.map(arrays.range(0, 8), (n) { "driver_digit d" <> show(n) }), ", ")
		start = clock.now()
		stopped = tasks.timeout(time.milliseconds(100), () {
			sql.each(schemas.int, (_) { clock.sleep(10) }, "select d0.d from " <> tables)
		})
		testing.equal(stopped, #None())
		testing.check(clock.now() - start < 10000, "It took " <> show(clock.now() - start) <> " ms to stop.")
		testing.equal(value("1"), #Some(1))
		db.script("drop table driver_digit")
	})
}

a_database_that_cannot_be_reached_is_a_failure = () {
	on_servers((url) {
		testing.each(
			arrays.of(
				regex.replace(url, ":[^:@/]*@", ":wrong@"),
				regex.replace(url, "/[^/]*$", "/driver_nowhere"),
				"mysql://127.0.0.1:1/test",
				"http://localhost/test",
				"mysql://localhost/test?colour=red",
				"mysql://localhost/test?ssl-mode=SOMETIMES",
			),
			(wrong) {
				refused = testing.raises(() { mysql.open(wrong, () { sql.rows("select 1") }) })
				testing.equal(kind(refused), "unreachable")
			},
		)
	})
}

a_url_has_settings = () {
	on_servers((url) {
		mysql.open(url <> "?compression=true&connect-timeout=5&ssl-mode=PREFERRED", () { testing.equal(value("1"), #Some(1)) })
	})
}
