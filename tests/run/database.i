// SPDX-License-Identifier: GPL-3.0-or-later

// The database, in memory: statements and their values, rows read with schemas, transactions, migrations, and the
// tables, columns, and queries of 'std/orm'.

(
	(#Sql, SqlError) = std/sql,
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

new_book = (title : String, year : Int, read : Bool = #False(), note : Option[String] = #None()) {
	cover = @if(read, #Some(bytes.of_array(arrays.of(1, 2, 3))), #None())
	(title = title, year = year, read = read, note = note, tags = arrays.of("novel"), cover = cover, price = 2.5, state = "new")
}

// Prints what failed, without the text of SQLite, which differs between versions.
refused = [A, N](action : () <- (..N, #Fail[SqlError]) -> A) -> () {
	catch(action)
	|> (#Ok(_)) { print("done") }
	 & (#Error(failure)) {
		failure
		|> (_ : sql.#Violation) { print("violation") }
		 & (_ : sql.#Rejected) { print("rejected") }
		 & (_ : sql.#Busy) { print("busy") }
		 & (wrong : sql.#Mismatch) { print("mismatch: " <> schema.report(wrong.issues)) }
	 }
}

statements = () <- (db : #Sql, fail : #Fail[SqlError]) {
	sql.script("create table point (x integer not null, y real, label text unique, data blob); create index point_x on point (x)")
	added = sql.execute("insert into point values (?, ?, ?, ?)", 1, 2.5, "it's", bytes.empty())
	print(show(added))
	_ = sql.execute("insert into point values (?, ?, ?, ?)", 9007199254740993, json.#Null(), "", bytes.of_array(arrays.of(0, 255)))
	arrays.each(sql.rows("select * from point order by x"), (row) { print(show(row)) })
	print(show(maps.get(arrays.at(sql.query("select x as first, label from point where x = ?", 1), 0), "first")))
	print(show(sql.all(@schema.of((schema.int, schema.string)), "select x, label from point order by x")))
	print(show(sql.first(schema.int, "select count(*) from point")))
	print(show(sql.first(schema.string, "select label from point where x > ?", 100000000000000000)))
	print(show(sql.execute("update point set y = y * 2").changed))
	refused(() { sql.execute("insert into point (x, label) values (1, 'it''s')") })
	refused(() { sql.rows("select * from nowhere") })
	refused(() { sql.rows("select 1; select 2") })
	refused(() { sql.rows("select ?") })
	refused(() { sql.rows("   -- nothing") })
	refused(() { sql.all(schema.string, "select x from point") })
}

transactions = () <- (db : #Sql, fail : #Fail[SqlError]) {
	count = () <- (fail : #Fail[SqlError]) -> Option[Int] { sql.first(schema.int, "select count(*) from point") }
	undone = catch(() {
		sql.transaction(() {
			_ = sql.execute("delete from point")
			raise("changed my mind")
		})
	})
	print(show(undone) <> " " <> show(count()))
	sql.transaction(() {
		_ = sql.execute("delete from point where x = ?", 1)
		inner = catch(() {
			sql.transaction(() {
				_ = sql.execute("delete from point")
				raise("not that")
			})
		})
		print(show(inner) <> " " <> show(count()))
	})
	print(show(count()))
	print(show(sql.transaction(() { "result" })))
}

migrations = () <- (db : #Sql, fail : #Fail[SqlError]) {
	first_steps = arrays.of("create table entry (id integer primary key, body text not null)")
	sql.migrate(first_steps)
	sql.migrate(first_steps)
	_ = sql.execute("insert into entry (body) values ('kept')")
	sql.migrate(arrays.append(first_steps, arrays.of("alter table entry add column stars integer not null default 0")))
	print(show(sql.rows("select body, stars from entry")))
	refused(() { sql.migrate(first_steps) })
	// A step that fails changes nothing.
	refused(() { sql.migrate(arrays.of("", "", "create table kept (x)", "not sql")) })
	refused(() { sql.rows("select * from kept") })
}

tables = () <- (db : #Sql, fail : #Fail[SqlError]) {
	print(orm.definition(books.all, orm.unique(books.title), orm.index(books.year)))
	print(orm.definition(wrote.all, orm.references(wrote.author, authors.id), orm.references(wrote.book, books.id, "cascade")))
	orm.create(books.all, orm.unique(books.title), orm.index(books.year))
	orm.create(authors.all)
	orm.create(wrote.all, orm.references(wrote.author, authors.id), orm.references(wrote.book, books.id, "cascade"))
	orm.check(books.all)

	emma = orm.insert(books.all, new_book("Emma", 1815, read = #True(), note = #Some("a novel")))
	ulysses = orm.insert(books.all, new_book("Ulysses", 1922))
	orm.insert_all(books.all, arrays.of(new_book("Persuasion", 1817), new_book("Dubliners", 1914)))
	austen = orm.insert(authors.all, (name = "Austen"))
	orm.insert(wrote.all, (author = austen, book = emma)) |> (_ : Int) { () }

	shelf = orm.from(books.all)
	titles = shelf |> orm.order_by(orm.asc(books.title)) |> orm.select(orm.only(books.title))
	print(show(shelf |> orm.where(orm.eq(books.id, emma)) |> orm.first))
	print(show(titles |> orm.all))
	print(show(titles |> orm.limit(2) |> orm.offset(1) |> orm.all))
	print(show(titles |> orm.offset(3) |> orm.all))
	print(show(titles |> orm.where(orm.lt(books.year, 1900)) |> orm.where(orm.ne(books.title, "Emma")) |> orm.all))
	print(show(titles |> orm.where(orm.among(books.year, arrays.of(1914, 1922))) |> orm.all))
	print(show(titles |> orm.where(orm.among(books.year, arrays.of())) |> orm.all))
	print(show(titles |> orm.where(orm.any_of(orm.like(books.title, "u%"), orm.all_of(orm.ge(books.year, 1815), orm.le(books.year, 1817)))) |> orm.all))
	print(show(titles |> orm.where(orm.negate(orm.gt(books.year, 1815))) |> orm.all))
	print(show(titles |> orm.where(orm.condition("length(\"book\".\"title\") > ?", 7)) |> orm.all))
	print(show(shelf |> orm.where(orm.eq(books.note, #None())) |> orm.count))
	print(show(shelf |> orm.where(orm.ne(books.note, #None())) |> orm.count))
	print(show(shelf |> orm.order_by(orm.desc(books.year)) |> orm.select(orm.pair(orm.only(books.title), orm.only(books.year))) |> orm.first))

	credits = shelf
		|> orm.left_join(wrote.all, orm.same(wrote.book, books.id))
		|> orm.order_by(orm.asc(books.id))
		|> orm.limit(2)
		|> orm.select(orm.pair(orm.only(books.title), orm.optional(orm.only(wrote.author))))
		|> orm.all
	print(show(credits))
	written = shelf
		|> orm.join(wrote.all, orm.same(wrote.book, books.id))
		|> orm.join(authors.all, orm.same(wrote.author, authors.id))
		|> orm.all
	print(show(arrays.map(written, (row) -> (String, String) { (row.0.0.title, row.1.name) })))

	print(show(shelf |> orm.where(orm.eq(books.id, ulysses)) |> orm.update(orm.set(books.read, #True()), orm.set(books.note, #Some("long")))))
	print(show(shelf |> orm.where(orm.eq(books.id, ulysses)) |> orm.select(orm.pair(orm.only(books.read), orm.only(books.note))) |> orm.first))
	refused(() { orm.insert(books.all, new_book("Emma", 1)) })
	refused(() { orm.insert_all(books.all, arrays.of(new_book("Sanditon", 1817), new_book("Emma", 1))) })
	refused(() { orm.insert(wrote.all, (author = 99, book = emma)) })
	print(show(shelf |> orm.where(orm.eq(books.id, emma)) |> orm.delete))
	print(show((orm.count(shelf), orm.count(orm.from(wrote.all)))))

	// What the database holds is checked against what the program expects.
	refused(() { orm.check(@orm.table("book", (title = schema.string, pages = schema.int)).all) })
	refused(() { orm.check(@orm.table("book", (title = schema.int)).all) })
	refused(() { orm.check(@orm.table("shelf", (name = schema.string)).all) })
	refused(() { orm.from(@orm.table("book", (title = schema.string, note = schema.string)).all) |> orm.all })
}

// A table that is joined with itself has a second name.
hierarchy = () <- (db : #Sql, fail : #Fail[SqlError]) {
	orm.create(people.all)
	ada = orm.insert(people.all, (name = "Ada", boss = #None()))
	orm.insert_all(people.all, arrays.of((name = "Grace", boss = #Some(ada)), (name = "Alan", boss = #Some(ada))))
	bosses = people.aliased("boss")
	pairs = orm.from(people.all)
		|> orm.left_join(bosses.all, orm.condition("\"person\".\"boss\" = \"boss\".\"id\""))
		|> orm.order_by(orm.asc(people.name))
		|> orm.select(orm.pair(orm.only(people.name), orm.optional(orm.only(bosses.name))))
		|> orm.all
	print(show(pairs))
	managed = orm.from(people.all)
		|> orm.join(bosses.all, orm.condition("\"person\".\"boss\" = \"boss\".\"id\""))
		|> orm.where(orm.eq(bosses.name, "Ada"))
	print(show(orm.count(managed)))
	print(show(orm.from(people.all) |> orm.limit(0) |> orm.first))
	// Changes reach the table under either name.
	print(show(orm.from(bosses.all) |> orm.where(orm.eq(bosses.name, "Alan")) |> orm.update(orm.set(bosses.boss, #None()))))
	print(show(orm.from(bosses.all) |> orm.where(orm.eq(bosses.boss, #None())) |> orm.delete))
	print(show(orm.count(orm.from(people.all))))
}

// What a database from elsewhere holds is compared by what SQLite makes of it, and by what can be NULL.
foreign_tables = () <- (db : #Sql, fail : #Fail[SqlError]) {
	sql.script("create table person (id integer primary key, name varchar(80) not null, boss bigint); create table wrote (author boolean not null, book int not null)")
	orm.check(people.all)
	orm.check(wrote.all)
	differs = (table : String) <- (db : #Sql, fail : #Fail[SqlError]) {
		sql.script("drop table person; create table person " <> table)
		catch(() { orm.check(people.all) })
		|> (#Ok(_)) { print("same") }
		 & (#Error(failure)) { failure |> (refused : sql.#Rejected) { print(refused.message) } & (_) { print("other") } }
	}
	differs("(id integer primary key, name text, boss integer)")
	differs("(id integer primary key, name text not null, boss integer not null)")
	differs("(id integer, name text not null, boss integer)")
	differs("(id integer primary key, name blob not null, boss integer)")
	differs("(id integer primary key, name text not null)")
}

main = () {
	outcome = catch(() {
		print("-- statements")
		sql.memory(() {
			statements()
			print("-- transactions")
			transactions()
		})
		print("-- migrations")
		sql.memory(migrations)
		print("-- tables")
		sql.memory(tables)
		print("-- one table twice")
		sql.memory(hierarchy)
		print("-- tables from elsewhere")
		sql.memory(foreign_tables)
	})
	print(show(outcome |> (#Ok(_)) { "ok" } & (#Error(_)) { "failed" }))
}
