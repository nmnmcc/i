// SPDX-License-Identifier: GPL-3.0-or-later

// The tests of the service. 'rpc.local' passes each call to the handlers themselves, so a test needs no server, and all
// tests can run at the same time.

(
	(add_book, enroll, lend_book, list_books, list_overdue, return_book) = library/contract,
	(#Book, #Lent, #NoSuchBook, #NoSuchMember, #NotLent) = library/lending,
	(handlers) = library/service,
	(prepare) = library/tables,
)

(
	a_book_goes_to_a_member_and_comes_back,
	each_refusal_reaches_the_client,
	an_overdue_book_is_listed,
	a_book_needs_a_title,
)

// Runs 'body' as a client of a library that has a book and a member.
visited = [A, E, N](body : () <- (..N, #Sql, #Remote, #Fail[E]) -> A) -> A {
	sqlite.memory(() {
		prepare()
		remote = rpc.local(handlers())
		testing.equal(rpc.call(add_book, (title = "Emma", author = "Jane Austen")) <- (remote), (id = 1))
		testing.equal(rpc.call(enroll, (name = "Ada")) <- (remote), (id = 1))
		body() <- (remote)
	})
}

a_book_goes_to_a_member_and_comes_back = () {
	emma = (borrower : Option[String]) {
		arrays.of(#Book(id = 1, title = "Emma", author = "Jane Austen", borrower = borrower))
	}
	visited(() {
		testing.equal(rpc.call(lend_book, (id = 1, member = 1, days = 14)), (due = "2000-01-15"))
		testing.equal(rpc.call(list_books, ()), emma(#Some("Ada")))
		rpc.call(return_book, (id = 1))
		testing.equal(rpc.call(list_books, ()), emma(#None()))
	})
}

each_refusal_reaches_the_client = () {
	visited(() {
		lent = (book : Int, member : Int) { testing.raises(() { rpc.call(lend_book, (id = book, member = member, days = 1)) }) }
		testing.equal(lent(9, 1), #NoSuchBook(book = 9))
		testing.equal(lent(1, 9), #NoSuchMember(member = 9))
		testing.equal(testing.raises(() { rpc.call(return_book, (id = 1)) }), #NotLent(book = 1))
		_ = rpc.call(lend_book, (id = 1, member = 1, days = 1))
		testing.equal(lent(1, 1), #Lent(book = 1, to = "Ada"))
	})
}

an_overdue_book_is_listed = () <- (clock : #Clock) {
	visited(() {
		_ = rpc.call(lend_book, (id = 1, member = 1, days = 14))
		testing.equal(rpc.call(list_overdue, ()), arrays.of())
		clock.sleep(time.days(15).milliseconds)
		testing.equal(rpc.call(list_overdue, ()), arrays.of(("Emma", "Ada")))
	})
}

a_book_needs_a_title = () {
	visited(() {
		testing.raises(() { rpc.call(add_book, (title = "", author = "Jane Austen")) })
		|> testing.equal(schemas.#Invalid(issues = arrays.of(schemas.#Issue(path = "$.title", message = "Expected at least 1 character."))))
	})
}
