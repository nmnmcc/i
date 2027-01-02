// SPDX-License-Identifier: GPL-3.0-or-later

(
	std/sql,
)

// Holds the turn to write for a second, and says when it has it.
hold = (held : queues.#Queue[()]) <- (db : #Sql) {
	db.transaction(() {
		held.offer(())
		time.sleep(time.milliseconds(1000))
	})
}

main = () {
	outcome = catch(() {
		sqlite.open("writers.db", () <- (db : #Sql) {
			db.script("create table log (n integer)")
			held = queues.unbounded[()]()
			scopes.run(() {
				// The pool opens its connections now, because one that opens while the writers come can be overtaken.
				opened = queues.unbounded[()]()
				release = queues.unbounded[()]()
				readers = arrays.map(arrays.range(0, 8), (_) {
					tasks.start(() {
						sql.each(schemas.int, (_) {
							opened.offer(())
							_ = release.take()
							()
						}, "select 1")
					})
				})
				arrays.each(arrays.range(0, 8), (_) {
					_ = opened.take()
					()
				})
				release.close()
				arrays.each(readers, (reader) {
					_ = reader.join()
					()
				})
				holder = tasks.start(() { hold(held) })
				_ = held.take()
				// The database is read while another one writes.
				print(show(tasks.timeout(time.milliseconds(200), () { sql.first(schemas.int, "select count(*) from log") })))
				// Each writer starts the next one when it is about to come itself, and that one waits a while first. So
				// they come in order also on a busy computer, where a task can start late. Seven find a connection and
				// wait for their turn to write. The others wait for a connection, and those that get one at the same
				// time come to write in any order.
				write = (n : Int) -> () {
					next = tasks.start(() {
						@if(n < 19, {
							time.sleep(time.milliseconds(100))
							write(n + 1)
						}, ())
					})
					_ = sql.execute("insert into log (n) values (?)", n)
					next.join() |> (_) { () }
				}
				write(0)
				holder.join()
			})
			written = sql.all(schemas.int, "select n from log order by rowid")
			print(show(arrays.take(written, 7)))
			print(show(arrays.sort(written) == arrays.range(0, 20)))
		})
	})
	print(show(outcome))
}
