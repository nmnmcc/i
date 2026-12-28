// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/states,
	(not, show) = std/core,
	std/data/bytes,
	std/data/encoding,
	std/data/schemas,
	std/data/strings,
	(#None, #Some, Option) = std/options,
	std/sql,
	std/sql/orm,
	std/sql/sqlite,
	std/system/time,
	std/testing,
)

(
	a_definition_is_sql,
	a_row_comes_back_as_it_was,
	conditions_choose_the_rows,
	rows_have_an_order_and_a_window,
	a_selection_takes_columns,
	tables_are_joined,
	a_table_is_joined_with_itself,
	rows_are_changed_and_removed,
	a_constraint_refuses_a_row,
	several_rows_are_added_together,
	a_row_that_does_not_fit_is_a_mismatch,
	a_table_is_checked_against_the_database,
	what_the_database_lacks_is_a_step,
	a_step_keeps_the_rows_and_adds_the_constraints,
	times_are_compared_as_times,
	names_are_quoted,
	a_mistake_in_a_program_is_a_panic,
	every_row_comes_back_as_it_was,
	every_kind_of_data_has_a_column,
	a_choice_of_any_kinds_comes_back,
	a_row_can_be_only_its_key,
	the_database_computes,
	rows_are_grouped,
	equal_rows_are_taken_once,
	a_query_is_a_part_of_another,
	a_subquery_is_a_table,
	queries_are_combined,
	rows_come_one_after_the_other,
	rows_have_rows_that_belong_to_them,
	a_row_is_there_or_added,
	changes_return_their_rows,
	a_column_is_changed_by_what_it_has,
	several_columns_are_a_key,
	many_rows_are_added,
	locks_are_a_part_of_the_statement,
	mistakes_in_a_query_are_panics,
)

