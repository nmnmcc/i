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

isbn = schemas.string |> schemas.pattern("^97[89]-[0-9]{10}$") |> schemas.describe("An ISBN-13")

title = schemas.string |> schemas.min_length(1)

book = @schemas.of(#Book(
	isbn    = isbn,
	title   = title,
	authors = schemas.array(schemas.string) |> schemas.min_items(1),
	year    = schemas.optional(schemas.int |> schemas.minimum(1450)),
))

member = @schemas.of(#Member(
	id    = schemas.int |> schemas.minimum(1),
	name  = schemas.string |> schemas.min_length(1),
	email = schemas.string |> schemas.pattern("^[^@ ]+@[^@ ]+$") |> schemas.format("email"),
))

loan = @schemas.of(#Loan(
	member   = schemas.int,
	isbn     = isbn,
	lent     = time.schema,
	days     = schemas.default(schemas.int |> schemas.minimum(1), 14),
	returned = schemas.optional(time.schema),
))

library = @schemas.of(#Library(
	books   = schemas.array(book),
	members = schemas.array(member),
	loans   = schemas.array(loan),
))
