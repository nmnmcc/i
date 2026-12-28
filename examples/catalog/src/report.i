// SPDX-License-Identifier: GPL-3.0-or-later

// What the loans of a library come to: what is out, what is late, and what the late returns cost.

(
	(#Library, #Loan) = catalog/model,
)

(
	#Unknown(..),
	#Returned(..),
	#Out(..),
	#Overdue(..),
	Status,
	#Entry(..),
	document,
	entries,
	fines,
)

// #Unknown says that a loan names a book or a member that the library does not have.
#Unknown = (what = "book" | "member", key = String)

// #Returned is a loan that has ended, this number of days after it was due.
#Returned = (late = Int)

// #Out is a loan that is not due yet.
#Out = (due = time.#Instant)

// #Overdue is a loan that is late by this number of days.
#Overdue = (due = time.#Instant, days = Int)

// Status is what has become of a loan.
Status = #Returned | #Out | #Overdue

// A #Entry is one loan in the report, with the names of its member and its book.
#Entry = (member = String, title = String, status = Status)

status_schema = @schemas.of(
	#Returned(late = schemas.int),
	#Out(due = time.schema),
	#Overdue(due = time.schema, days = schemas.int),
)

// document is the schema of the report.
document = schemas.array(@schemas.of[#Entry](status = status_schema))

// entries returns the loans with the names of their members and books, as they stand now. It raises '#Unknown' for a
// loan of a book or by a member that the library does not have.
entries = (library : #Library) -> Array[#Entry] {
	books = maps.from_array(arrays.map(library.books, (book) { (book.isbn, book.title) }))
	members = maps.from_array(arrays.map(library.members, (member) { (member.id, member.name) }))
	today = time.now()
	arrays.map(library.loans, (loan) -> #Entry {
		#Entry(
			member = maps.get(members, loan.member) |> require("member", show(loan.member)),
			title  = maps.get(books, loan.isbn) |> require("book", loan.isbn),
			status = status(loan, today),
		)
	})
}

// fines returns what each member owes, in cents, for the days that their loans are late, in the order of their names. A
// member who owes nothing is left out.
fines = (entries : Array[#Entry], daily_fine : Int = 25) -> Array[(String, Int)] {
	owed = arrays.map(entries, (entry) { (entry.member, days_late(entry.status) * daily_fine) })
	totals = arrays.fold(owed, maps.empty[String, Int](), (totals, (member, cents)) {
		maps.insert(totals, member, maps.get_or(totals, member, 0) + cents)
	})
	maps.to_array(totals) |> arrays.filter(((_, cents)) { cents > 0 })
}

require = (option : Option[String], what : "book" | "member", key : String) -> String {
	option |> (#Some(value)) { value } & (#None()) { raise(#Unknown(what = what, key = key)) }
}

status = (loan : #Loan, today : time.#Instant) -> Status {
	due = time.add(loan.lent, time.days(loan.days))
	loan.returned
	|> (#Some(returned)) { #Returned(late = days_after(due, returned)) }
	 & (#None()) {
		late = days_after(due, today)
		@if(late == 0, #Out(due = due), #Overdue(due = due, days = late))
	 }
}

// days_after returns how many days have begun since 'due', up to 'moment'.
days_after = (due : time.#Instant, moment : time.#Instant) -> Int {
	passed = time.between(due, moment).milliseconds
	day = time.days(1).milliseconds
	@if(passed <= 0, 0, { passed + day - 1 } / day)
}

days_late : (Status) -> Int =
	  (#Returned(late)) { late }
	& (#Out(..)) { 0 }
	& (#Overdue(days, ..)) { days }
