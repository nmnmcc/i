// SPDX-License-Identifier: GPL-3.0-or-later

// The tests of the HTTP interface. 'http.fixed' passes each request of the client to the service itself, so a test
// needs no port, and all tests can run at the same time.

(
	(add, enroll, give_back, late, lend, list) = library/contract,
	(#Book, #Lent, #NoSuchBook, #NoSuchMember, #NotLent) = library/lending,
	(routes) = library/service,
	(prepare) = library/tables,
)

(
	a_book_goes_to_a_member_and_comes_back,
	each_refusal_reaches_the_client,
	an_overdue_book_is_listed,
	a_book_needs_a_title,
)

base = "http://library"

// Runs 'body' as a client of a library that has a book and a member.
visited = [A, E, N](body : () <- (..N, #Sql, #Http, #Fail[E]) -> A) -> A {
	sqlite.memory(() {
		prepare()
		http.fixed(api.router(..routes()), () {
			testing.equal(api.call(add, base, (), (title = "Emma", author = "Jane Austen")), (id = 1))
			testing.equal(api.call(enroll, base, (), (name = "Ada")), (id = 1))
			body()
		})
	})
}

a_book_goes_to_a_member_and_comes_back = () {
	emma = (borrower : Option[String]) {
		arrays.of(#Book(id = 1, title = "Emma", author = "Jane Austen", borrower = borrower))
	}
	visited(() {
		testing.equal(api.call(lend, base, (id = 1), (member = 1, days = 14)), (due = "2000-01-15"))
		testing.equal(api.call(list, base, (), ()), emma(#Some("Ada")))
		api.call(give_back, base, (id = 1), ())
		testing.equal(api.call(list, base, (), ()), emma(#None()))
	})
}

each_refusal_reaches_the_client = () {
	visited(() {
		lent = (book : Int, member : Int) { testing.raises(() { api.call(lend, base, (id = book), (member = member, days = 1)) }) }
		testing.equal(lent(9, 1), #NoSuchBook(book = 9))
		testing.equal(lent(1, 9), #NoSuchMember(member = 9))
		testing.equal(testing.raises(() { api.call(give_back, base, (id = 1), ()) }), #NotLent(book = 1))
		_ = api.call(lend, base, (id = 1), (member = 1, days = 1))
		testing.equal(lent(1, 1), #Lent(book = 1, to = "Ada"))
	})
}

an_overdue_book_is_listed = () <- (clock : #Clock) {
	visited(() {
		_ = api.call(lend, base, (id = 1), (member = 1, days = 14))
		testing.equal(api.call(late, base, (), ()), arrays.of())
		clock.sleep(time.days(15).milliseconds)
		testing.equal(api.call(late, base, (), ()), arrays.of(("Emma", "Ada")))
	})
}

a_book_needs_a_title = () {
	visited(() {
		testing.raises(() { api.call(add, base, (), (title = "", author = "Jane Austen")) })
		|> (http.#Status(status, ..)) { testing.equal(status, 400) }
		 & (other) { testing.fail(show(other)) }
	})
}
