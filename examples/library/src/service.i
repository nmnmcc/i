// SPDX-License-Identifier: GPL-3.0-or-later

// Answers the procedures of the contract with the functions of 'lending', on whatever database the caller provides.

(
	(add_book, enroll, lend_book, list_books, list_overdue, return_book) = library/contract,
	lending = library/lending,
)

(
	handlers,
)

// A failure of the database stops the request, which is then answered with status 500. The failures of lending reach
// the client, each with the status that the contract names.
handlers = () {
	arrays.of(
		rpc.handle(list_books, (_) { sql.or_panic(lending.catalog) }),
		rpc.handle(add_book, (book) { sql.or_panic(() { (id = lending.add(book.title, book.author)) }) }),
		rpc.handle(enroll, (member) { sql.or_panic(() { (id = lending.enroll(member.name)) }) }),
		rpc.handle(lend_book, (loan) {
			due = sql.or_panic(() { lending.lend(loan.id, loan.member, loan.days) })
			(due = time.format(due, "yyyy-MM-dd"))
		}),
		rpc.handle(return_book, (book) { sql.or_panic(() { lending.give_back(book.id) }) }),
		rpc.handle(list_overdue, (_) { sql.or_panic(lending.overdue) }),
	)
}
