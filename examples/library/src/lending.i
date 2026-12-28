// SPDX-License-Identifier: GPL-3.0-or-later

// What the library does, as functions on its database. Each raises what can go wrong, and what changes the database in
// more than one step does so in a transaction.

(
	library/tables,
)

(
	#Book(..),
	#Overdue(..),
	#NoSuchBook(..),
	#NoSuchMember(..),
	#Lent(..),
	#NotLent(..),
	LendError,
	add_book,
	enroll,
	lend,
	return_book,
	books,
	overdue,
)

// A #Book is a book, and who has it.
#Book = (id = Int, title = String, author = String, borrower = Option[String])

// #Overdue is a book that should be back, and who has it.
#Overdue = (title = String, member = String)

// #NoSuchBook says that the library has no book with the number.
#NoSuchBook = (book = Int)

// #NoSuchMember says that the library has no member with the number.
#NoSuchMember = (member = Int)

// #Lent says that the book is with someone already.
#Lent = (book = Int, to = String)

// #NotLent says that the book is on the shelf, so it cannot be returned.
#NotLent = (book = Int)

// LendError is why a book cannot be lent.
LendError = #NoSuchBook | #NoSuchMember | #Lent

// add_book adds a book, and returns its number.
add_book = (title : String, author : String) -> Int {
	orm.insert(tables.books.all, (title = title, author = author))
}

// enroll adds a member, and returns their number.
enroll = (name : String) -> Int { orm.insert(tables.members.all, (name = name)) }

// lend lends a book to a member for some days, and returns when it is due. It raises a 'LendError' if it cannot.
// Looking and lending are one step, so of two who ask at once only one gets the book.
lend = (book : Int, member : Int, days : Int) <- (db : #Sql) -> time.#Instant {
	db.transaction(() {
		require(orm.from(tables.books.all) |> orm.where(orm.eq(tables.books.id, book)), #NoSuchBook(book = book))
		require(
			orm.from(tables.members.all) |> orm.where(orm.eq(tables.members.id, member)),
			#NoSuchMember(member = member),
		)
		borrower(book) |> (#Some(name)) { raise(#Lent(book = book, to = name)) } & (#None()) { () }
		due = time.add(time.now(), time.days(days))
		_ = orm.insert(tables.loans.all, (book = book, member = member, due = due.milliseconds, returned = #False()))
		due
	})
}

require = [R, E](query : orm.#Query[R], error : E) {
	@if(orm.count(query) == 0, raise(error), ())
}

// borrower returns the name of whoever has the book, if it is lent.
borrower = (book : Int) -> Option[String] {
	open_loan = orm.all_of(orm.eq(tables.loans.book, book), orm.eq(tables.loans.returned, #False()))
	orm.from(tables.loans.all)
	|> orm.join(tables.members.all, orm.same(tables.loans.member, tables.members.id))
	|> orm.where(open_loan)
	|> orm.select(orm.only(tables.members.name))
	|> orm.first
}

// return_book takes a book back. It raises '#NotLent' if nobody has it.
return_book = (book : Int) -> () {
	open_loan = orm.all_of(orm.eq(tables.loans.book, book), orm.eq(tables.loans.returned, #False()))
	count = orm.from(tables.loans.all)
		|> orm.where(open_loan)
		|> orm.update(orm.set(tables.loans.returned, #True()))
	@if(count == 0, raise(#NotLent(book = book)), ())
}

// books returns every book, with who has it, in the order of their numbers.
books = () -> Array[#Book] {
	open_loans = orm.all_of(orm.same(tables.loans.book, tables.books.id), orm.eq(tables.loans.returned, #False()))
	orm.from(tables.books.all)
	|> orm.left_join(tables.loans.all, open_loans)
	|> orm.left_join(tables.members.all, orm.same(tables.loans.member, tables.members.id))
	|> orm.order_by(orm.asc(tables.books.id))
	|> orm.all
	|> arrays.map((((book, _), member)) {
		borrower = options.map(member, (member) { member.name })
		#Book(id = book.id, title = book.title, author = book.author, borrower = borrower)
	})
}

// overdue returns the books that should be back by now, the longest overdue first.
overdue = () -> Array[#Overdue] {
	late = orm.all_of(orm.eq(tables.loans.returned, #False()), orm.lt(tables.loans.due, time.now().milliseconds))
	orm.from(tables.loans.all)
	|> orm.join(tables.books.all, orm.same(tables.loans.book, tables.books.id))
	|> orm.join(tables.members.all, orm.same(tables.loans.member, tables.members.id))
	|> orm.where(late)
	|> orm.order_by(orm.asc(tables.loans.due))
	|> orm.select(orm.pair(orm.only(tables.books.title), orm.only(tables.members.name)))
	|> orm.all
	|> arrays.map(((title, member)) { #Overdue(title = title, member = member) })
}
