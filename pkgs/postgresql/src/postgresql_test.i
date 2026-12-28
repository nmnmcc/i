// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// These tests need a database that is only for them, whose URL is in the environment variable 'I_POSTGRESQL'. They are
// skipped without it.

(
	postgresql/postgresql,
	(#Null) = std/data/json,
	(#Busy, #Mismatch, #Rejected, #Sql, #Unreachable, #Violation, SqlError) = std/sql,
	std/sql/drivers,
)

(
	it_does_what_every_driver_does,
	each_type_has_a_value,
	a_question_mark_is_a_parameter_only_in_a_statement,
	a_failed_statement_ends_its_transaction,
	a_transaction_that_loses_is_busy,
	a_prepared_statement_sees_a_changed_table,
	a_statement_need_not_be_prepared,
	a_lost_connection_is_replaced,
	a_stream_can_be_cancelled,
	a_database_that_cannot_be_reached_is_a_failure,
	a_url_has_settings,
)

// Runs a function with the real world and the URL.
on_server = [E](
	body : (String) <- (#Fail[E], #Network, #Clock, #Console, #Random, testing.#Test) -> (),
) <- (_ : testing.#Test) -> () {
	testing.real(() <- (process : #Process) {
		process.variable("I_POSTGRESQL")
		|> (#Some(url)) { body(url) }
		 & (#None()) { testing.skip("The environment variable 'I_POSTGRESQL' has no URL.") }
	})
}

it_does_what_every_driver_does = () {
	on_server((url) { postgresql.open(url, () { drivers.verify() }) })
}

// Runs a function with the database.
with_server = (body : () <- (#Fail[SqlError | String], #Sql, #Clock, testing.#Test) -> ()) <- (_ : testing.#Test) -> () {
	on_server((url) { postgresql.open(url, body) })
}

kind =
	  (_ : #Busy) { "busy" }
	& (#Violation(constraint, ..)) -> String { constraint }
	& (_ : #Rejected) { "rejected" }
	& (_ : #Unreachable) { "unreachable" }
	& (_ : #Mismatch) { "mismatch" }

value = (expression : String) { arrays.concat(sql.rows("select " <> expression)) |> arrays.first }

each_type_has_a_value = () {
	with_server(() <- (db : #Sql) {
		testing.each(
			arrays.of(
				("7::smallint", 7),
				("7::integer", 7),
				("9223372036854775807::bigint", 9223372036854775807),
				("true", 1),
				("false", 0),
				("0.1::real", 0.1),
				("0.1::double precision", 0.1),
				("12345678901234567890.123::numeric", "12345678901234567890.123"),
				("'x'::char(3)", "x  "),
				("'{a,b}'::text[]", "{a,b}"),
				("'{\"a\": [1, 2]}'::jsonb", "{\"a\": [1, 2]}"),
				("'\\x00ff'::bytea", bytes.from_array(arrays.of(0, 255))),
				("'2026-12-24'::date", "2026-12-24"),
				("'18:30'::time", "18:30:00"),
				("'2026-12-24 18:30:00.123456'::timestamp", "2026-12-24T18:30:00.123456Z"),
				("'2026-12-24 18:30:00+02'::timestamptz", "2026-12-24T16:30:00Z"),
				("'infinity'::timestamptz", "infinity"),
				("'1 day 2 hours'::interval", "P1DT2H"),
				("'6F1C1D9E-2C0F-4B43-9D5B-0A4A5D1F7C11'::uuid", "6f1c1d9e-2c0f-4b43-9d5b-0a4a5d1f7c11"),
				("null::integer", #Null()),
			),
			((expression, expected)) { testing.equal(value(expression), #Some(expected)) },
		)
		testing.equal(sql.rows("select 'Infinity'::float8, ?::float8", -1.0 / 0.0), arrays.of(arrays.of(1.0 / 0.0, -1.0 / 0.0)))
		// A server can write bytes in another way.
		db.transaction(() {
			db.script("set local bytea_output = 'escape'")
			testing.equal(value("'\\x005c41ff'::bytea"), #Some(bytes.from_array(arrays.of(0, 92, 65, 255))))
		})
		found = sql.first(@schemas.of((day = schemas.string, at = time.schema)), "select current_date as day, now() as at")
		testing.check(options.is_some(found), "There is no row.")
	})
}

a_question_mark_is_a_parameter_only_in_a_statement = () {
	with_server(() {
		testing.each(
			arrays.of(
				("select ? || '?'", "a?"),
				("select ? || 'it''s ?'", "ait's ?"),
				("select ? || E'\\'?'", "a'?"),
				("select ? || $$?$$", "a?"),
				("select ? || $some$ $$ ? $some$", "a $$ ? "),
				("select ? || x.\"?\" from (select 'b' as \"?\") x", "ab"),
				("select ? /* ? /* ? */ ? */ || 'c'", "ac"),
				("select ? -- ?\n || 'd'", "ad"),
				("select ? where '{\"a\": 1}'::jsonb ?? 'a';", "a"),
			),
			((statement, expected)) { testing.equal(sql.rows(statement, "a"), arrays.of(arrays.of(expected))) },
		)
	})
}

a_failed_statement_ends_its_transaction = () {
	with_server(() <- (db : #Sql) {
		said = testing.raises(() {
			db.transaction(() {
				_ = catch(() { sql.rows("select 1 / 0") })
				sql.rows("select 1")
			})
		})
		testing.equal(kind(said), "rejected")
		// A function that does not look at the failure does not succeed.
		testing.equal(kind(testing.raises(() { db.transaction(() { catch(() { sql.rows("select 1 / 0") }) }) })), "rejected")
		testing.equal(value("1"), #Some(1))
	})
}

a_transaction_that_loses_is_busy = () {
	with_server(() <- (db : #Sql) {
		db.script("drop table if exists driver_race; create table driver_race (x integer primary key, n integer not null); insert into driver_race values (1, 0), (2, 0)")
		first = queues.unbounded[()]()
		second = queues.unbounded[()]()
		add = (x : Int) { sql.execute("update driver_race set n = n + 1 where x = ?", x).changed }
		// Each holds the row that the other one wants.
		ended = tasks.both(
			() {
				catch(() {
					db.transaction(() {
						_ = add(1)
						first.offer(())
						_ = second.take()
						add(2)
					})
				})
			},
			() {
				catch(() {
					db.transaction(() {
						_ = add(2)
						second.offer(())
						_ = first.take()
						add(1)
					})
				})
			},
		)
		kinds = arrays.of(ended.0, ended.1) |> arrays.map((outcome) { outcome |> (#Ok(_)) { "" } & (#Error(problem)) { kind(problem) } })
		testing.equal(arrays.sort(kinds), arrays.of("", "busy"))
		_ = tasks.both(
			() {
				db.transaction(() {
					_ = add(1)
					first.offer(())
					_ = second.take()
					()
				})
			},
			() {
				_ = first.take()
				testing.equal(kind(testing.raises(() { sql.rows("select x from driver_race where x = 1 for update nowait") })), "busy")
				second.offer(())
			},
		)
		db.script("drop table driver_race")
	})
}

a_prepared_statement_sees_a_changed_table = () {
	with_server(() <- (db : #Sql) {
		db.script("drop table if exists driver_change; create table driver_change (x integer); insert into driver_change values (1)")
		read = () { sql.rows("select * from driver_change") }
		arrays.each(arrays.range(0, 5), (_) { testing.equal(read(), arrays.of(arrays.of(1))) })
		db.script("alter table driver_change alter column x type text")
		testing.equal(read(), arrays.of(arrays.of("1")))
		arrays.each(arrays.range(0, 5), (_) { testing.equal(read(), arrays.of(arrays.of("1"))) })
		db.script("drop table driver_change")
		arrays.each(arrays.range(0, 5), (_) { testing.equal(value("2"), #Some(2)) })
		db.script("deallocate all")
		testing.equal(value("2"), #Some(2))
	})
}

a_statement_need_not_be_prepared = () {
	on_server((url) {
		names = (prepared : Bool) {
			postgresql.open(url, () {
				arrays.each(arrays.range(0, 5), (n) { testing.equal(sql.rows("select ? + 1", n), arrays.of(arrays.of(n + 1))) })
				sql.first(schemas.int, "select count(*) from pg_prepared_statements where statement like 'select $1 + 1'")
			}, connections = 1, prepared = prepared)
		}
		testing.equal((names(#True()), names(#False())), (#Some(1), #Some(0)))
	})
}

a_lost_connection_is_replaced = () {
	with_server(() {
		ended = testing.raises(() { sql.rows("select pg_terminate_backend(pg_backend_pid())") })
		testing.equal(kind(ended), "unreachable")
		testing.equal(value("1"), #Some(1))
	})
}

a_stream_can_be_cancelled = () {
	with_server(() <- (clock : #Clock) {
		start = clock.now()
		stopped = tasks.timeout(time.milliseconds(100), () {
			sql.each(schemas.int, (_) { clock.sleep(10) }, "select n from generate_series(1, 50000000) n")
		})
		testing.equal(stopped, #None())
		testing.check(clock.now() - start < 2000, "It took " <> show(clock.now() - start) <> " ms to stop.")
		testing.equal(value("1"), #Some(1))
	})
}

a_database_that_cannot_be_reached_is_a_failure = () {
	on_server((url) {
		testing.each(
			arrays.of(
				regex.replace(url, ":[^:@/]*@", ":wrong@"),
				regex.replace(url, "/[^/]*$", "/driver_nowhere"),
				"postgresql://127.0.0.1:1/test",
				"http://localhost/test",
				"postgresql://localhost/test?colour=red",
				"postgresql://localhost/test?connect_timeout=soon",
			),
			(wrong) {
				said = testing.raises(() { postgresql.open(wrong, () { sql.rows("select 1") }) })
				testing.equal(kind(said), "unreachable")
			},
		)
	})
}

a_url_has_settings = () {
	on_server((url) {
		postgresql.open(url <> "?application_name=a%20test&sslmode=disable&options=-c%20work_mem%3D5MB", () {
			testing.equal(sql.rows("select current_setting('application_name'), current_setting('work_mem')"), arrays.of(arrays.of("a test", "5MB")))
		})
	})
}
