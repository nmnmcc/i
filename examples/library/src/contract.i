// SPDX-License-Identifier: GPL-3.0-or-later

// What the library offers, described once: its procedures, and where each of them is in the HTTP interface. The server
// answers them, the client calls them, and the OpenAPI document lists them.

(
	(#Book, #Lent, #NoSuchBook, #NoSuchMember, #NotLent) = library/lending,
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

book = @schema.of[#Book]()

name = schema.string |> schema.min_length(1)

numbered = @schema.of[(id = Int)]()

refused = rpc.errors(
	@schema.of[#NoSuchBook | #NoSuchMember | #Lent](),
	statuses = arrays.of(("NoSuchBook", 404), ("NoSuchMember", 404), ("Lent", 409)),
)

not_lent = rpc.errors(@schema.of[#NotLent](), status = 404)

loan = @schema.of[(id = Int, member = Int, days = Int)](days = schema.int |> schema.minimum(1))

list_books = rpc.query("list_books", schema.nothing, schema.array(book), summary = "Every book, with who has it")

add_book = rpc.mutation("add_book", @schema.of((title = name, author = name)), numbered, summary = "Adds a book")

enroll = rpc.mutation("enroll", @schema.of((name = name)), numbered, summary = "Adds a member")

lend_book = rpc.mutation("lend_book", loan, @schema.of[(due = String)](), refused, summary = "Lends a book")

return_book = rpc.mutation("return_book", numbered, schema.nothing, not_lent, summary = "Takes a book back")

list_overdue = rpc.query(
	"list_overdue",
	schema.nothing,
	@schema.of[Array[(String, String)]](),
	summary = "The books that should be back, with who has them",
)

endpoints = arrays.of(
	api.get("/books", list_books),
	api.post("/books", add_book, status = 201),
	api.post("/members", enroll, status = 201),
	api.post("/books/{id}/loan", lend_book),
	api.delete("/books/{id}/loan", return_book),
	api.get("/overdue", list_overdue),
)