books = @orm.table(
	"book",
	(
		title = schemas.string,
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

authors = @orm.table("author", (name = schemas.string), key = "id")

wrote = @orm.table("wrote", (author = schemas.int, book = schemas.int))

people = @orm.table("person", (name = schemas.string, boss = schemas.optional(schemas.int)), key = "id")

book = (
	title : String,
	year  : Int,
	read  : Bool = #False(),
	note  : Option[String] = #None(),
	cover : Option[bytes.Bytes] = #None(),
) {
	(title = title, year = year, read = read, note = note, tags = arrays.of("novel"), cover = cover, price = 2.5, state = "new")
}

// A database with four books, of which the first has the author Austen.
library = [A, N](body : () <- (..N, sql.#Sql) -> A) -> A {
	sqlite.memory(() {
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

a_definition_is_sql = () {
	sqlite.memory(() {
		testing.equal(
			orm.definition(books.all, orm.unique(books.title), orm.index(books.year)),
			strings.join(
				arrays.of(
					"create table if not exists \"book\" (\"id\" integer primary key autoincrement, \"title\" text not null,",
					"\"year\" integer not null, \"read\" integer not null, \"note\" text, \"tags\" text not null, \"cover\" blob,",
					"\"price\" real not null default (1.5), \"state\" text not null, unique (\"title\"));",
					"create index if not exists \"book_year\" on \"book\" (\"year\")",
				),
				" ",
			),
		)
		testing.equal(
			orm.definition(
				wrote.all,
				orm.references(wrote.author, authors.id),
				orm.references(wrote.book, books.id, removed = "cascade"),
				orm.primary(wrote.author) |> orm.together(wrote.book),
			),
			strings.join(
				arrays.of(
					"create table if not exists \"wrote\" (\"author\" integer not null, \"book\" integer not null,",
					"foreign key (\"author\") references \"author\" (\"id\"),",
					"foreign key (\"book\") references \"book\" (\"id\") on delete cascade,",
					"primary key (\"author\", \"book\"))",
				),
				" ",
			),
		)
	})
}

a_row_comes_back_as_it_was = () {
	library(() {
		cover = bytes.from_array(arrays.of(0, 1, 255))
		id = orm.insert(books.all, book("Sanditon", 1817, note = #Some("it's \"unfinished\""), cover = #Some(cover)))
		testing.equal(
			shelf |> orm.where(orm.eq(books.id, id)) |> orm.all,
			arrays.of((
				id    = 5,
				title = "Sanditon",
				year  = 1817,
				read  = #False(),
				note  = #Some("it's \"unfinished\""),
				tags  = arrays.of("novel"),
				cover = #Some(cover),
				price = 2.5,
				state = "new",
			)),
		)
	})
}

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
				(orm.like(books.title, "u%"), "Ulysses"),
				(orm.like(books.title, "_mma"), "Emma"),
				(orm.like(books.note, "%nov%"), "Emma"),
				(orm.among(books.year, arrays.of(1914, 1922, 2000)), "Dubliners Ulysses"),
				(orm.among(books.year, arrays.of()), ""),
				(orm.all_of(orm.ge(books.year, 1815), orm.lt(books.year, 1914)), "Emma Persuasion"),
				(orm.any_of(orm.eq(books.year, 1815), orm.eq(books.year, 1922)), "Emma Ulysses"),
				(orm.all_of(), "Dubliners Emma Persuasion Ulysses"),
				(orm.any_of(), ""),
				(orm.negate(orm.any_of(orm.eq(books.year, 1815), orm.eq(books.year, 1922))), "Dubliners Persuasion"),
				(orm.expression(schemas.bool, "length(\"book\".\"title\") > ?", 7), "Dubliners Persuasion"),
			),
			((condition, expected)) {
				testing.equal(strings.join(titles |> orm.where(condition) |> orm.all, " "), expected)
			},
		)
		// Each condition is one more that has to hold.
		both = titles
			|> orm.where(orm.any_of(orm.eq(books.year, 1815), orm.eq(books.year, 1922)))
			|> orm.where(orm.gt(books.year, 1900))
		testing.equal(orm.all(both), arrays.of("Ulysses"))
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
	})
}

a_selection_takes_columns = () {
	library(() {
		selection = orm.pair(orm.only(books.title), orm.pair(orm.only(books.read), orm.only(books.note)))
		old = shelf
			|> orm.where(orm.le(books.year, 1817))
			|> orm.order_by(orm.asc(books.year))
			|> orm.select(selection)
		testing.equal(orm.all(old), arrays.of(("Emma", (#True(), #Some("a novel"))), ("Persuasion", (#False(), #None()))))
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
}

a_table_is_joined_with_itself = () {
	sqlite.memory(() {
		orm.create(people.all)
		ada = orm.insert(people.all, (name = "Ada", boss = #None()))
		orm.insert_all(people.all, arrays.of((name = "Grace", boss = #Some(ada)), (name = "Alan", boss = #Some(ada))))
		bosses = people.aliased("boss")
		on = orm.expression(schemas.bool, "\"person\".\"boss\" = \"boss\".\"id\"")
		pairs = orm.from(people.all)
			|> orm.left_join(bosses.all, on)
			|> orm.order_by(orm.asc(people.name))
			|> orm.select(orm.pair(orm.only(people.name), orm.optional(orm.only(bosses.name))))
		testing.equal(orm.all(pairs), arrays.of(("Ada", #None()), ("Alan", #Some("Ada")), ("Grace", #Some("Ada"))))
		reports = orm.from(people.all)
			|> orm.join(bosses.all, on)
			|> orm.where(orm.eq(bosses.name, "Ada"))
		testing.equal(orm.count(reports), 2)
		// Changes reach the table under either name.
		alan = orm.from(bosses.all) |> orm.where(orm.eq(bosses.name, "Alan"))
		testing.equal(alan |> orm.update(orm.set(bosses.boss, #None())), 1)
		testing.equal(orm.from(bosses.all) |> orm.where(orm.eq(bosses.boss, #None())) |> orm.delete, 2)
		testing.equal(orm.from(people.all) |> orm.select(orm.only(people.name)) |> orm.all, arrays.of("Grace"))
	})
}

rows_are_changed_and_removed = () {
	library(() {
		ulysses = shelf |> orm.where(orm.eq(books.title, "Ulysses"))
		testing.equal(orm.update(ulysses, orm.set(books.read, #True()), orm.set(books.note, #Some("long"))), 1)
		changed = orm.select(ulysses, orm.pair(orm.only(books.read), orm.only(books.note)))
		testing.equal(orm.first(changed), #Some((#True(), #Some("long"))))
		testing.equal(orm.update(ulysses), 0)
		testing.equal(orm.update(shelf, orm.set(books.state, "used")), 4)
		// What refers to the row goes with it.
		testing.equal(shelf |> orm.where(orm.eq(books.title, "Emma")) |> orm.delete, 1)
		testing.equal((orm.count(shelf), orm.count(orm.from(wrote.all))), (3, 0))
		testing.equal(orm.delete(shelf), 3)
		testing.equal(orm.delete(shelf), 0)
	})
}

// The constraint that refused a statement. Another failure fails the test.
constraint_of : (sql.SqlError) <- (#Fail[String]) -> sql.Constraint =
	  (sql.#Violation(constraint, ..)) { constraint }
	& (other) { testing.fail("Expected '#Violation', but got " <> show(other) <> ".") }

a_constraint_refuses_a_row = () {
	library(() {
		testing.equal(constraint_of(testing.raises(() { orm.insert(books.all, book("Emma", 1)) })), "unique")
		testing.equal(constraint_of(testing.raises(() { orm.insert(wrote.all, (author = 99, book = 1)) })), "foreign key")
		testing.equal(constraint_of(testing.raises(() { orm.delete(orm.from(authors.all)) })), "foreign key")
	})
}

several_rows_are_added_together = () {
	library(() {
		added = arrays.of(book("Sanditon", 1817), book("Emma", 1))
		testing.equal(constraint_of(testing.raises(() { orm.insert_all(books.all, added) })), "unique")
		testing.equal(orm.count(shelf), 4)
		orm.insert_all(books.all, arrays.of())
		testing.equal(orm.count(shelf), 4)
	})
}

a_row_that_does_not_fit_is_a_mismatch = () {
	library(() {
		strict = @orm.table("book", (title = schemas.string, note = schemas.string))
		testing.equal(
			testing.raises(() { orm.all(orm.from(strict.all)) }),
			sql.#Mismatch(issues = arrays.of(schemas.#Issue(path = "$.note", message = "Expected a string, but found null."))),
		)
	})
}

// What a database from elsewhere holds is compared by what SQLite makes of it, and by what can be NULL.
a_table_is_checked_against_the_database = () {
	library(() {
		orm.check(books.all)
		orm.check(authors.all)
		orm.check(wrote.all)
	})
	sqlite.memory(() <- (db : sql.#Sql) {
		refusal = (columns : String) {
			db.script("drop table if exists person; create table person " <> columns)
			testing.raises(() { orm.check(people.all) })
		}
		db.script("create table person (id integer primary key, name varchar(80) not null, boss bigint, more any)")
		orm.check(people.all)
		testing.each(
			arrays.of(
				("(id integer primary key, name text, boss integer)", "'person.name' can be NULL in the database, but not in the program."),
				(
					"(id integer primary key, name text not null, boss integer not null)",
					"'person.boss' cannot be NULL in the database, but can in the program.",
				),
				("(id integer, name text not null, boss integer)", "'person.id' is not the primary key in the database."),
				(
					"(id integer primary key, name blob not null, boss integer)",
					"'person.name' holds BLOB in the database, and text in the program.",
				),
				("(id integer primary key, name text not null)", "'person.boss' is not in the database."),
			),
			((columns, message)) { testing.equal(refusal(columns), sql.#Rejected(message = "The column " <> message)) },
		)
		db.script("drop table person")
		testing.equal(
			testing.raises(() { orm.check(people.all) }),
			sql.#Rejected(message = "The column 'person.id' is not in the database."),
		)
	})
}

what_the_database_lacks_is_a_step = () {
	sqlite.memory(() <- (db : sql.#Sql) {
		step = orm.migration(authors.all, orm.unique(authors.name))
		testing.equal(step, orm.definition(authors.all, orm.unique(authors.name)))
		sql.migrate(("authors", step))
		testing.equal(orm.migration(authors.all), "")
		db.script("create table person (id integer primary key, full_name text not null, name blob)")
		testing.equal(
			orm.migration(people.all),
			strings.join(
				arrays.of(
					"-- 'person.name' holds BLOB in the database, and text in the program.",
					"alter table \"person\" add column \"boss\" integer;",
					"-- 'person.full_name' is only in the database.",
				),
				"\n",
			),
		)
	})
}

// An account as it was, and as the program has it now.
first_account = @orm.table("account", (owner = schemas.string), key = "id")

accounts = @orm.table(
	"account",
	(
		owner   = schemas.string,
		iban    = schemas.optional(schemas.string),
		balance = schemas.int,
		note    = schemas.default(schemas.string, "none"),
		boss    = schemas.optional(schemas.int),
	),
	key = "id",
)

// The step runs on a database with rows, so what would fail on them is a comment.
a_step_keeps_the_rows_and_adds_the_constraints = () {
	sqlite.memory(() <- (db : sql.#Sql) {
		orm.create(first_account.all)
		orm.insert_all(first_account.all, arrays.of((owner = "Ada"), (owner = "Grace")))
		migration = () {
			orm.migration(
				accounts.all,
				orm.unique(accounts.iban),
				orm.unique(accounts.note),
				orm.index(accounts.owner),
				orm.references(orm.some(accounts.boss), accounts.id),
			)
		}
		step = migration()
		testing.equal(
			step,
			strings.join(
				arrays.of(
					"alter table \"account\" add column \"iban\" text;",
					"-- 'account.balance' has no value for the rows that are there: give its schema a default, as 'schemas.default' does, or add it as optional and fill it in a step of your own.",
					"alter table \"account\" add column \"note\" text not null default ('none');",
					"alter table \"account\" add column \"boss\" integer references \"account\" (\"id\");",
					"create unique index \"account_iban\" on \"account\" (\"iban\");",
					"-- The rows that are there have the same value: give them their own, then run: create unique index \"account_note\" on \"account\" (\"note\");",
					"create index \"account_owner\" on \"account\" (\"owner\");",
				),
				"\n",
			),
		)
		sql.migrate(("accounts", step))
		testing.equal(
			migration(),
			strings.join(
				arrays.of(
					"-- 'account.balance' has no value for the rows that are there: give its schema a default, as 'schemas.default' does, or add it as optional and fill it in a step of your own.",
					"create unique index \"account_note\" on \"account\" (\"note\");",
				),
				"\n",
			),
		)
		db.script("update account set iban = 'DE1' where owner = 'Ada'")
		testing.equal(
			constraint_of(testing.raises(() { db.script("update account set iban = 'DE1' where owner = 'Grace'") })),
			"unique",
		)
		testing.equal(constraint_of(testing.raises(() { db.script("update account set boss = 99") })), "foreign key")
	})
}

events = @orm.table(
	"event",
	(at = time.schema, end = schemas.optional(time.schema), day = schemas.string |> schemas.format("date")),
	key = "id",
)

// As texts of ISO 8601, a half second after a whole one would be before it.
times_are_compared_as_times = () {
	sqlite.memory(() {
		orm.create(events.all)
		orm.check(events.all)
		at = (milliseconds : Int) { time.#Instant(milliseconds = milliseconds) }
		orm.insert_all(events.all, arrays.map(arrays.of(2000, 1500, 1000, 1), (milliseconds) {
			(at = at(milliseconds), end = #None(), day = "2026-12-24")
		}))
		later = orm.from(events.all)
			|> orm.where(orm.gt(events.at, at(1000)))
			|> orm.order_by(orm.asc(events.at))
			|> orm.select(orm.only(events.at))
		testing.equal(orm.all(later), arrays.of(at(1500), at(2000)))
		// An instant is a value of any statement.
		testing.equal(sql.first(time.schema, "select max(at) from event where at < ?", at(1500)), #Some(at(1000)))
		earliest = orm.from(events.all) |> orm.select(orm.only(orm.min(events.at)))
		testing.equal(orm.first(earliest), #Some(#Some(at(1))))
	})
}

names_are_quoted = () {
	sqlite.memory(() {
		orders = @orm.table("order", (group = schemas.string, select = schemas.int), key = "from")
		orm.create(orders.all, orm.index(orders.group))
		orm.check(orders.all)
		_ = orm.insert(orders.all, (group = "'; drop table \"order\"; --", select = 1))
		found = orm.from(orders.all)
			|> orm.where(orm.eq(orders.group, "'; drop table \"order\"; --"))
			|> orm.order_by(orm.asc(orders.select))
		testing.equal(orm.all(found), arrays.of((from = 1, group = "'; drop table \"order\"; --", select = 1)))
		testing.equal(orm.update(found, orm.set(orders.select, 2)), 1)
	})
}

a_mistake_in_a_program_is_a_panic = () {
	library(() {
		joined = shelf |> orm.join(wrote.all, orm.same(wrote.book, books.id))
		testing.equal(testing.panics(() { orm.delete(joined) }), "orm.delete: the query cannot have joins, groups, 'distinct', a lock, a limit, or an offset.")
		testing.equal(
			testing.panics(() { orm.update(orm.limit(shelf, 1), orm.set(books.year, 1)) }),
			"orm.update: the query cannot have joins, groups, 'distinct', a lock, a limit, or an offset.",
		)
		testing.equal(
			testing.panics(() { orm.definition(authors.all, orm.unique(books.title)) }),
			"orm.definition: the constraint on 'book.title' is not of the table 'author'.",
		)
		testing.equal(
			testing.panics(() { orm.migration(authors.all, orm.unique(books.title)) }),
			"orm.migration: the constraint on 'book.title' is not of the table 'author'.",
		)
		testing.equal(
			testing.panics(() { orm.define("number", "number", #None(), schemas.int, schemas.int) }),
			"orm.define: the rows of a table are records.",
		)
		// Only a schema that writes something else than its shape says gets this far.
		unwritten = schemas.#Schema(..authors.all.new, write = (_ : (name = String)) { 1 })
		broken = orm.define("author", "author", #None(), authors.all.row, unwritten)
		testing.equal(testing.panics(() { orm.insert(broken, (name = "Joyce")) }), "orm.insert: a new row is a record.")
	})
}

kept = @orm.table(
	"kept",
	(
		number = schemas.int,
		ratio  = schemas.float,
		flag   = schemas.bool,
		text   = schemas.string,
		data   = schemas.bytes,
		note   = schemas.optional(schemas.string),
		list   = schemas.array(schemas.optional(schemas.int)),
		any    = schemas.anything,
	),
	key = "id",
)

every_row_comes_back_as_it_was = () {
	sqlite.memory(() {
		orm.create(kept.all)
		testing.property(schemas.array(kept.all.new), (rows) {
			_ = orm.delete(orm.from(kept.all))
			orm.insert_all(kept.all, rows)
			found = orm.from(kept.all) |> orm.order_by(orm.asc(kept.id)) |> orm.all
			without_ids = arrays.map(found, (row) {
				(
					number = row.number,
					ratio  = row.ratio,
					flag   = row.flag,
					text   = row.text,
					data   = row.data,
					note   = row.note,
					list   = row.list,
					any    = row.any,
				)
			})
			testing.equal(without_ids, rows)
		})
	})
}

// One column of each kind of data.
kinds = @orm.table(
	"kind",
	(
		flag    = schemas.default(schemas.bool, #True()),
		picture = schemas.default(schemas.bytes, encoding.to_utf8("é")),
		word    = schemas.default(schemas.string, "it's"),
		count   = schemas.default(schemas.optional(schemas.int), #None()),
		ratio   = schemas.one_of(1.5, 2.5),
		level   = schemas.default(schemas.one_of(1, 2), 2),
		size    = schemas.float |> schemas.minimum(0.0) |> schemas.named("Size"),
		later   = schemas.lazy(() { schemas.int }),
		scan    = schemas.optional(schemas.bytes |> schemas.named("Data")),
	),
)

every_kind_of_data_has_a_column = () {
	sqlite.memory(() <- (db : sql.#Sql) {
		testing.equal(
			orm.definition(kinds.all),
			strings.join(
				arrays.of(
					"create table if not exists \"kind\" (\"flag\" integer not null default (true),",
					"\"picture\" blob not null default (x'c3a9'), \"word\" text not null default ('it''s'),",
					"\"count\" integer default (null), \"ratio\" real not null, \"level\" integer not null default (2),",
					"\"size\" real not null, \"later\" integer not null, \"scan\" blob)",
				),
				" ",
			),
		)
		orm.create(kinds.all)
		orm.check(kinds.all)
		// The database fills in what the statement leaves out.
		db.script("insert into kind (ratio, size, later) values (2.5, 3, 4)")
		row = (
			flag    = #True(),
			picture = encoding.to_utf8("é"),
			word    = "it's",
			count   = #None(),
			ratio   = 2.5,
			level   = 2,
			size    = 3.0,
			later   = 4,
			scan    = #None(),
		)
		testing.equal(orm.all(orm.from(kinds.all)), arrays.of(row))
		_ = orm.insert(kinds.all, row)
		testing.equal(orm.all(orm.from(kinds.all)), arrays.of(row, row))
	})
}

a_choice_of_any_kinds_comes_back = () {
	marks = @orm.table(
		"mark",
		(mixed = schemas.one_of("a", 1, 2.5), flag = schemas.one_of(#True(), #False()), name = schemas.one_of("1", "2")),
	)
	sqlite.memory(() {
		orm.create(marks.all)
		orm.check(marks.all)
		rows = arrays.of(
			(mixed = "a", flag = #True(), name = "1"),
			(mixed = 1, flag = #False(), name = "2"),
			(mixed = 2.5, flag = #True(), name = "2"),
		)
		orm.insert_all(marks.all, rows)
		testing.equal(orm.all(orm.from(marks.all)), rows)
		testing.equal(orm.count(orm.from(marks.all) |> orm.where(orm.eq(marks.flag, #True()))), 2)
	})
}

a_row_can_be_only_its_key = () {
	ticks = @orm.table("tick", (), key = "id")
	sqlite.memory(() {
		orm.create(ticks.all)
		testing.equal((orm.insert(ticks.all, ()), orm.insert(ticks.all, ())), (1, 2))
	})
}

the_database_computes = () {
	library(() {
		totals = @orm.fields((
			rows      = orm.count_all(),
			notes     = orm.count_of(books.note),
			states    = orm.count_of(books.state, is_distinct = #True()),
			years     = orm.sum(books.year),
			prices    = orm.sum_float(books.price),
			usual     = orm.average(books.year),
			oldest    = orm.min(books.year),
			last      = orm.max(books.title),
			last_note = orm.max(orm.otherwise(books.note, "")),
		))
		testing.equal(
			orm.all(shelf |> orm.select(totals)),
			arrays.of((
				rows      = 4,
				notes     = 1,
				states    = 1,
				years     = #Some(7468),
				prices    = #Some(10.0),
				usual     = #Some(1867.0),
				oldest    = #Some(1815),
				last      = #Some("Ulysses"),
				last_note = #Some("a novel"),
			)),
		)
		// There is nothing to add up in no rows.
		none = shelf
			|> orm.where(orm.eq(books.year, 1))
			|> orm.select(orm.pair(orm.only(orm.sum(books.year)), orm.only(orm.count_all())))
		testing.equal(orm.all(none), arrays.of((#None(), 0)))
		// What it computes can also be compared, and sorted by.
		length = orm.expression(schemas.int, "length(?)", books.title.sql)
		longest_first = shelf
			|> orm.where(orm.gt(length, 4))
			|> orm.order_by(orm.desc(length))
			|> orm.select(orm.pair(orm.only(books.title), orm.only(length)))
		testing.equal(orm.all(longest_first), arrays.of(("Persuasion", 10), ("Dubliners", 9), ("Ulysses", 7)))
		// A column of booleans is a condition.
		testing.equal(orm.count(shelf |> orm.where(books.read)), 1)
		testing.equal(orm.count(shelf |> orm.where(orm.negate(books.read))), 3)
		century = orm.expression(schemas.int, "? / ? + ?", books.year.sql, 100, 1)
		testing.equal(orm.count(shelf |> orm.where(orm.eq(century, 20))), 2)
	})
}

rows_are_grouped = () {
	library(() {
		_ = orm.insert(books.all, book("Howards End", 1910, read = #True()))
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
		// The number of groups, and not of rows.
		testing.equal(orm.count(by_state), 2)
		testing.equal(orm.count(by_state |> orm.group_by(books.year)), 5)
	})
}

equal_rows_are_taken_once = () {
	library(() {
		book_states = shelf |> orm.select(orm.only(books.state))
		testing.equal(orm.all(orm.distinct(book_states)), arrays.of("new"))
		testing.equal(orm.count(orm.distinct(book_states)), 1)
		testing.equal(orm.count(book_states), 4)
	})
}

a_query_is_a_part_of_another = () {
	library(() {
		with_author = orm.from(wrote.all) |> orm.select(orm.only(wrote.book))
		testing.equal(titles |> orm.where(orm.among(books.id, with_author)) |> orm.all, arrays.of("Emma"))
		testing.equal(titles |> orm.where(orm.negate(orm.among(books.id, with_author))) |> orm.count, 3)
		// The conditions of the inner query can use the columns of the outer one.
		by_someone = orm.exists(orm.from(wrote.all) |> orm.where(orm.same(wrote.book, books.id)))
		testing.equal(titles |> orm.where(by_someone) |> orm.all, arrays.of("Emma"))
		unwritten = titles
			|> orm.where(orm.eq(books.year, 1922))
			|> orm.where(orm.negate(by_someone))
		testing.equal(orm.all(unwritten), arrays.of("Ulysses"))
	})
}

a_subquery_is_a_table = () {
	library(() {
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
		testing.equal(orm.all(orm.from(busy.all)), arrays.of((author = 1, books = 2)))
		// It can be used twice, and another subquery can be made of it.
		other = busy.aliased("other")
		testing.equal(orm.from(busy.all) |> orm.join(other.all, orm.same(busy.author, other.author)) |> orm.count, 1)
		most = @orm.subquery("most", orm.from(busy.all), (books = orm.otherwise(orm.max(busy.books), 0)))
		busiest = orm.from(busy.all)
			|> orm.join(most.all, orm.same(busy.books, most.books))
			|> orm.select(orm.only(busy.author))
		testing.equal(orm.all(busiest), arrays.of(1))
		// The rows to change can be chosen by it.
		wanted = orm.from(busy.all) |> orm.select(orm.only(busy.author))
		renamed = orm.from(authors.all) |> orm.where(orm.among(authors.id, wanted))
		testing.equal(orm.update(renamed, orm.set(authors.name, "Jane Austen")), 1)
	})
}

queries_are_combined = () {
	library(() {
		old = shelf |> orm.where(orm.lt(books.year, 1900)) |> orm.select(orm.only(books.title))
		ending_in_s = shelf |> orm.where(orm.like(books.title, "%s")) |> orm.select(orm.only(books.title))
		titles_of = (query : orm.#Query[String]) { query |> orm.order_by(orm.asc(books.title)) |> orm.all }
		testing.equal(titles_of(orm.union(old, ending_in_s)), arrays.of("Dubliners", "Emma", "Persuasion", "Ulysses"))
		testing.equal(orm.count(orm.union_all(old, old)), 4)
		testing.equal(titles_of(orm.intersect(shelf |> orm.select(orm.only(books.title)), ending_in_s)), arrays.of("Dubliners", "Ulysses"))
		have_been_read = shelf |> orm.where(books.read) |> orm.select(orm.only(books.title))
		testing.equal(titles_of(orm.except(old, have_been_read)), arrays.of("Persuasion"))
		// A part can have a limit of its own, and so can the whole.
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

rows_come_one_after_the_other = () {
	library(() {
		(_, found) = states.run("", () <- (seen : states.#State[String]) {
			titles |> orm.each((title) { seen.put(seen.get() <> title <> ".") })
		})
		testing.equal(found, "Dubliners.Emma.Persuasion.Ulysses.")
	})
}

rows_have_rows_that_belong_to_them = () {
	library(() {
		_ = orm.insert(authors.all, (name = "Joyce"))
		_ = orm.insert(authors.all, (name = "Nobody"))
		orm.insert_all(wrote.all, arrays.of((author = 2, book = 2), (author = 2, book = 4)))
		written = shelf
			|> orm.join(wrote.all, orm.same(wrote.book, books.id))
			|> orm.order_by(orm.asc(books.title))
			|> orm.select(orm.only(books.title))
		found = orm.with_many(orm.all(orm.from(authors.all)), (author) { author.id }, written, wrote.author)
		testing.equal(
			arrays.map(found, ((author, own)) { (author.name, own) }),
			arrays.of(("Austen", arrays.of("Emma")), ("Joyce", arrays.of("Dubliners", "Ulysses")), ("Nobody", arrays.of())),
		)
		none = orm.from(authors.all) |> orm.where(orm.eq(authors.id, 99)) |> orm.all
		testing.equal(arrays.length(orm.with_many(none, (author) { author.id }, written, wrote.author)), 0)
	})
}

stock = @orm.table("stock", (isbn = schemas.string, copies = schemas.int, place = schemas.optional(schemas.string)))

one_per_isbn = orm.unique(stock.isbn)

a_row_is_there_or_added = () {
	sqlite.memory(() {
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

changes_return_their_rows = () {
	library(() {
		added = orm.insert_returning(authors.all, (name = "Joyce"))
		testing.equal(added, (id = 2, name = "Joyce"))
		joyce = orm.from(authors.all) |> orm.where(orm.eq(authors.name, "Joyce"))
		testing.equal(orm.update_returning(joyce, orm.set(authors.name, "James Joyce")), arrays.of((id = 2, name = "James Joyce")))
		testing.equal(orm.update_returning(joyce, orm.set(authors.name, "Nobody")), arrays.of())
		removed = orm.from(authors.all) |> orm.where(orm.eq(authors.id, 2)) |> orm.select(orm.only(authors.name))
		testing.equal(orm.delete_returning(removed), arrays.of("James Joyce"))
		testing.equal(orm.count(orm.from(authors.all)), 1)
	})
}

a_column_is_changed_by_what_it_has = () {
	library(() {
		later = orm.set_to(books.year, orm.expression(schemas.int, "? + ?", books.year.sql, 100))
		old = shelf |> orm.where(orm.lt(books.year, 1900))
		testing.equal(orm.update(old, later, orm.set(books.read, #False())), 2)
		years = shelf
			|> orm.order_by(orm.asc(books.id))
			|> orm.select(orm.pair(orm.only(books.year), orm.only(books.read)))
		testing.equal(orm.all(years), arrays.of((1915, #False()), (1922, #False()), (1917, #False()), (1914, #False())))
	})
}

seats = @orm.table("seat", (row = schemas.string, number = schemas.int, guest = schemas.string))

several_columns_are_a_key = () {
	sqlite.memory(() {
		seat = orm.primary(seats.row) |> orm.together(seats.number)
		orm.create(seats.all, seat, orm.index(seats.guest) |> orm.together(seats.row))
		orm.insert_all(seats.all, arrays.of(
			(row = "A", number = 1, guest = "Ada"),
			(row = "A", number = 2, guest = "Alan"),
			(row = "B", number = 1, guest = "Grace"),
		))
		taken = (row = "A", number = 2, guest = "Edsger")
		testing.equal(constraint_of(testing.raises(() { orm.insert(seats.all, taken) })), "unique")
		orm.upsert(seats.all, taken, seat)
		second = orm.from(seats.all)
			|> orm.where(orm.eq(seats.number, 2))
			|> orm.select(orm.only(seats.guest))
		testing.equal(orm.all(second), arrays.of("Edsger"))
	})
}

many_rows_are_added = () {
	sqlite.memory(() {
		orm.create(seats.all, orm.primary(seats.row) |> orm.together(seats.number))
		rows = arrays.init(2500, (index) { (row = "A", number = index, guest = "g" <> show(index)) })
		orm.insert_all(seats.all, rows)
		testing.equal(orm.from(seats.all) |> orm.order_by(orm.asc(seats.number)) |> orm.all, rows)
		// All of them, or none.
		_ = orm.delete(orm.from(seats.all) |> orm.where(orm.lt(seats.number, 2400)))
		testing.equal(constraint_of(testing.raises(() { orm.insert_all(seats.all, rows) })), "unique")
		testing.equal(orm.count(orm.from(seats.all)), 100)
	})
}

// SQLite does not need them.
locks_are_a_part_of_the_statement = () {
	one_id = orm.from(authors.all) |> orm.select(orm.only(authors.id)) |> orm.limit(1)
	testing.equal(
		arrays.of(
			orm.statement(orm.locked(one_id)).text,
			orm.statement(orm.locked(one_id, others = "skip")).text,
			orm.statement(orm.locked(one_id, strength = "share", others = "fail")).text,
		),
		arrays.map(
			arrays.of("update", "update skip locked", "share nowait"),
			(lock) { "select \"author\".\"id\" from \"author\" limit 1 for " <> lock },
		),
	)
	library(() {
		testing.equal(orm.all(orm.locked(one_id)), arrays.of(1))
		testing.equal(orm.count(orm.locked(one_id)), 1)
	})
}

mistakes_in_a_query_are_panics = () {
	one = shelf |> orm.select(orm.only(books.title))
	both = orm.union(one, one)
	testing.equal(testing.panics(() { both |> orm.where(books.read) }), "orm.where: the query combines others. Use it through '@orm.subquery'.")
	testing.equal(
		testing.panics(() { both |> orm.left_join(wrote.all, orm.same(wrote.book, books.id)) }),
		"orm.left_join: the query combines others. Use it through '@orm.subquery'.",
	)
	testing.equal(
		testing.panics(() { orm.statement(both |> orm.order_by(orm.asc(books.year))) }),
		"orm.order_by: a combination of queries is sorted by what they select, and not by '\"book\".\"year\"'.",
	)
	testing.equal(
		testing.panics(() { orm.expression(schemas.int, "? + ?", 1) }),
		"orm.expression: the count of '?' in the text is 2, but the value count is 1.",
	)
	testing.equal(
		testing.panics(() { orm.unique(books.title) |> orm.together(authors.name) }),
		"orm.together: 'author.name' cannot be a part of this constraint.",
	)
	first = @orm.subquery("some", one, (title = books.title))
	second = @orm.subquery("some", one, (title = orm.otherwise(books.note, "")))
	testing.equal(
		testing.panics(() { orm.from(first.all) |> orm.join(second.all, orm.same(first.title, second.title)) }),
		"orm.join: two subqueries are named 'some'.",
	)
}
