// SPDX-License-Identifier: GPL-3.0-or-later

// Answers the endpoints of the contract with the functions of 'lending', on whatever database the caller provides.

(
	(add, enroll, give_back, late, lend, list) = library/contract,
	lending = library/lending,
	(#Sql, SqlError) = std/sql,
)

(
	routes,
)

// A failure of the database stops the request, which is then answered with status 500. The failures of lending reach
// the server, which answers each with the status that the contract names.
routes = () <- (clock : #Clock, db : #Sql) {
	arrays.of(
		api.handle(list, (_, _) { sql.or_panic(lending.catalog) }),
		api.handle(add, (_, book) { sql.or_panic(() { (id = lending.add(book.title, book.author)) }) }),
		api.handle(enroll, (_, member) { sql.or_panic(() { (id = lending.enroll(member.name)) }) }),
		api.handle(lend, (path, loan) {
			due = sql.or_panic(() { lending.lend(path.id, loan.member, loan.days) })
			(due = time.format(due, "yyyy-MM-dd"))
		}),
		api.handle(give_back, (path, _) { sql.or_panic(() { lending.give_back(path.id) }) }),
		api.handle(late, (_, _) { sql.or_panic(lending.overdue) }),
	)
}
