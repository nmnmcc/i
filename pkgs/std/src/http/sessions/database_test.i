// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/http/sessions/database,
	(#None, #Some) = std/options,
	std/sql,
	std/sql/sqlite,
	(#Clock) = std/system/clock,
	std/system/time,
	std/testing,
)

(
	a_session_is_kept_until_it_is_deleted,
	ended_sessions_are_removed,
	a_name_that_no_table_can_have_is_a_mistake,
)

a_session_is_kept_until_it_is_deleted = () {
	sqlite.memory(() {
		session_store = database.store()
		end = time.add(time.now(), time.seconds(1))
		session_store.save("a", "{\"name\":\"Ada\"}", end)
		testing.equal(session_store.load("a"), #Some(("{\"name\":\"Ada\"}", end)))
		later = time.add(end, time.seconds(1))
		session_store.save("a", "2", later)
		testing.equal(session_store.load("a"), #Some(("2", later)))
		session_store.delete("a")
		testing.equal(session_store.load("a"), #None())
	})
}

ended_sessions_are_removed = () <- (clock : #Clock) {
	sqlite.memory(() {
		session_store = database.store()
		end = time.add(time.now(), time.seconds(1))
		session_store.save("a", "1", end)
		clock.sleep(1000)
		testing.equal(session_store.load("a"), #None())
		// Ended sessions go when another one is saved.
		session_store.save("b", "2", time.add(end, time.seconds(1)))
		testing.equal(sql.rows("select id from sessions"), arrays.of(arrays.of("b")))
	})
}

a_name_that_no_table_can_have_is_a_mistake = () {
	sqlite.memory(() {
		testing.equal(
			testing.panics(() { database.store(table = "a b") }),
			"database.store: 'a b' cannot be the name of a table.",
		)
	})
}
