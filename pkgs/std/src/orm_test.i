// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/arrays,
	std/bytes,
	std/encoding,
	(#None, #Some, Option) = std/options,
	std/orm,
	std/schema,
	std/sql,
	std/strings,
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
	names_are_quoted,
	a_mistake_in_a_program_is_a_panic,
	every_row_comes_back_as_it_was,
	every_kind_of_data_has_a_column,
	a_choice_of_any_kinds_comes_back,
	a_row_can_be_only_its_key,
)

books = @orm.table(
	"book",
	(
		title = schema.string,
		year  = schema.int,
		read  = schema.bool,
		note  = schema.optional(schema.string),
		tags  = schema.array(schema.string),
		cover = schema.optional(schema.bytes),
		price = schema.default(schema.float, 1.5),
		state = schema.one_of("new", "used"),
	),
	key = "id",
)

authors = @orm.table("author", (name = schema.string), key = "id")

wrote = @orm.table("wrote", (author = schema.int, book = schema.int))

people = @orm.table("person", (name = schema.string, boss = schema.optional(schema.int)), key = "id")

new_book = (title : String, year : Int, read : Bool = #False(), note : Option[String] = #None(), cover : Option[bytes.Bytes] = #None()) {
	(title = title, year = year, read = read, note = note, tags = arrays.of("novel"), cover = cover, price = 2.5, state = "new")
}

