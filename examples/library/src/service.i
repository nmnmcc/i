// SPDX-License-Identifier: GPL-3.0-or-later

// Answers the procedures of the contract with the functions of 'lending', on whatever database the caller provides.

(
	library/contract,
	library/lending,
)

(
	handlers,
)

// handlers returns what answers each procedure. A failure of the database stops the request, which is then answered
// with status 500. The failures of lending reach the client, each with the status that the contract names.
handlers = () -> Array[rpc.#Handler[(#Clock, #Sql)]] {
	arrays.of(
		rpc.handle(contract.list_books, (_) { sql.or_panic(lending.books) }),
		rpc.handle(contract.add_book, (book) { sql.or_panic(() { (id = lending.add_book(book.title, book.author)) }) }),
		rpc.handle(contract.enroll, (member) { sql.or_panic(() { (id = lending.enroll(member.name)) }) }),
		rpc.handle(contract.lend_book, (loan) {
			due = sql.or_panic(() { lending.lend(loan.id, loan.member, loan.days) })
			(due = time.format(due, "yyyy-MM-dd"))
		}),
		rpc.handle(contract.return_book, (book) { sql.or_panic(() { lending.return_book(book.id) }) }),
		rpc.handle(contract.list_overdue, (_) { sql.or_panic(lending.overdue) }),
	)
}
