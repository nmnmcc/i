// SPDX-License-Identifier: GPL-3.0-or-later

// What the library does, as functions on its database. Each raises what can go wrong, and what changes the database in
// more than one step does so in a transaction.

(
	(books, loans, members) = library/tables,
	(#Sql, SqlError) = std/sql,
)

(
	#Book(..),
	#NoSuchBook(..),
	#NoSuchMember(..),
	#Lent(..),
	#NotLent(..),
	add,
	enroll,
	lend,
	give_back,
	catalog,
	overdue,
)

// A book, and who has it.
#Book = (id = Int, title = String, author = String, borrower = Option[String])

#NoSuchBook = (book = Int)

#NoSuchMember = (member = Int)

// The book is with someone already.
#Lent = (book = Int, to = String)

#NotLent = (book = Int)

add = (title : String, author : String) <- (db : #Sql, fail : #Fail[SqlError]) -> Int {
	orm.insert(books.all, (title = title, author = author))
}

enroll = (name : String) <- (db : #Sql, fail : #Fail[SqlError]) -> Int { orm.insert(members.all, (name = name)) }

// Lends a book for some days, and returns when it is due. Looking and lending are one step, so of two who ask at once
// only one gets the book.
lend = (book : Int, member : Int, days : Int) <- (clock : #Clock, db : #Sql, fail : #Fail[SqlError]) -> time.#Instant {
	sql.transaction(() {
		require(orm.from(books.all) |> orm.where(orm.eq(books.id, book)), #NoSuchBook(book = book))
		require(orm.from(members.all) |> orm.where(orm.eq(members.id, member)), #NoSuchMember(member = member))
		borrower(book) |> (#Some(name)) { raise(#Lent(book = book, to = name)) } & (#None()) { () }
		due = time.add(time.now(), time.days(days))
		_ = orm.insert(loans.all, (book = book, member = member, due = due.milliseconds, returned = #False()))
		due
	})
}

require = [R, E](query : orm.#Query[R], error : E) <- (db : #Sql, fail : #Fail[SqlError]) {
	@if(orm.count(query) == 0, raise(error), ())
}

// Who has the book.
borrower = (book : Int) <- (db : #Sql, fail : #Fail[SqlError]) -> Option[String] {
	open = orm.all_of(orm.eq(loans.book, book), orm.eq(loans.returned, #False()))
	orm.from(loans.all)
	|> orm.join(members.all, orm.same(loans.member, members.id))
	|> orm.where(open)
	|> orm.select(orm.only(members.name))
	|> orm.first
}

give_back = (book : Int) <- (db : #Sql, fail : #Fail[SqlError]) {
	returned = orm.from(loans.all)
		|> orm.where(orm.all_of(orm.eq(loans.book, book), orm.eq(loans.returned, #False())))
		|> orm.update(orm.set(loans.returned, #True()))
	@if(returned == 0, raise(#NotLent(book = book)), ())
}

// Every book, with who has it.
catalog = () <- (db : #Sql, fail : #Fail[SqlError]) {
	orm.from(books.all)
	|> orm.left_join(loans.all, orm.all_of(orm.same(loans.book, books.id), orm.eq(loans.returned, #False())))
	|> orm.left_join(members.all, orm.same(loans.member, members.id))
	|> orm.order_by(orm.asc(books.id))
	|> orm.all
	|> arrays.map((row) {
		((book, _), member) = row
		borrower = member |> (#Some(found)) { #Some(found.name) } & (#None()) { #None() }
		#Book(id = book.id, title = book.title, author = book.author, borrower = borrower)
	})
}

// The books that should be back by now, the longest overdue first, with who has them.
overdue = () <- (clock : #Clock, db : #Sql, fail : #Fail[SqlError]) -> Array[(String, String)] {
	late = orm.all_of(orm.eq(loans.returned, #False()), orm.lt(loans.due, time.now().milliseconds))
	orm.from(loans.all)
	|> orm.join(books.all, orm.same(loans.book, books.id))
	|> orm.join(members.all, orm.same(loans.member, members.id))
	|> orm.where(late)
	|> orm.order_by(orm.asc(loans.due))
	|> orm.select(orm.pair(orm.only(books.title), orm.only(members.name)))
	|> orm.all
}
