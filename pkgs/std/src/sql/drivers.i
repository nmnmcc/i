// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What every driver of 'std/sql' does, as a test. The drivers of the toolchain pass it, and one that you write can use
// it as well, with a database that is only for tests:
//
//     the_driver_does_what_every_driver_does = () {
//         testing.real(() { postgresql.open(url, drivers.verify) })
//     }
//
// The tables that it makes have names that start with "driver_". It removes the ones that are there first, and with
// them the tables 'i_migrations', 'i_jobs', 'i_claims', 'i_schedules', and 'i_steps'.

(
	std/collections/arrays,
	std/collections/maps,
	std/concurrency/queues,
	std/concurrency/schedules,
	std/concurrency/scopes,
	std/concurrency/states,
	std/concurrency/tasks,
	(if, not, show) = std/core,
	std/data/bytes,
	std/data/decimals,
	std/data/encoding,
	std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	std/http/sessions/database,
	std/jobs,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	std/sql,
	std/sql/orm,
	(#Clock) = std/system/clock,
	std/system/cron,
	std/system/log,
	std/system/time,
	std/testing,
)

(
	verify,
)

name = schemas.string |> schemas.max_length(80)

books = @orm.table(
	"driver_book",
	(
		title = name,
		year  = schemas.int,
		read  = schemas.bool,
		note  = schemas.optional(schemas.string),
		tags  = schemas.array(schemas.string),
		cover = schemas.optional(schemas.bytes),
		price = schemas.default(schemas.float, 1.5),
		state = schemas.one_of("new", "used"),
	),
	key = "id",
)

authors = @orm.table("driver_author", (name = name), key = "id")

numbered = @orm.table("driver_number", (name = name), key = "id")

wrote = @orm.table("driver_wrote", (author = schemas.int, book = schemas.int))

people = @orm.table("driver_person", (name = name, boss = schemas.optional(schemas.int)), key = "id")

// Runs a function when none of the tables is there.
clean = [A, N](body : () <- (..N) -> A) <- (db : sql.#Sql) -> A {
	arrays.each(
		arrays.of("wrote", "book", "author", "person", "stock", "seat", "kind", "order", "tick", "point", "a", "kept"),
		(table : String) { db.script("drop table if exists driver_" <> table) },
	)
	db.script("drop table if exists i_migrations")
	body()
}

book = (
	title : String,
	year  : Int,
	read  : Bool = #False(),
	note  : Option[String] = #None(),
	cover : Option[bytes.Bytes] = #None(),
) {
	(title = title, year = year, read = read, note = note, tags = arrays.of("novel"), cover = cover, price = 2.5, state = "new")
}

// Runs a function with four books, of which the first has the author Austen.
library = [A, N](body : () <- (..N) -> A) -> A {
	clean(() {
		orm.create(books.all, orm.unique(books.title), orm.index(books.year))
		orm.create(authors.all)
		orm.create(wrote.all, orm.references(wrote.author, authors.id), orm.references(wrote.book, books.id, removed = "cascade"))
		orm.insert_all(books.all, arrays.of(
			book("Emma", 1815, read = #True(), note = #Some("a novel")),
			book("Ulysses", 1922),
			book("Persuasion", 1817),
			book("Dubliners", 1914),
		))
		_ = orm.insert(authors.all, (name = "Austen"))
		_ = orm.insert(wrote.all, (author = 1, book = 1))
		body()
	})
}

shelf = orm.from(books.all)

titles = shelf |> orm.order_by(orm.asc(books.title)) |> orm.select(orm.only(books.title))

// Runs a function with a table of the numbers from 1 to 3.
with_points = [A, N](body : () <- (..N) -> A) <- (db : sql.#Sql) -> A {
	clean(() {
		db.script("create table driver_point (x integer primary key); insert into driver_point values (1), (2), (3)")
		body()
	})
}

count = () { sql.first(schemas.int, "select count(*) from driver_point") }

kind =
	  (_ : sql.#Busy) { "busy" }
	& (sql.#Violation(constraint, ..)) -> String { constraint }
	& (_ : sql.#Rejected) { "rejected" }
	& (_ : sql.#Unreachable) { "unreachable" }
	& (_ : sql.#Mismatch) { "mismatch" }

// ---- Values and statements ----

kinds = @orm.table(
	"driver_kind",
	(
		flag    = schemas.default(schemas.bool, #True()),
		count   = schemas.default(schemas.optional(schemas.int), #None()),
		size    = schemas.float,
		word    = schemas.default(schemas.string, "it's"),
		short   = schemas.default(name, "?"),
		picture = schemas.default(schemas.bytes, encoding.to_utf8("é")),
		scan    = schemas.optional(schemas.bytes),
		level   = schemas.default(schemas.one_of(1, 2), 2),
		mixed   = schemas.one_of("a", 1, 2.5),
		list    = schemas.array(schemas.optional(schemas.int)),
		moment  = schemas.default(time.schema, time.#Instant(milliseconds = 1500)),
		day     = schemas.optional(schemas.string |> schemas.format("date")),
		code    = schemas.optional(schemas.string |> schemas.format("uuid")),
		price   = schemas.default(decimals.schema, decimals.of("1.50")),
	),
	key = "id",
)

every_kind_of_value_comes_back = () {
	clean(() <- (db : sql.#Sql) {
		orm.create(kinds.all)
		orm.check(kinds.all)
		testing.equal(orm.migration(kinds.all), "")
		// The database fills in what the statement leaves out.
		_ = sql.execute("insert into driver_kind (size, mixed, list) values (?, ?, ?)", 3, "2.5", "[]")
		usual = (
			flag    = #True(),
			count   = #None(),
			size    = 3.0,
			word    = "it's",
			short   = "?",
			picture = encoding.to_utf8("é"),
			scan    = #None(),
			level   = 2,
			mixed   = 2.5,
			list    = arrays.of(),
			moment  = time.#Instant(milliseconds = 1500),
			day     = #None(),
			code    = #None(),
			price   = decimals.of("1.5"),
		)
		testing.equal(orm.all(orm.from(kinds.all)), arrays.of((id = 1, ..usual)))
		rows = arrays.of(
			usual,
			(
				flag    = #False(),
				count   = #Some(-9223372036854775807),
				size    = 0.1,
				word    = "\"é😀\"\\\n\t%_?$1:x@y -- no comment",
				short   = "",
				picture = bytes.empty(),
				scan    = #Some(bytes.from_array(arrays.of(0, 39, 92, 255))),
				level   = 1,
				mixed   = "a",
				list    = arrays.of(#Some(1), #None()),
				moment  = time.#Instant(milliseconds = 1798132200007),
				day     = #Some("2026-12-24"),
				code    = #Some("6f1c1d9e-2c0f-4b43-9d5b-0a4a5d1f7c11"),
				price   = decimals.of("-1234567890123456.000000001"),
			),
			(..usual, count = #Some(9223372036854775807), size = -1.7976931348623157e308, mixed = 1, price = decimals.of("10.25")),
		)
		_ = orm.delete(orm.from(kinds.all))
		orm.insert_all(kinds.all, rows)
		testing.equal(
			arrays.map(orm.all(orm.from(kinds.all) |> orm.order_by(orm.asc(kinds.id))), (row) { (..row, id = 0) }),
			arrays.map(rows, (row) { (..row, id = 0) }),
		)
		// Each can be compared, also what a database has a type of its own for.
		count_where = (operand : orm.#Expression[Bool]) { orm.count(orm.from(kinds.all) |> orm.where(operand)) }
		testing.equal(count_where(orm.eq(kinds.flag, #False())), 1)
		testing.equal(count_where(orm.eq(kinds.count, #Some(9223372036854775807))), 1)
		testing.equal(count_where(orm.eq(kinds.word, "it's")), 2)
		testing.equal(count_where(orm.eq(kinds.picture, bytes.empty())), 1)
		testing.equal(count_where(orm.eq(kinds.mixed, "a")), 1)
		testing.equal(count_where(orm.eq(kinds.list, arrays.of(#Some(1), #None()))), 1)
		testing.equal(count_where(orm.eq(kinds.moment, time.#Instant(milliseconds = 1500))), 2)
		testing.equal(count_where(orm.gt(kinds.moment, time.#Instant(milliseconds = 1000))), 3)
		testing.equal(count_where(orm.gt(kinds.moment, time.#Instant(milliseconds = 1501))), 1)
		testing.equal(count_where(orm.eq(kinds.day, #Some("2026-12-24"))), 1)
		testing.equal(count_where(orm.eq(kinds.code, #Some("6f1c1d9e-2c0f-4b43-9d5b-0a4a5d1f7c11"))), 1)
		// Decimals compare as numbers, with every digit.
		testing.equal(count_where(orm.eq(kinds.price, decimals.of("10.250"))), 1)
		testing.equal(count_where(orm.gt(kinds.price, decimals.of("9"))), 1)
		testing.equal(count_where(orm.eq(kinds.price, decimals.of("-1234567890123456.000000001"))), 1)
		testing.equal(count_where(orm.eq(kinds.price, decimals.of("-1234567890123456.000000002"))), 0)
		testing.equal(
			orm.all(orm.from(kinds.all) |> orm.order_by(orm.asc(kinds.price)) |> orm.select(orm.only(kinds.price))),
			arrays.of(decimals.of("-1234567890123456.000000001"), decimals.of("1.5"), decimals.of("10.25")),
		)
		testing.equal(sql.first(decimals.schema, "select max(price) from driver_kind"), #Some(decimals.of("10.25")))
		testing.equal(
			sql.first(decimals.schema, "select price from driver_kind where price > ?", decimals.of("2")),
			#Some(decimals.of("10.25")),
		)
		// An instant is a value of any statement, and a text of ISO 8601 when it is read.
		testing.equal(
			sql.first(time.schema, "select max(moment) from driver_kind where moment < ?", time.#Instant(milliseconds = 1501)),
			#Some(time.#Instant(milliseconds = 1500)),
		)
		db.script("delete from driver_kind")
	})
}

any_row_comes_back = () {
	clean(() {
		kept = @orm.table(
			"driver_kept",
			(
				number = schemas.int,
				ratio  = schemas.float,
				flag   = schemas.bool,
				text   = schemas.string,
				data   = schemas.bytes,
				note   = schemas.optional(schemas.string),
				list   = schemas.array(schemas.optional(schemas.string)),
			),
			key = "id",
		)
		orm.create(kept.all)
		// PostgreSQL has no text with the character U+0000.
		plain = (text : String) { strings.replace(text, "\u{0}", "") }
		testing.property(schemas.array(kept.all.new), (values) {
			rows = arrays.map(values, (row) {
				(
					..row,
					text = plain(row.text),
					note = options.map(row.note, plain),
					list = arrays.map(row.list, (item) { options.map(item, plain) }),
				)
			})
			_ = orm.delete(orm.from(kept.all))
			orm.insert_all(kept.all, rows)
			found = orm.from(kept.all) |> orm.order_by(orm.asc(kept.id)) |> orm.all
			testing.equal(arrays.map(found, (row) { (..row, id = 0) }), arrays.map(rows, (row) { (..row, id = 0) }))
		})
	})
}

a_statement_has_its_values = () {
	with_points(() <- (db : sql.#Sql) {
		testing.equal(sql.execute("insert into driver_point values (?)", 7).changed, 1)
		testing.equal(sql.execute("update driver_point set x = x + 10").changed, 4)
		testing.equal(sql.execute("delete from driver_point where x = ?", 5).changed, 0)
		testing.equal(sql.execute("select x from driver_point").changed, 0)
		testing.equal(
			sql.rows("select x, 'a?' as \"b?\" from driver_point where x > ? /* ? */ order by x -- ?", 12),
			arrays.of(arrays.of(13, "a?"), arrays.of(17, "a?")),
		)
		testing.equal(
			sql.query("select x as \"X y\" from driver_point where x = 17;"),
			arrays.of(maps.from_array(arrays.of(("X y", 17)))),
		)
		testing.each(
			arrays.of(
				"select * from driver_nowhere",
				"select 1; select 2",
				"select x from driver_point where x = ?",
				"not sql",
				"",
				"  -- nothing",
			),
			(statement) { testing.equal(kind(testing.raises(() { sql.rows(statement) })), "rejected") },
		)
		testing.equal(kind(testing.raises(() { sql.rows("select x from driver_point", 1) })), "rejected")
		db.script("")
		db.script("delete from driver_point where x = 11; ; delete from driver_point where x = 12;\n-- the end")
		testing.equal(count(), #Some(2))
		testing.equal(kind(testing.raises(() { db.script("delete from driver_point; not sql") })), "rejected")
	})
}

a_violation_names_its_constraint = () {
	clean(() <- (db : sql.#Sql) {
		db.script("create table driver_a (x integer primary key, y varchar(20) not null unique, z integer, foreign key (z) references driver_a (x), check (z < 9))")
		db.script("insert into driver_a values (1, 'taken', null)")
		testing.each(
			arrays.of(
				("insert into driver_a values (1, 'b', null)", "unique"),
				("insert into driver_a values (2, 'taken', null)", "unique"),
				("insert into driver_a values (2, null, null)", "not null"),
				("insert into driver_a values (2, 'b', 3)", "foreign key"),
				("insert into driver_a values (2, 'b', 10)", "check"),
			),
			((statement, constraint)) { testing.equal(kind(testing.raises(() { sql.execute(statement) })), constraint) },
		)
		_ = sql.execute("insert into driver_a values (2, 'b', 1)")
		testing.equal(kind(testing.raises(() { sql.execute("delete from driver_a where x = 1") })), "foreign key")
	})
}

rows_come_one_after_the_other = () {
	clean(() <- (db : sql.#Sql) {
		seats_with(1000)
		total = () { sql.first(schemas.int, "select count(*) from driver_seat") }
		(_, sum) = states.run(0, () <- (sum : states.#State[Int]) {
			sql.each(schemas.int, (x) { sum.put(sum.get() + x) }, "select number from driver_seat where number >= ?", 1)
		})
		testing.equal(sum, 499500)
		// It can stop before the end, and the connection is free again.
		testing.equal(testing.raises(() { sql.each(schemas.int, raise, "select number from driver_seat order by number") }), 0)
		testing.equal(total(), #Some(1000))
		// In a transaction there is no other connection.
		nested = () {
			db.transaction(() { sql.each(schemas.int, (_) { db.script("delete from driver_seat") }, "select number from driver_seat") })
		}
		testing.equal(kind(testing.raises(nested)), "rejected")
		testing.equal(total(), #Some(1000))
	})
}

seats = @orm.table("driver_seat", (row = name, number = schemas.int, guest = name))

seats_with = (count : Int) {
	orm.create(
		seats.all,
		orm.primary(seats.row) |> orm.together(seats.number),
		orm.index(seats.guest) |> orm.together(seats.row),
	)
	orm.insert_all(seats.all, seats_of(count))
}

seats_of = (count : Int) { arrays.init(count, (index) { (row = "A", number = index, guest = "g" <> show(index)) }) }

a_known_statement_sees_a_changed_table = () {
	clean(() <- (db : sql.#Sql) {
		db.script("create table driver_a (x integer); insert into driver_a values (1)")
		read = () { sql.query("select * from driver_a") }
		testing.each(arrays.range(0, 4), (_) { testing.equal(read(), arrays.of(maps.from_array(arrays.of(("x", 1))))) })
		db.script("alter table driver_a add column y integer default 2")
		testing.equal(read(), arrays.of(maps.from_array(arrays.of(("x", 1), ("y", 2)))))
	})
}

a_statement_can_be_cancelled = () <- (clock : #Clock) {
	clean(() {
		seats_with(1000)
		// It would take years.
		tables = strings.join(arrays.map(arrays.range(0, 6), (n) { "driver_seat s" <> show(n) }), ", ")
		sums = "s0.number + s1.number + s2.number <> s3.number + s4.number + s5.number"
		start = clock.now()
		stopped = tasks.timeout(time.milliseconds(100), () { sql.rows("select count(*) from " <> tables <> " where " <> sums) })
		testing.equal(stopped, #None())
		testing.check(clock.now() - start < 5000, "It took " <> show(clock.now() - start) <> " ms to stop.")
		testing.equal(sql.first(schemas.int, "select count(*) from driver_seat"), #Some(1000))
	})
}

// ---- Transactions ----

a_transaction_happens_as_a_whole = () {
	with_points(() <- (db : sql.#Sql) {
		testing.equal(
			testing.raises(() {
				db.transaction(() {
					_ = sql.execute("delete from driver_point")
					testing.equal(count(), #Some(0))
					raise("changed my mind")
				})
			}),
			"changed my mind",
		)
		testing.equal(count(), #Some(3))
		arrays.each(arrays.of(sql.#Usual(), sql.#Snapshot(), sql.#Serializable()), (isolation) {
			last = "delete from driver_point where x = (select max(x) from (select x from driver_point) p)"
			db.transaction(() { db.script(last) }, isolation = isolation)
		})
		testing.equal(count(), #Some(0))
	})
}

a_transaction_can_be_a_part_of_another = () {
	with_points(() <- (db : sql.#Sql) {
		db.transaction(() {
			_ = sql.execute("delete from driver_point where x = 1")
			testing.equal(
				testing.raises(() {
					db.transaction(() {
						_ = sql.execute("delete from driver_point")
						raise("not that")
					})
				}),
				"not that",
			)
			testing.equal(count(), #Some(2))
			// What the database refuses in a part does not end the whole.
			taken = () { db.transaction(() { sql.execute("insert into driver_point values (2)") }) }
			testing.equal(kind(testing.raises(taken)), "unique")
			testing.equal(count(), #Some(2))
			db.transaction(() { db.transaction(() { db.script("delete from driver_point where x = 2") }) })
		})
		testing.equal(count(), #Some(1))
	})
}

// A database can undo a transaction in which a statement failed. The program has to learn of it.
no_change_is_lost_in_silence = () {
	with_points(() <- (db : sql.#Sql) {
		outcome = catch(() {
			db.transaction(() {
				_ = sql.execute("insert into driver_point values (4)")
				_ = catch(() { sql.execute("insert into driver_point values (4)") })
				()
			})
		})
		kept = outcome |> (#Ok(_)) { 4 } & (#Error(_ : sql.SqlError)) { 3 }
		testing.equal(count(), #Some(kept))
	})
}

tasks_share_a_transaction = () {
	with_points(() <- (db : sql.#Sql) {
		outcomes = db.transaction(() {
			tasks.map(arrays.range(10, 30), (n) {
				catch(() {
					db.transaction(() {
						_ = sql.execute("insert into driver_point values (?)", n)
						@if(n % 2 == 0, (), raise("odd"))
					})
				})
			})
		})
		testing.equal(outcomes, arrays.init(20, (n) { @if(n % 2 == 0, #Ok(()), #Error("odd")) }))
		testing.equal(sql.all(schemas.int, "select x from driver_point where x >= 10 order by x"), arrays.init(10, (n) { 10 + n * 2 }))
	})
}

// Each reads and then writes, and tries again a little later when another one was in the way.
no_change_is_lost_among_tasks = () {
	with_points(() <- (db : sql.#Sql) {
		add = () {
			db.transaction(() {
				next = 1 + options.default_value(sql.first(schemas.int, "select max(x) from driver_point"), 0)
				_ = sql.execute("insert into driver_point values (?)", next)
				()
			}, isolation = sql.#Serializable())
		}
		pauses = schedules.exponential(time.milliseconds(2))
			|> schedules.capped(time.milliseconds(100))
			|> schedules.jittered
		_ = tasks.map(arrays.range(0, 20), (_) {
			schedules.retry(add, pauses |> schedules.limited(100), again = (problem) { kind(problem) == "busy" })
		}, concurrency = 20)
		testing.equal(sql.rows("select count(*), max(x) from driver_point"), arrays.of(arrays.of(23, 23)))
	})
}

steps_run_once = () {
	clean(() {
		create = ("create a", "create table driver_a (x integer)")
		fill = ("fill it", "insert into driver_a values (1)")
		_ = tasks.map(arrays.range(0, 8), (_) { sql.migrate(create, fill) })
		more = ("add a column", "alter table driver_a add column y integer")
		sql.migrate(create, fill, more)
		testing.equal(sql.rows("select x, y from driver_a"), arrays.of(arrays.of(1, json.#Null())))
		testing.equal(
			testing.raises(() { sql.migrate(create, more) }),
			sql.#Rejected(message = "Step 2 of the database is 'fill it', but that of the program is 'add a column'."),
		)
		broken = ("fail", "not sql")
		testing.equal(kind(testing.raises(() { sql.migrate(create, fill, more, broken) })), "rejected")
		sql.migrate(create, fill, more)
	})
}

tables_are_created_once = () {
	clean(() {
		_ = tasks.map(arrays.range(0, 8), (_) { orm.create(books.all, orm.index(books.year)) })
		testing.equal(orm.count(orm.from(books.all)), 0)
		orm.check(books.all)
	})
}

// ---- Queries ----

conditions_choose_the_rows = () {
	library(() {
		testing.each(
			arrays.of(
				(orm.eq(books.year, 1815), "Emma"),
				(orm.ne(books.year, 1815), "Dubliners Persuasion Ulysses"),
				(orm.lt(books.year, 1817), "Emma"),
				(orm.le(books.year, 1817), "Emma Persuasion"),
				(orm.gt(books.year, 1914), "Ulysses"),
				(orm.ge(books.year, 1914), "Dubliners Ulysses"),
				(orm.eq(books.read, #True()), "Emma"),
				(orm.eq(books.note, #Some("a novel")), "Emma"),
				(orm.eq(books.note, #None()), "Dubliners Persuasion Ulysses"),
				(orm.ne(books.note, #None()), "Emma"),
				(orm.ne(books.note, #Some("a novel")), "Dubliners Persuasion Ulysses"),
				(orm.eq(books.title, "emma"), ""),
				(orm.like(books.title, "U%"), "Ulysses"),
				(orm.like(books.title, "_mma"), "Emma"),
				(orm.like(books.note, "%nov%"), "Emma"),
				(orm.among(books.year, arrays.of(1914, 1922, 2000)), "Dubliners Ulysses"),
				(orm.among(books.year, arrays.of()), ""),
				(orm.all_of(orm.ge(books.year, 1815), orm.lt(books.year, 1914)), "Emma Persuasion"),
				(orm.any_of(orm.eq(books.year, 1815), orm.eq(books.year, 1922)), "Emma Ulysses"),
				(orm.all_of(), "Dubliners Emma Persuasion Ulysses"),
				(orm.any_of(), ""),
				(orm.negate(orm.any_of(orm.eq(books.year, 1815), orm.eq(books.year, 1922))), "Dubliners Persuasion"),
				(orm.gt(orm.expression(schemas.int, "length(?)", books.title.sql), 7), "Dubliners Persuasion"),
				(orm.eq(orm.expression(schemas.int, "(? + ?) % ?", books.year.sql, 1, 100), 15), "Dubliners"),
			),
			((condition, expected)) {
				testing.equal(strings.join(titles |> orm.where(condition) |> orm.all, " "), expected)
			},
		)
		testing.equal(orm.count(shelf |> orm.where(books.read)), 1)
		testing.equal(orm.count(shelf |> orm.where(orm.negate(books.read))), 3)
	})
}

rows_have_an_order_and_a_window = () {
	library(() {
		window = titles
			|> orm.limit(2)
			|> orm.offset(1)
		testing.equal(orm.all(window), arrays.of("Emma", "Persuasion"))
		testing.equal(titles |> orm.offset(3) |> orm.all, arrays.of("Ulysses"))
		testing.equal(titles |> orm.limit(0) |> orm.all, arrays.of())
		testing.equal(titles |> orm.limit(0) |> orm.first, #None())
		testing.equal(orm.first(titles), #Some("Dubliners"))
		testing.equal(titles |> orm.offset(1) |> orm.first, #Some("Emma"))
		testing.equal(orm.count(titles), 4)
		testing.equal(titles |> orm.limit(3) |> orm.count, 3)
		_ = orm.insert(books.all, book("Adam", 1922))
		newest_first = shelf
			|> orm.order_by(orm.desc(books.year))
			|> orm.order_by(orm.asc(books.title))
			|> orm.select(orm.only(books.title))
		testing.equal(orm.all(newest_first), arrays.of("Adam", "Ulysses", "Dubliners", "Persuasion", "Emma"))
		(_, seen) = states.run("", () <- (seen : states.#State[String]) {
			newest_first |> orm.each((title) { seen.put(seen.get() <> title <> ".") })
		})
		testing.equal(seen, "Adam.Ulysses.Dubliners.Persuasion.Emma.")
	})
}

tables_are_joined = () {
	library(() {
		written = shelf
			|> orm.join(wrote.all, orm.same(wrote.book, books.id))
			|> orm.join(authors.all, orm.same(wrote.author, authors.id))
		testing.equal(arrays.map(orm.all(written), (row) { (row.0.0.title, row.1.name) }), arrays.of(("Emma", "Austen")))
		credits = shelf
			|> orm.left_join(wrote.all, orm.same(wrote.book, books.id))
			|> orm.order_by(orm.asc(books.id))
			|> orm.limit(2)
		testing.equal(
			arrays.map(orm.all(credits), (row) { (row.0.title, row.1) }),
			arrays.of(("Emma", #Some((author = 1, book = 1))), ("Ulysses", #None())),
		)
		selection = orm.pair(orm.only(books.title), orm.optional(orm.only(wrote.author)))
		testing.equal(credits |> orm.select(selection) |> orm.all, arrays.of(("Emma", #Some(1)), ("Ulysses", #None())))
	})
	clean(() {
		orm.create(people.all, orm.references(orm.some(people.boss), people.id))
		ada = orm.insert(people.all, (name = "Ada", boss = #None()))
		orm.insert_all(people.all, arrays.of((name = "Grace", boss = #Some(ada)), (name = "Alan", boss = #Some(ada))))
		bosses = people.aliased("boss")
		on = orm.same(orm.some(people.boss), bosses.id)
		pairs = orm.from(people.all)
			|> orm.left_join(bosses.all, on)
			|> orm.order_by(orm.asc(people.name))
			|> orm.select(orm.pair(orm.only(people.name), orm.optional(orm.only(bosses.name))))
		testing.equal(orm.all(pairs), arrays.of(("Ada", #None()), ("Alan", #Some("Ada")), ("Grace", #Some("Ada"))))
		reports = orm.from(people.all)
			|> orm.join(bosses.all, on)
			|> orm.where(orm.eq(bosses.name, "Ada"))
		testing.equal(orm.count(reports), 2)
		alan = orm.from(bosses.all) |> orm.where(orm.eq(bosses.name, "Alan"))
		testing.equal(alan |> orm.update(orm.set(bosses.boss, #None())), 1)
		testing.equal(orm.from(people.all) |> orm.where(orm.eq(people.boss, #None())) |> orm.count, 2)
	})
}

rows_have_rows_that_belong_to_them = () {
	library(() {
		joyce = orm.insert(authors.all, (name = "Joyce"))
		_ = orm.insert(authors.all, (name = "Nobody"))
		orm.insert_all(wrote.all, arrays.of((author = joyce, book = 2), (author = joyce, book = 4)))
		written = shelf
			|> orm.join(wrote.all, orm.same(wrote.book, books.id))
			|> orm.order_by(orm.asc(books.title))
			|> orm.select(orm.only(books.title))
		by_id = orm.from(authors.all) |> orm.order_by(orm.asc(authors.id))
		found = orm.with_many(orm.all(by_id), (author) { author.id }, written, wrote.author)
		testing.equal(
			arrays.map(found, ((author, own)) { (author.name, own) }),
			arrays.of(("Austen", arrays.of("Emma")), ("Joyce", arrays.of("Dubliners", "Ulysses")), ("Nobody", arrays.of())),
		)
	})
}

rows_are_grouped = () {
	library(() {
		_ = orm.insert(books.all, book("Howards End", 1910, read = #True()))
		totals = @orm.fields((
			rows   = orm.count_all(),
			notes  = orm.count_of(books.note),
			states = orm.count_of(books.state, is_distinct = #True()),
			years  = orm.sum(books.year),
			prices = orm.sum_float(books.price),
			usual  = orm.average(books.year),
			last   = orm.max(orm.otherwise(books.note, "")),
		))
		testing.equal(
			orm.all(shelf |> orm.select(totals)),
			arrays.of((
				rows   = 5,
				notes  = 1,
				states = 1,
				years  = #Some(9378),
				prices = #Some(12.5),
				usual  = #Some(1875.6),
				last   = #Some("a novel"),
			)),
		)
		none = shelf
			|> orm.where(orm.eq(books.year, 1))
			|> orm.select(orm.pair(orm.only(orm.sum(books.year)), orm.only(orm.count_all())))
		testing.equal(orm.all(none), arrays.of((#None(), 0)))
		by_state = shelf
			|> orm.group_by(books.read)
			|> orm.order_by(orm.asc(books.read))
			|> orm.select(@orm.fields((read = books.read, books = orm.count_all(), newest = orm.max(books.year))))
		testing.equal(
			orm.all(by_state),
			arrays.of((read = #False(), books = 3, newest = #Some(1922)), (read = #True(), books = 2, newest = #Some(1910))),
		)
		large = by_state
			|> orm.having(orm.gt(orm.count_all(), 2))
			|> orm.select(orm.only(books.read))
		testing.equal(orm.all(large), arrays.of(#False()))
		testing.equal(orm.count(by_state), 2)
		testing.equal(orm.count(by_state |> orm.group_by(books.year)), 5)
		book_states = shelf |> orm.select(orm.only(books.state))
		testing.equal(orm.all(orm.distinct(book_states)), arrays.of("new"))
		testing.equal(orm.count(orm.distinct(book_states)), 1)
		testing.equal(orm.count(book_states), 5)
	})
}

queries_are_parts_of_others = () {
	library(() {
		with_author = orm.from(wrote.all) |> orm.select(orm.only(wrote.book))
		testing.equal(titles |> orm.where(orm.among(books.id, with_author)) |> orm.all, arrays.of("Emma"))
		by_someone = orm.exists(orm.from(wrote.all) |> orm.where(orm.same(wrote.book, books.id)))
		testing.equal(titles |> orm.where(orm.negate(by_someone)) |> orm.count, 3)

		orm.insert_all(wrote.all, arrays.of((author = 1, book = 3)))
		busy = @orm.subquery("busy", orm.from(wrote.all) |> orm.group_by(wrote.author), (
			author = wrote.author,
			books  = orm.count_all(),
		))
		found = orm.from(authors.all)
			|> orm.join(busy.all, orm.same(busy.author, authors.id))
			|> orm.where(orm.gt(busy.books, 1))
			|> orm.select(@orm.fields((name = authors.name, books = busy.books)))
		testing.equal(orm.all(found), arrays.of((name = "Austen", books = 2)))
		testing.equal(orm.count(found), 1)
		most = @orm.subquery("most", orm.from(busy.all), (books = orm.otherwise(orm.max(busy.books), 0)))
		busiest = orm.from(busy.all)
			|> orm.join(most.all, orm.same(busy.books, most.books))
			|> orm.select(orm.only(busy.author))
		testing.equal(orm.all(busiest), arrays.of(1))

		old = shelf |> orm.where(orm.lt(books.year, 1900)) |> orm.select(orm.only(books.title))
		ending_in_s = shelf |> orm.where(orm.like(books.title, "%s")) |> orm.select(orm.only(books.title))
		titles_of = (query : orm.#Query[String]) { query |> orm.order_by(orm.asc(books.title)) |> orm.all }
		testing.equal(titles_of(orm.union(old, ending_in_s)), arrays.of("Dubliners", "Emma", "Persuasion", "Ulysses"))
		testing.equal(orm.count(orm.union_all(old, old)), 4)
		testing.equal(titles_of(orm.intersect(shelf |> orm.select(orm.only(books.title)), ending_in_s)), arrays.of("Dubliners", "Ulysses"))
		have_been_read = shelf |> orm.where(books.read) |> orm.select(orm.only(books.title))
		testing.equal(titles_of(orm.except(old, have_been_read)), arrays.of("Persuasion"))
		newest = shelf
			|> orm.order_by(orm.desc(books.year))
			|> orm.limit(1)
			|> orm.select(orm.only(books.title))
		oldest = shelf
			|> orm.order_by(orm.asc(books.year))
			|> orm.limit(1)
			|> orm.select(orm.only(books.title))
		testing.equal(titles_of(orm.union(newest, oldest)), arrays.of("Emma", "Ulysses"))
		testing.equal(titles_of(orm.except(orm.union(old, ending_in_s), newest) |> orm.limit(2)), arrays.of("Dubliners", "Emma"))
	})
}

// ---- Changes ----

rows_are_changed_and_removed = () {
	library(() {
		ulysses = shelf |> orm.where(orm.eq(books.title, "Ulysses"))
		testing.equal(orm.update(ulysses, orm.set(books.read, #True()), orm.set(books.note, #Some("long"))), 1)
		changed = orm.select(ulysses, orm.pair(orm.only(books.read), orm.only(books.note)))
		testing.equal(orm.first(changed), #Some((#True(), #Some("long"))))
		testing.equal(orm.update(ulysses), 0)
		testing.equal(orm.update(shelf, orm.set(books.state, "used")), 4)
		// A row that is as it should be already counts as well.
		testing.equal(orm.update(shelf, orm.set(books.state, "used")), 4)
		later = orm.set_to(books.year, orm.expression(schemas.int, "? + ?", books.year.sql, 100))
		testing.equal(shelf |> orm.where(orm.lt(books.year, 1900)) |> orm.update(later), 2)
		years = shelf
			|> orm.order_by(orm.asc(books.id))
			|> orm.select(orm.only(books.year))
		testing.equal(orm.all(years), arrays.of(1915, 1922, 1917, 1914))
		testing.equal(kind(testing.raises(() { orm.delete(orm.from(authors.all)) })), "foreign key")
		testing.equal(kind(testing.raises(() { orm.insert(wrote.all, (author = 99, book = 1)) })), "foreign key")
		// What refers to the row goes with it.
		testing.equal(shelf |> orm.where(orm.eq(books.title, "Emma")) |> orm.delete, 1)
		testing.equal((orm.count(shelf), orm.count(orm.from(wrote.all))), (3, 0))
		testing.equal(orm.delete(shelf), 3)
		testing.equal(orm.delete(shelf), 0)
	})
}

many_rows_are_added = () {
	clean(() {
		seats_with(2500)
		testing.equal(orm.from(seats.all) |> orm.order_by(orm.asc(seats.number)) |> orm.all, seats_of(2500))
		// All of them, or none.
		_ = orm.delete(orm.from(seats.all) |> orm.where(orm.lt(seats.number, 2400)))
		testing.equal(kind(testing.raises(() { orm.insert_all(seats.all, seats_of(2500)) })), "unique")
		testing.equal(orm.count(orm.from(seats.all)), 100)
		orm.insert_all(seats.all, arrays.of())
		// A row can be only its key.
		ticks = @orm.table("driver_tick", (), key = "id")
		orm.create(ticks.all)
		orm.insert_all(ticks.all, arrays.of((), ()))
		testing.equal(orm.insert(ticks.all, ()), 3)
		testing.equal(orm.count(orm.from(ticks.all)), 3)
	})
}

stock = @orm.table("driver_stock", (isbn = name, copies = schemas.int, place = schemas.optional(schemas.string)))

a_row_is_there_or_added = () {
	clean(() {
		one_per_isbn = orm.unique(stock.isbn)
		orm.create(stock.all, one_per_isbn)
		stock_rows = () { orm.from(stock.all) |> orm.order_by(orm.asc(stock.isbn)) |> orm.all }
		emma = (copies : Int, place : Option[String]) { (isbn = "emma", copies = copies, place = place) }
		testing.check(orm.insert_new(stock.all, emma(1, #None()), one_per_isbn), "The first row of the ISBN was not added.")
		testing.check(not(orm.insert_new(stock.all, emma(5, #None()), one_per_isbn)), "A second row of the ISBN was added.")
		testing.equal(stock_rows(), arrays.of(emma(1, #None())))
		orm.upsert(stock.all, emma(2, #Some("A1")), one_per_isbn)
		testing.equal(stock_rows(), arrays.of(emma(2, #Some("A1"))))
		more = orm.set_to(stock.copies, orm.expression(schemas.int, "? + ?", stock.copies.sql, orm.proposed(stock.copies).sql))
		orm.upsert(stock.all, emma(3, #None()), one_per_isbn, more)
		orm.upsert(stock.all, (isbn = "ulysses", copies = 3, place = #None()), one_per_isbn, more)
		testing.equal(stock_rows(), arrays.of(emma(5, #Some("A1")), (isbn = "ulysses", copies = 3, place = #None())))
	})
}

changes_return_their_rows = () <- (db : sql.#Sql) {
	library(() {
		added = catch(() { orm.insert_returning(authors.all, (name = "Joyce")) })
		@if(
			db.dialect.returning,
			{
				testing.equal(added, #Ok((id = 2, name = "Joyce")))
				joyce = orm.from(authors.all) |> orm.where(orm.eq(authors.name, "Joyce"))
				testing.equal(orm.update_returning(joyce, orm.set(authors.name, "James Joyce")), arrays.of((id = 2, name = "James Joyce")))
				testing.equal(orm.update_returning(joyce, orm.set(authors.name, "Nobody")), arrays.of())
				removed = orm.from(authors.all)
					|> orm.where(orm.eq(authors.id, 2))
					|> orm.select(orm.only(authors.name))
				testing.equal(orm.delete_returning(removed), arrays.of("James Joyce"))
			},
			// MariaDB can do some of it.
			added
			|> (#Error(problem)) { testing.equal(kind(problem), "rejected") }
			 & (#Ok(row)) { testing.equal(row.name, "Joyce") },
		)
		_ = orm.delete(orm.from(authors.all) |> orm.where(orm.eq(authors.name, "Joyce")))
		testing.equal(orm.count(orm.from(authors.all)), 1)
	})
}

names_are_quoted = () {
	clean(() {
		orders = @orm.table("driver_order", (group = name, select = schemas.int), key = "from")
		orm.create(orders.all, orm.index(orders.group))
		orm.check(orders.all)
		evil = "'; drop table \"driver_order\"; --"
		_ = orm.insert(orders.all, (group = evil, select = 1))
		found = orm.from(orders.all)
			|> orm.where(orm.eq(orders.group, evil))
			|> orm.order_by(orm.asc(orders.select))
		testing.equal(orm.all(found), arrays.of((from = 1, group = evil, select = 1)))
		testing.equal(orm.update(found, orm.set(orders.select, 2)), 1)
	})
}

a_table_is_compared_with_the_database = () {
	clean(() <- (db : sql.#Sql) {
		// Some of the columns, one of them with another type, and one that only the database has.
		before = @orm.table("driver_person", (name = schemas.int, born = schemas.optional(schemas.int)), key = "id")
		orm.create(before.all)
		testing.equal(kind(testing.raises(() { orm.check(people.all) })), "rejected")
		step = strings.split(orm.migration(people.all), "\n")
		testing.equal(arrays.length(step), 3)
		testing.check(arrays.exists(step, (line) { strings.starts_with(line, "-- 'driver_person.name' holds ") }), show(step))
		testing.check(arrays.contains(step, "-- 'driver_person.born' is only in the database."), show(step))
		db.script(strings.join(step, "\n"))
		named = @orm.table("driver_person", (name = schemas.int, boss = schemas.optional(schemas.int)), key = "id")
		orm.check(named.all)
		testing.equal(orm.migration(authors.all), orm.definition(authors.all))
	})
}

// A table with rows gets the columns and the constraints that it lacks, and then lacks nothing.
a_table_gets_what_it_lacks = () {
	clean(() <- (db : sql.#Sql) {
		name = schemas.string |> schemas.max_length(40)
		before = @orm.table("driver_account", (owner = name), key = "id")
		orm.create(before.all)
		_ = orm.insert(before.all, (owner = "Ada"))
		accounts = @orm.table(
			"driver_account",
			(owner = name, iban = schemas.optional(name), boss = schemas.optional(schemas.int)),
			key = "id",
		)
		migration = () {
			orm.migration(
				accounts.all,
				orm.unique(accounts.iban),
				orm.index(accounts.owner),
				orm.references(orm.some(accounts.boss), accounts.id),
			)
		}
		db.script(migration())
		testing.equal(migration(), "")
		orm.check(accounts.all)
	})
}

rows_are_locked = () {
	library(() <- (db : sql.#Sql) {
		first = orm.from(authors.all) |> orm.limit(1) |> orm.select(orm.only(authors.id))
		orm.insert_all(authors.all, arrays.init(39, (n) { (name = "a" <> show(n)) }))
		_ = orm.delete(orm.from(wrote.all))
		// Workers take a job each, and none of them waits for another one.
		take = () {
			db.transaction(() {
				orm.all(orm.locked(first, others = "skip"))
				|> arrays.map((id) { orm.delete(orm.from(authors.all) |> orm.where(orm.eq(authors.id, id))) })
				|> arrays.sum
			})
		}
		taken = arrays.sum(tasks.map(arrays.range(0, 40), (_) { take() }))
		testing.equal(orm.count(orm.from(authors.all)), 40 - taken)
		testing.check(taken > 0, "Nobody took a job.")
	})
}

// verify checks the database that it is called with, one ability after the other, as steps of a test. It needs the real
// clock, and at least the time of a few hundred statements.
verify = () {
	testing.step("every kind of value comes back", every_kind_of_value_comes_back)
	testing.step("any row comes back", any_row_comes_back)
	testing.step("a statement has its values", a_statement_has_its_values)
	testing.step("a violation names its constraint", a_violation_names_its_constraint)
	testing.step("rows come one after the other", rows_come_one_after_the_other)
	testing.step("a known statement sees a changed table", a_known_statement_sees_a_changed_table)
	testing.step("a statement can be cancelled", a_statement_can_be_cancelled)
	testing.step("a transaction happens as a whole", a_transaction_happens_as_a_whole)
	testing.step("a transaction can be a part of another", a_transaction_can_be_a_part_of_another)
	testing.step("no change is lost in silence", no_change_is_lost_in_silence)
	testing.step("tasks share a transaction", tasks_share_a_transaction)
	testing.step("no change is lost among tasks", no_change_is_lost_among_tasks)
	testing.step("steps run once", steps_run_once)
	testing.step("tables are created once", tables_are_created_once)
	testing.step("conditions choose the rows", conditions_choose_the_rows)
	testing.step("rows have an order and a window", rows_have_an_order_and_a_window)
	testing.step("tables are joined", tables_are_joined)
	testing.step("rows have rows that belong to them", rows_have_rows_that_belong_to_them)
	testing.step("rows are grouped", rows_are_grouped)
	testing.step("queries are parts of others", queries_are_parts_of_others)
	testing.step("rows are changed and removed", rows_are_changed_and_removed)
	testing.step("many rows are added", many_rows_are_added)
	testing.step("a row is there or added", a_row_is_there_or_added)
	testing.step("changes return their rows", changes_return_their_rows)
	testing.step("names are quoted", names_are_quoted)
	testing.step("a table is compared with the database", a_table_is_compared_with_the_database)
	testing.step("a table gets what it lacks", a_table_gets_what_it_lacks)
	testing.step("rows are locked", rows_are_locked)
	testing.step("sessions are kept", sessions_are_kept)
	testing.step("jobs are done once", jobs_are_done_once)
	testing.step("a claim that waits can be stopped", a_claim_that_waits_can_be_stopped)
	testing.step("a number is given once", a_number_is_given_once)
}

sessions_are_kept = () <- (db : sql.#Sql) {
	db.script("drop table if exists driver_session")
	store = database.store("driver_session")
	// Making it again finds the table that is there.
	_ = database.store("driver_session")
	end = time.add(time.now(), time.minutes(1))
	store.save("a", "1", end)
	store.save("a", "2", end)
	testing.equal(store.load("a"), #Some(("2", end)))
	store.delete("a")
	testing.equal(store.load("a"), #None())
	store.save("b", "3", time.subtract(time.now(), time.seconds(1)))
	testing.equal(store.load("b"), #None())
}

jobs_are_done_once = () <- (db : sql.#Sql) {
	db.script("drop table if exists i_jobs")
	db.script("drop table if exists i_schedules")
	db.script("drop table if exists i_steps")
	db.script("drop table if exists i_claims")
	jobs.prepare()
	jobs.prepare()
	numbers = jobs.queue("driver", schemas.int)
	db.transaction(() {
		testing.check(jobs.add(numbers, 0, key = "first"), "The first job with the key was not added.")
		// The transaction goes on after the key was found to be taken.
		testing.check(not(jobs.add(numbers, -1, key = "first")), "A second job with the key was added.")
		arrays.each(arrays.range(1, 40), (number) {
			_ = jobs.add(numbers, number)
			()
		})
	})
	// The job that fails is expected, so it is not written about.
	log.silent(() {
		seen = queues.unbounded[Int]()
		// Four at once take jobs, and none takes a job that another one has.
		done = tasks.replicate(4, () { jobs.drain(numbers, seen.offer) })
		seen.close()
		testing.equal(arrays.sum(done), 40)
		testing.equal(jobs.backlog(numbers), 0)
		testing.equal(arrays.sort(queues.drain(seen)), arrays.range(0, 40))
		_ = jobs.add(numbers, 99)
		testing.equal(jobs.drain(numbers, (_ : Int) { raise("no") }, retry = schedules.recurs(1)), 2)
		found = arrays.map(jobs.failures(numbers), (job) { (job.value, job.error) })
		testing.equal(found, arrays.of((#Some(99), "\"no\"")))

		// Two programs that follow a schedule add one job for each of its times.
		stamps = jobs.queue("driver_times", schemas.string)
		each_second = cron.of("* * * * * *")
		_ = tasks.timeout(time.milliseconds(2300), () {
			tasks.both(
				() { jobs.every(stamps, "each second", each_second, time.format) },
				() { jobs.every(stamps, "each second", each_second, time.format) },
			)
		})
		stamped = queues.unbounded[String]()
		drained = jobs.drain(stamps, stamped.offer)
		stamped.close()
		times = queues.drain(stamped)
		testing.check(drained >= 1, "No time of the schedule added a job.")
		testing.equal(arrays.distinct(times), times)

		// A step that has run is not run again after a wait, and its result is kept until the job is done.
		walks = jobs.queue("driver_steps", schemas.int)
		_ = jobs.add(walks, 1)
		walked = queues.unbounded[String]()
		walk = (_ : Int) <- (steps : jobs.#Steps) {
			steps.run("before", () { walked.offer("before") })
			// Long enough that the drain that runs the step before cannot take the job again, however slow the disk is.
			steps.sleep("a moment", time.seconds(2))
			kept = steps.keep("kept", schemas.int, () { 7 })
			steps.run("after", () { walked.offer("after " <> show(kept)) })
		}
		testing.equal(jobs.drain(walks, walk), 1)
		time.sleep(time.milliseconds(2100))
		testing.equal(jobs.drain(walks, walk), 1)
		walked.close()
		testing.equal(queues.drain(walked), arrays.of("before", "after 7"))
		testing.equal(sql.first(schemas.int, "select count(*) from i_steps"), #Some(0))

		// A transaction keeps nothing of a step once another worker has taken the job, as the test says it has.
		db.script("drop table if exists driver_charged")
		db.script("create table driver_charged (attempt integer)")
		_ = jobs.add(walks, 2)
		charge = (_ : Int) <- (steps : jobs.#Steps) {
			db.transaction(() {
				steps.run("charge", () {
					_ = sql.execute("insert into driver_charged values (1)")
					_ = sql.execute("update i_claims set number = 2")
					()
				})
			})
		}
		testing.equal(jobs.drain(walks, charge), 1)
		testing.equal(sql.first(schemas.int, "select count(*) from driver_charged"), #Some(0))
	})
}

// A worker that is stopped while its claim waits for the claim of an attempt that still holds the job gives the claim
// up, which the driver has to be able to do to a statement that waits for a lock. A database whose transactions take
// turns has no row to wait for.
a_claim_that_waits_can_be_stopped = () <- (db : sql.#Sql) {
	@if(db.dialect.locks_rows, {
		jobs.prepare()
		held = jobs.queue("driver_held", schemas.int)
		_ = jobs.add(held, 1)
		id = options.or_panic(sql.first(schemas.int, "select id from i_jobs where queue = 'driver_held'"))
		locked = queues.unbounded[()]()
		release = queues.unbounded[()]()
		scopes.run(() {
			holder = tasks.start(() {
				db.transaction(() {
					_ = sql.execute("insert into i_claims (job, number) values (?, 0)", id)
					locked.offer(())
					_ = release.take()
					()
				})
			})
			_ = locked.take()
			// What the worker writes about the claim that it gives up is expected.
			worker = tasks.start(() {
				log.silent(() { jobs.work(held, (_ : Int) { () }) })
			})
			time.sleep(time.milliseconds(500))
			testing.equal(tasks.timeout(time.seconds(10), worker.cancel), #Some(()))
			release.offer(())
			holder.join()
		})
		testing.equal(sql.first(schemas.int, "select attempts from i_jobs where queue = 'driver_held'"), #Some(0))
	}, ())
}

// A program may keep the number of a removed row, such as of a job, so the database must not give it to another.
a_number_is_given_once = () <- (db : sql.#Sql) {
	db.script("drop table if exists driver_number")
	orm.create(numbered.all)
	first = orm.insert(numbered.all, (name = "a"))
	_ = orm.from(numbered.all) |> orm.delete
	testing.check(orm.insert(numbered.all, (name = "b")) > first, "The number of a removed row was given again.")
}
