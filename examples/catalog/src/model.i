// SPDX-License-Identifier: GPL-3.0-or-later

// The data of a lending library, described once. The same schema reads the input, checks it, and documents it.

(
	std/system/time,
)

(
	#Book(..),
	#Member(..),
	#Loan(..),
	#Library(..),
	library,
)

#Book = (isbn = String, title = String, authors = Array[String], year = Option[Int])

#Member = (id = Int, name = String, email = String)

#Loan = (member = Int, isbn = String, lent = time.#Instant, days = Int, returned = Option[time.#Instant])

#Library = (books = Array[#Book], members = Array[#Member], loans = Array[#Loan])

isbn = schema.string |> schema.pattern("^97[89]-[0-9]{10}$") |> schema.describe("An ISBN-13")

title = schema.string |> schema.min_length(1)

book = @schema.of(#Book(
	isbn    = isbn,
	title   = title,
	authors = schema.array(schema.string) |> schema.min_items(1),
	year    = schema.optional(schema.int |> schema.minimum(1450)),
))

member = @schema.of(#Member(
	id    = schema.int |> schema.minimum(1),
	name  = schema.string |> schema.min_length(1),
	email = schema.string |> schema.pattern("^[^@ ]+@[^@ ]+$") |> schema.format("email"),
))

loan = @schema.of(#Loan(
	member   = schema.int,
	isbn     = isbn,
	lent     = time.schema,
	days     = schema.default(schema.int |> schema.minimum(1), 14),
	returned = schema.optional(time.schema),
))

library = @schema.of(#Library(
	books   = schema.array(book),
	members = schema.array(member),
	loans   = schema.array(loan),
))
