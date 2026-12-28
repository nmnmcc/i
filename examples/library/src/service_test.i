// SPDX-License-Identifier: GPL-3.0-or-later

// The tests of the service. 'rpc.local' passes each call to the handlers themselves, so a test needs no server, and all
// tests can run at the same time.

(
	library/contract,
	(#Book, #Lent, #NoSuchBook, #NoSuchMember, #NotLent, #Overdue) = library/lending,
	library/service,
	library/tables,
)

(
	a_book_goes_to_a_member_and_comes_back,
	each_refusal_reaches_the_client,
	an_overdue_book_is_listed,
	a_book_needs_a_title,
)

// Runs 'body' as a client of a library that has a book and a member.
with_client = [A, E, N](body : () <- (..N, #Sql, #Remote, #Fail[E]) -> A) -> A {
	sqlite.memory(() {
		tables.prepare()
		remote = rpc.local(service.handlers())
		testing.equal(rpc.call(contract.add_book, (title = "Emma", author = "Jane Austen")) <- (remote), (id = 1))
		testing.equal(rpc.call(contract.enroll, (name = "Ada")) <- (remote), (id = 1))
		body() <- (remote)
	})
}

a_book_goes_to_a_member_and_comes_back = () {
	books_with_emma = (borrower : Option[String]) {
		arrays.of(#Book(id = 1, title = "Emma", author = "Jane Austen", borrower = borrower))
	}
	with_client(() {
		testing.equal(rpc.call(contract.lend_book, (id = 1, member = 1, days = 14)), (due = "2000-01-15"))
		testing.equal(rpc.call(contract.list_books, ()), books_with_emma(#Some("Ada")))
		rpc.call(contract.return_book, (id = 1))
		testing.equal(rpc.call(contract.list_books, ()), books_with_emma(#None()))
	})
}

each_refusal_reaches_the_client = () {
	with_client(() {
		refusal = (book : Int, member : Int) {
			testing.raises(() { rpc.call(contract.lend_book, (id = book, member = member, days = 1)) })
		}
		testing.equal(refusal(9, 1), #NoSuchBook(book = 9))
		testing.equal(refusal(1, 9), #NoSuchMember(member = 9))
		testing.equal(testing.raises(() { rpc.call(contract.return_book, (id = 1)) }), #NotLent(book = 1))
		_ = rpc.call(contract.lend_book, (id = 1, member = 1, days = 1))
		testing.equal(refusal(1, 1), #Lent(book = 1, to = "Ada"))
	})
}

an_overdue_book_is_listed = () <- (clock : #Clock) {
	with_client(() {
		_ = rpc.call(contract.lend_book, (id = 1, member = 1, days = 14))
		testing.equal(rpc.call(contract.list_overdue, ()), arrays.of())
		clock.sleep(time.days(15).milliseconds)
		testing.equal(rpc.call(contract.list_overdue, ()), arrays.of(#Overdue(title = "Emma", member = "Ada")))
	})
}

a_book_needs_a_title = () {
	with_client(() {
		issue = schemas.#Issue(path = "$.title", message = "Expected at least 1 character.")
		testing.equal(
			testing.raises(() { rpc.call(contract.add_book, (title = "", author = "Jane Austen")) }),
			schemas.#Invalid(issues = arrays.of(issue)),
		)
	})
}
