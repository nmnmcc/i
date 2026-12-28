// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	(show) = std/core,
	std/http/sessions/database,
	(#None, #Some) = std/options,
	std/sql,
	std/sql/sqlite,
	(#Clock) = std/system/clock,
	time = std/system/time,
	std/testing,
)

(
	sessions_are_kept_in_a_database,
)

sessions_are_kept_in_a_database = () <- (clock : #Clock) {
	sqlite.memory(() {
		store = database.store()
		end = time.since_epoch(time.milliseconds(time.now().milliseconds + 1000))
		store.save("a", "{\"name\":\"Ada\"}", end)
		store.save("b", "1", end)
		testing.equal(store.load("a"), #Some(("{\"name\":\"Ada\"}", end)))
		later = time.since_epoch(time.milliseconds(end.milliseconds + 1000))
		store.save("a", "2", later)
		testing.equal(store.load("a"), #Some(("2", later)))
		store.delete("a")
		testing.equal(store.load("a"), #None())
		clock.sleep(1000)
		testing.equal(store.load("b"), #None())
		// Ended sessions go when another one is saved.
		store.save("c", "3", later)
		testing.equal(sql.query("select id from sessions order by id") |> show, "arrays.of(maps.from_array(arrays.of((\"id\", \"c\"))))")
		testing.equal(testing.panics(() { database.store("a b") }), "sessions: 'a b' cannot be the name of a table.")
	})
}
