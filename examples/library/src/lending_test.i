// SPDX-License-Identifier: GPL-3.0-or-later

// The tests of 'lending'. Each has a database of its own in memory, and a clock that starts with the year 2000.

(
	(#Lent, #NoSuchBook, #NoSuchMember, #NotLent) = library/lending,
	(prepare) = library/tables,
)

(
	a_book_is_lent_to_one_member,
	a_book_that_is_given_back_is_lent_again,
	only_one_of_many_gets_a_book,
	what_does_not_exist_is_refused,
	books_are_overdue_when_their_time_has_passed,
	every_history_leaves_a_book_with_one_member,
)

// Runs 'body' with a library that has two books and two members.
stocked = [A, E, N](body : () <- (..N, #Sql, #Fail[E]) -> A) -> A {
	sqlite.memory(() {
		prepare()
		_ = lending.add("Emma", "Jane Austen")
		_ = lending.add("Ulysses", "James Joyce")
		_ = lending.enroll("Ada")
		_ = lending.enroll("Grace")
		body()
	})
}

a_book_is_lent_to_one_member = () {
	stocked(() {
		due = lending.lend(1, 1, 14)
		testing.equal(time.format(due, "yyyy-MM-dd"), "2000-01-15")
		testing.equal(testing.raises(() { lending.lend(1, 2, 14) }), #Lent(book = 1, to = "Ada"))
	})
}

a_book_that_is_given_back_is_lent_again = () {
	stocked(() {
		_ = lending.lend(1, 1, 14)
		lending.give_back(1)
		_ = lending.lend(1, 2, 14)
		testing.equal(testing.raises(() { lending.lend(1, 1, 14) }), #Lent(book = 1, to = "Grace"))
	})
}

only_one_of_many_gets_a_book = () {
	stocked(() {
		got = tasks.map(arrays.range(0, 20), (request : Int) {
			catch(() { lending.lend(1, 1 + request % 2, 14) }) |> (#Ok(_)) { 1 } & (#Error(_)) { 0 }
		})
		testing.equal(arrays.sum(got), 1)
	})
}

what_does_not_exist_is_refused = () {
	stocked(() {
		testing.equal(testing.raises(() { lending.lend(9, 1, 14) }), #NoSuchBook(book = 9))
		testing.equal(testing.raises(() { lending.lend(1, 9, 14) }), #NoSuchMember(member = 9))
		testing.equal(testing.raises(() { lending.give_back(1) }), #NotLent(book = 1))
	})
}

books_are_overdue_when_their_time_has_passed = () {
	stocked(() {
		start = time.now()
		_ = lending.lend(1, 1, 14)
		_ = lending.lend(2, 2, 7)
		days = arrays.of((day = 7, overdue = 0), (day = 8, overdue = 1), (day = 15, overdue = 2))
		testing.each(days, (row) {
			time.sleep(time.between(time.now(), time.add(start, time.days(row.day))))
			testing.equal(arrays.length(lending.overdue()), row.overdue)
		})
	})
}

#Lending = (book = Int, member = Int)
#Return = (book = Int)

// What the two members can do with the two books, in any order.
history = () {
	number = schemas.int |> schemas.minimum(1) |> schemas.maximum(2)
	schemas.array(@schemas.of(#Lending(book = number, member = number), #Return(book = number)))
}

// A map from each book that is lent to the name of its borrower says what the library has to do.
every_history_leaves_a_book_with_one_member = () {
	testing.property(history(), (steps) {
		stocked(() {
			borrowers = arrays.fold(steps, maps.empty(), (borrowers : #Map[Int, String], step) {
				step
				|> (#Lending(book, member)) {
					lent = catch(() { lending.lend(book, member, 14) }) |> results.map((_) { () })
					maps.get(borrowers, book)
					|> (#Some(name)) {
						testing.equal(lent, #Error(#Lent(book = book, to = name)))
						borrowers
					}
					 & (#None()) {
						testing.equal(lent, #Ok(()))
						maps.insert(borrowers, book, arrays.at(arrays.of("Ada", "Grace"), member - 1))
					 }
				}
				 & (#Return(book)) {
					returned = catch(() { lending.give_back(book) })
					testing.equal(returned, @if(maps.contains_key(borrowers, book), #Ok(()), #Error(#NotLent(book = book))))
					maps.remove(borrowers, book)
				 }
			})
			found = arrays.map(lending.catalog(), (book) { book.borrower })
			testing.equal(found, arrays.of(maps.get(borrowers, 1), maps.get(borrowers, 2)))
		})
	})
}
