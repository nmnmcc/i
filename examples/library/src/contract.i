// SPDX-License-Identifier: GPL-3.0-or-later

// What the library offers, described once: its procedures, and where each of them is in the HTTP interface. The server
// answers them, the client calls them, and the OpenAPI document lists them.

(
	library/lending,
)

(
	list_books,
	add_book,
	enroll,
	lend_book,
	return_book,
	list_overdue,
	endpoints,
)

book = @schemas.of[lending.#Book]()

name = schemas.string |> schemas.min_length(1)

numbered = @schemas.of[(id = Int)]()

refused = rpc.errors(
	@schemas.of[lending.LendError](),
	statuses = arrays.of(("NoSuchBook", 404), ("NoSuchMember", 404), ("Lent", 409)),
)

not_lent = rpc.errors(@schemas.of[lending.#NotLent](), status = 404)

loan = @schemas.of[(id = Int, member = Int, days = Int)](days = schemas.int |> schemas.minimum(1))

// list_books returns every book, with who has it.
list_books = rpc.query("list_books", schemas.nothing, schemas.array(book), summary = "Every book, with who has it")

// add_book adds a book, and returns its number.
add_book = rpc.mutation("add_book", @schemas.of((title = name, author = name)), numbered, summary = "Adds a book")

// enroll adds a member, and returns their number.
enroll = rpc.mutation("enroll", @schemas.of((name = name)), numbered, summary = "Adds a member")

// lend_book lends a book to a member for some days, and returns the day it is due.
lend_book = rpc.mutation("lend_book", loan, @schemas.of[(due = String)](), refused, summary = "Lends a book")

// return_book takes a book back.
return_book = rpc.mutation("return_book", numbered, schemas.nothing, not_lent, summary = "Takes a book back")

// list_overdue returns the books that should be back, with who has them.
list_overdue = rpc.query(
	"list_overdue",
	schemas.nothing,
	@schemas.of[Array[lending.#Overdue]](),
	summary = "The books that should be back, with who has them",
)

// endpoints are the places of the procedures in the HTTP interface.
endpoints = arrays.of(
	api.get("/books", list_books),
	api.post("/books", add_book, status = 201),
	api.post("/members", enroll, status = 201),
	api.post("/books/{id}/loan", lend_book),
	api.delete("/books/{id}/loan", return_book),
	api.get("/overdue", list_overdue),
)