// A database with four books, of which the first has the author Austen.
library = [A, N](body : () <- (..N, sql.#Sql) -> A) -> A {
	sql.memory(() {
		orm.create(books.all, orm.unique(books.title), orm.index(books.year))
		orm.create(authors.all)
		orm.create(wrote.all, orm.references(wrote.author, authors.id), orm.references(wrote.book, books.id, "cascade"))
		orm.insert_all(books.all, arrays.of(
			new_book("Emma", 1815, read = #True(), note = #Some("a novel")),
			new_book("Ulysses", 1922),
			new_book("Persuasion", 1817),
			new_book("Dubliners", 1914),
		))
		_ = orm.insert(authors.all, (name = "Austen"))
		_ = orm.insert(wrote.all, (author = 1, book = 1))
		body()
	})
}

shelf = orm.from(books.all)

titles = shelf |> orm.order_by(orm.asc(books.title)) |> orm.select(orm.only(books.title))

a_definition_is_sql = () {
	testing.equal(
		orm.definition(books.all, orm.unique(books.title), orm.index(books.year)),
		strings.join(
			arrays.of(
				"create table if not exists \"book\" (\"id\" integer primary key, \"title\" text not null unique,",
				"\"year\" integer not null, \"read\" integer not null, \"note\" text, \"tags\" text not null, \"cover\" blob,",
				"\"price\" real not null default 1.5, \"state\" text not null);",
				"create index if not exists \"book_year\" on \"book\" (\"year\")",
			),
			" ",
		),
	)
	testing.equal(
		orm.definition(wrote.all, orm.references(wrote.author, authors.id), orm.references(wrote.book, books.id, "cascade")),
		strings.join(
			arrays.of(
				"create table if not exists \"wrote\" (\"author\" integer not null references \"author\" (\"id\"),",
				"\"book\" integer not null references \"book\" (\"id\") on delete cascade)",
			),
			" ",
		),
	)
}

a_row_comes_back_as_it_was = () {
	library(() {
		cover = bytes.of_array(arrays.of(0, 1, 255))
		id = orm.insert(books.all, new_book("Sanditon", 1817, note = #Some("it's \"unfinished\""), cover = #Some(cover)))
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
				(orm.condition("length(\"book\".\"title\") > ?", 7), "Dubliners Persuasion"),
			),
			((condition, expected)) { testing.equal(strings.join(titles |> orm.where(condition) |> orm.all, " "), expected) },
		)
		// Each condition is one more that has to hold.
		both = titles |> orm.where(orm.any_of(orm.eq(books.year, 1815), orm.eq(books.year, 1922))) |> orm.where(orm.gt(books.year, 1900))
		testing.equal(orm.all(both), arrays.of("Ulysses"))
	})
}

rows_have_an_order_and_a_window = () {
	library(() {
		testing.equal(titles |> orm.limit(2) |> orm.offset(1) |> orm.all, arrays.of("Emma", "Persuasion"))
		testing.equal(titles |> orm.offset(3) |> orm.all, arrays.of("Ulysses"))
		testing.equal((titles |> orm.limit(0) |> orm.all, titles |> orm.limit(0) |> orm.first), (arrays.of(), #None()))
		testing.equal((orm.first(titles), titles |> orm.offset(1) |> orm.first), (#Some("Dubliners"), #Some("Emma")))
		testing.equal((orm.count(titles), titles |> orm.limit(3) |> orm.count), (4, 3))
		_ = orm.insert(books.all, new_book("Adam", 1922))
		sorted = shelf |> orm.order_by(orm.desc(books.year)) |> orm.order_by(orm.asc(books.title)) |> orm.select(orm.only(books.title))
		testing.equal(orm.all(sorted), arrays.of("Adam", "Ulysses", "Dubliners", "Persuasion", "Emma"))
	})
}

a_selection_takes_columns = () {
	library(() {
		some = orm.pair(orm.only(books.title), orm.pair(orm.only(books.read), orm.only(books.note)))
		found = shelf |> orm.where(orm.le(books.year, 1817)) |> orm.order_by(orm.asc(books.year)) |> orm.select(some) |> orm.all
		testing.equal(found, arrays.of(("Emma", (#True(), #Some("a novel"))), ("Persuasion", (#False(), #None()))))
	})
}

tables_are_joined = () {
	library(() {
		written = shelf
			|> orm.join(wrote.all, orm.same(wrote.book, books.id))
			|> orm.join(authors.all, orm.same(wrote.author, authors.id))
		testing.equal(arrays.map(orm.all(written), (row) -> (String, String) { (row.0.0.title, row.1.name) }), arrays.of(("Emma", "Austen")))
		credits = shelf
			|> orm.left_join(wrote.all, orm.same(wrote.book, books.id))
			|> orm.order_by(orm.asc(books.id))
			|> orm.limit(2)
		testing.equal(
			arrays.map(orm.all(credits), (row) { (row.0.title, row.1) }),
			arrays.of(("Emma", #Some((author = 1, book = 1))), ("Ulysses", #None())),
		)
		some = orm.pair(orm.only(books.title), orm.optional(orm.only(wrote.author)))
		testing.equal(credits |> orm.select(some) |> orm.all, arrays.of(("Emma", #Some(1)), ("Ulysses", #None())))
	})
}

a_table_is_joined_with_itself = () {
	sql.memory(() {
		orm.create(people.all)
		ada = orm.insert(people.all, (name = "Ada", boss = #None()))
		orm.insert_all(people.all, arrays.of((name = "Grace", boss = #Some(ada)), (name = "Alan", boss = #Some(ada))))
		bosses = people.aliased("boss")
		on = orm.condition("\"person\".\"boss\" = \"boss\".\"id\"")
		pairs = orm.from(people.all)
			|> orm.left_join(bosses.all, on)
			|> orm.order_by(orm.asc(people.name))
			|> orm.select(orm.pair(orm.only(people.name), orm.optional(orm.only(bosses.name))))
		testing.equal(orm.all(pairs), arrays.of(("Ada", #None()), ("Alan", #Some("Ada")), ("Grace", #Some("Ada"))))
		testing.equal(orm.from(people.all) |> orm.join(bosses.all, on) |> orm.where(orm.eq(bosses.name, "Ada")) |> orm.count, 2)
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
		some = orm.select(ulysses, orm.pair(orm.only(books.read), orm.only(books.note)))
		testing.equal(orm.first(some), #Some((#True(), #Some("long"))))
		testing.equal((orm.update(ulysses), orm.update(shelf, orm.set(books.state, "used"))), (0, 4))
		// What refers to the row goes with it.
		testing.equal(shelf |> orm.where(orm.eq(books.title, "Emma")) |> orm.delete, 1)
		testing.equal((orm.count(shelf), orm.count(orm.from(wrote.all))), (3, 0))
		testing.equal((orm.delete(shelf), orm.delete(shelf)), (3, 0))
	})
}

refused = (failure : sql.SqlError) -> Bool { failure |> (_ : sql.#Violation) { #True() } & (_) { #False() } }

a_constraint_refuses_a_row = () {
	library(() {
		testing.check(refused(testing.raises(() { orm.insert(books.all, new_book("Emma", 1)) })), "The title is unique.")
		testing.check(refused(testing.raises(() { orm.insert(wrote.all, (author = 99, book = 1)) })), "There is no such author.")
		testing.check(refused(testing.raises(() { orm.delete(orm.from(authors.all)) })), "A book refers to the author.")
	})
}

several_rows_are_added_together = () {
	library(() {
		added = arrays.of(new_book("Sanditon", 1817), new_book("Emma", 1))
		testing.check(refused(testing.raises(() { orm.insert_all(books.all, added) })), "The title is unique.")
		testing.equal(orm.count(shelf), 4)
		orm.insert_all(books.all, arrays.of())
		testing.equal(orm.count(shelf), 4)
	})
}

a_row_that_does_not_fit_is_a_mismatch = () {
	library(() {
		strict = @orm.table("book", (title = schema.string, note = schema.string))
		wrong = testing.raises(() { orm.from(strict.all) |> orm.all })
		testing.equal(
			wrong |> (sql.#Mismatch(issues)) { schema.report(issues) } & (_) { "" },
			"$.note: Expected a string, but found null.",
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
	sql.memory(() <- (db : sql.#Sql) {
		differs = (columns : String) {
			db.script("drop table if exists person; create table person " <> columns)
			testing.raises(() { orm.check(people.all) }) |> (sql.#Rejected(message)) { message } & (_) { "" }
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
					"'person.name' holds blob in the database, and text in the program.",
				),
				("(id integer primary key, name text not null)", "'person.boss' is not in the database."),
			),
			((columns, message)) { testing.equal(differs(columns), "The column " <> message) },
		)
		db.script("drop table person")
		testing.equal(
			testing.raises(() { orm.check(people.all) }),
			sql.#Rejected(message = "The column 'person.id' is not in the database."),
		)
	})
}

names_are_quoted = () {
	sql.memory(() {
		orders = @orm.table("order", (group = schema.string, select = schema.int), key = "from")
		orm.create(orders.all, orm.index(orders.group))
		orm.check(orders.all)
		_ = orm.insert(orders.all, (group = "'; drop table \"order\"; --", select = 1))
		found = orm.from(orders.all) |> orm.where(orm.eq(orders.group, "'; drop table \"order\"; --")) |> orm.order_by(orm.asc(orders.select))
		testing.equal(orm.all(found), arrays.of((from = 1, group = "'; drop table \"order\"; --", select = 1)))
		testing.equal(orm.update(found, orm.set(orders.select, 2)), 1)
	})
}

a_mistake_in_a_program_is_a_panic = () {
	library(() {
		joined = shelf |> orm.join(wrote.all, orm.same(wrote.book, books.id))
		testing.equal(testing.panics(() { orm.delete(joined) }), "orm.delete: the query cannot have joins, a limit, or an offset.")
		testing.equal(
			testing.panics(() { orm.update(orm.limit(shelf, 1), orm.set(books.year, 1)) }),
			"orm.update: the query cannot have joins, a limit, or an offset.",
		)
		testing.equal(
			testing.panics(() { orm.definition(authors.all, orm.unique(books.title)) }),
			"orm: the constraint on 'book.title' is not of the table 'author'.",
		)
	})
}

kept = @orm.table(
	"kept",
	(
		number = schema.int,
		ratio  = schema.float,
		flag   = schema.bool,
		text   = schema.string,
		data   = schema.bytes,
		note   = schema.optional(schema.string),
		list   = schema.array(schema.optional(schema.int)),
		any    = schema.anything,
	),
	key = "id",
)

every_row_comes_back_as_it_was = () {
	sql.memory(() {
		orm.create(kept.all)
		testing.property(schema.array(kept.all.new), (rows) {
			_ = orm.delete(orm.from(kept.all))
			orm.insert_all(kept.all, rows)
			found = orm.from(kept.all) |> orm.order_by(orm.asc(kept.id)) |> orm.all
			testing.equal(arrays.map(found, (row) { (row.number, row.ratio, row.flag, row.text) }), arrays.map(rows, (row) { (row.number, row.ratio, row.flag, row.text) }))
			testing.equal(arrays.map(found, (row) { (row.data, row.note, row.list, row.any) }), arrays.map(rows, (row) { (row.data, row.note, row.list, row.any) }))
		})
	})
}

// One column of each kind of data.
kinds = @orm.table(
	"kind",
	(
		flag    = schema.default(schema.bool, #True()),
		picture = schema.default(schema.bytes, encoding.to_utf8("é")),
		word    = schema.default(schema.string, "it's"),
		count   = schema.default(schema.optional(schema.int), #None()),
		ratio   = schema.one_of(1.5, 2.5),
		level   = schema.default(schema.one_of(1, 2), 2),
		size    = schema.named("Size", schema.float |> schema.minimum(0.0)),
		later   = schema.lazy(() { schema.int }),
		scan    = schema.optional(schema.named("Data", schema.bytes)),
	),
)

every_kind_of_data_has_a_column = () {
	testing.equal(
		orm.definition(kinds.all),
		strings.join(
			arrays.of(
				"create table if not exists \"kind\" (\"flag\" integer not null default 1,",
				"\"picture\" blob not null default x'c3a9', \"word\" text not null default 'it''s',",
				"\"count\" integer default null, \"ratio\" real not null, \"level\" integer not null default 2,",
				"\"size\" real not null, \"later\" integer not null, \"scan\" blob)",
			),
			" ",
		),
	)
	sql.memory(() <- (db : sql.#Sql) {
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
		(mixed = schema.one_of("a", 1, 2.5), flag = schema.one_of(#True(), #False()), name = schema.one_of("1", "2")),
	)
	sql.memory(() {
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
	sql.memory(() {
		orm.create(ticks.all)
		testing.equal((orm.insert(ticks.all, ()), orm.insert(ticks.all, ())), (1, 2))
	})
}
