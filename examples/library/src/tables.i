// SPDX-License-Identifier: GPL-3.0-or-later

// The tables, and the history of the database that leads to them. The definitions give the queries their types; the
// history is the SQL that has changed the database, and it is checked against the definitions when the program starts.

(
	books,
	members,
	loans,
	prepare,
)

// books is the table of the books.
books = @orm.table("book", (title = schemas.string, author = schemas.string), key = "id")

// members is the table of the members.
members = @orm.table("member", (name = schemas.string), key = "id")

// loans is the table of the loans. 'due' is a time in milliseconds.
loans = @orm.table(
	"loan",
	(book = schemas.int, member = schemas.int, due = schemas.int, returned = schemas.bool),
	key = "id",
)

// Each step has a name. A step that has run is never edited: a change to a table is a new step.
initial_tables = (
	"the tables",
	join_lines(
		"create table book (id integer primary key, title text not null, author text not null);",
		"create table member (id integer primary key, name text not null);",
		"create table loan (",
		"    id integer primary key,",
		"    book integer not null references book (id),",
		"    member integer not null references member (id),",
		"    due integer not null,",
		"    returned integer not null",
		");",
	),
)

// The database itself keeps a book from being lent twice, whatever the program does.
one_open_loan = ("one open loan", "create unique index one_open_loan on loan (book) where returned = 0")

join_lines = (..lines : String) -> String { strings.join(arrays.of(..lines), "\n") }

// prepare brings the database up to date, and stops the program if the database is not what the definitions of this
// module describe.
prepare = () -> () {
	sql.migrate(initial_tables, one_open_loan)
	orm.check(books.all)
	orm.check(members.all)
	orm.check(loans.all)
}
