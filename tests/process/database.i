// SPDX-License-Identifier: GPL-3.0-or-later

(
	std/sql,
)

// Reads and then writes, so that two that ran at once without a transaction would lose a change.
increment = () <- (db : #Sql) {
	db.transaction(() {
		count = sql.first(schemas.int, "select n from counter") |> (#Some(n)) { n } & (#None()) { 0 }
		sql.execute("update counter set n = ?", count + 1).changed
	})
}

endless = "with recursive c(x) as (select 1 union all select x + 1 from c) select sum(x) from c"

main = () {
	outcome = catch(() {
		sqlite.open("database.db", () <- (db : #Sql) {
			db.script("create table counter (n integer not null); insert into counter values (0)")
			_ = tasks.map(arrays.range(0, 100), (_ : Int) -> Int { increment() }, 32)
			print(show(sql.first(schemas.int, "select n from counter")))
			stopped = tasks.timeout(time.milliseconds(300), () { sql.rows(endless) })
			print(show(stopped))
		})
		sqlite.open("database.db", () { print(show(sql.first(schemas.int, "select n from counter"))) })
	})
	print(show(outcome))
	print(catch(() { sqlite.open("database.db/inside/a/file", () { "opened" }) }) |> (#Ok(text)) { text } & (#Error(_)) { "refused" })
}
