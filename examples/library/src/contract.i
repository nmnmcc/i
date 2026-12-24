// SPDX-License-Identifier: GPL-3.0-or-later

// The HTTP interface, described once. The server answers these endpoints, the client calls them, and the OpenAPI
// document lists them.

(
	(#Book, #Lent, #NoSuchBook, #NoSuchMember, #NotLent) = library/lending,
)

(
	list,
	add,
	enroll,
	lend,
	give_back,
	late,
)

book = @schema.of(#Book(id = schema.int, title = schema.string, author = schema.string, borrower = schema.optional(schema.string)))

name = schema.string |> schema.min_length(1)

numbered = @schema.of((id = schema.int))

refused = @schema.of(
	#NoSuchBook(book = schema.int),
	#NoSuchMember(member = schema.int),
	#Lent(book = schema.int, to = schema.string),
)

list = api.get("/books", schema.array(book))
	|> api.summary("Every book, with who has it")

add = api.post("/books", @schema.of((title = name, author = name)), numbered)
	|> api.status(201)
	|> api.summary("Adds a book")

enroll = api.post("/members", @schema.of((name = name)), numbered)
	|> api.status(201)
	|> api.summary("Adds a member")

lend = api.post("/books/{id}/loan", @schema.of((member = schema.int, days = schema.int |> schema.minimum(1))), @schema.of((due = schema.string)))
	|> api.parameters(numbered)
	|> api.failing(refused, statuses = arrays.of(("NoSuchBook", 404), ("NoSuchMember", 404), ("Lent", 409)))
	|> api.summary("Lends a book")

give_back = api.delete("/books/{id}/loan", schema.nothing)
	|> api.parameters(numbered)
	|> api.failing(@schema.of(#NotLent(book = schema.int)), status = 404)
	|> api.summary("Takes a book back")

late = api.get("/overdue", schema.array(@schema.of((schema.string, schema.string))))
	|> api.summary("The books that should be back, with who has them")
