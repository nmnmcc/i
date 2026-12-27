// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Sessions in a database, so that they outlive the program and several servers share them:
//
//     sqlite.open("shop.db", () {
//         server.listen(sessions.handler(shop, account), 8080) <- (database.store())
//     })

(
	std/collections/arrays,
	(if) = std/core,
	std/data/regex,
	data = std/data/schema,
	(#SessionStore) = std/http/sessions,
	(#None, #Some, Option) = std/options,
	sql = (#Sql, SqlError, Value) = std/sql,
	(#Clock) = std/system/clock,
	time = (#Instant) = std/system/time,
)

(
	store,
)

// A store in the database of the program, whose table it makes if there is none. Sessions that have ended are removed
// when others are saved. A database that fails stops the program, which in a handler fails only the request.
store = (table : String = "sessions") <- (db : #Sql, clock : #Clock, _ : #Fail[SqlError]) -> #SessionStore {
	@if(regex.is_match(table, "^[A-Za-z_][A-Za-z0-9_]*$"), (), panic("sessions: '" <> table <> "' cannot be the name of a table."))
	dialect = db.dialect
	index = table <> "_ends"
	// MySQL declares an index in its table, and the others have a statement of their own for it.
	db.script(
		"create table if not exists " <> table <> " (id varchar(64) primary key, data text not null, ends bigint not null"
			<> @if(dialect.declares_indexes, ", index " <> index <> " (ends)", "") <> ")" <> dialect.options,
	)
	@if(dialect.declares_indexes, (), db.script("create index if not exists " <> index <> " on " <> table <> " (ends)"))
	replaced = dialect.instead(
		arrays.of("id"),
		arrays.of("data = " <> dialect.proposed("data"), "ends = " <> dialect.proposed("ends")),
	)
	#SessionStore(
		load = (key : String) -> Option[(String, #Instant)] {
			sql.or_panic(() {
				row = @data.of[(String, Int)]()
				found = sql.first(row, "select data, ends from " <> table <> " where id = ? and ends > ?", key, clock.now()) <- (db)
				found
				|> (#Some((text, ends))) { #Some((text, time.since_epoch(time.milliseconds(ends)))) }
				 & (#None()) { #None() }
			})
		},
		save = (key : String, text : String, ends : #Instant) -> () {
			sql.or_panic(() {
				_ = db.run("delete from " <> table <> " where ends <= ?", arrays.of[Value](clock.now()))
				_ = db.run(
					"insert into " <> table <> " (id, data, ends) values (?, ?, ?)" <> replaced,
					arrays.of[Value](key, text, ends.milliseconds),
				)
				()
			})
		},
		delete = (key : String) -> () {
			sql.or_panic(() {
				_ = db.run("delete from " <> table <> " where id = ?", arrays.of[Value](key))
				()
			})
		},
	)
}
