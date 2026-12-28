// SPDX-License-Identifier: GPL-3.0-or-later

// The members of a club. Signing up saves the member and the mail that welcomes them: both, or neither.

(
	club/mail,
)

(
	#Taken(..),
	prepare,
	sign_up,
)

// #Taken says that a member has the name already.
#Taken = (name = String)

members = @orm.table(
	"member",
	(name = schemas.string |> schemas.max_length(100), address = schemas.string |> schemas.max_length(200)),
	key = "id",
)

// prepare creates the tables of the members and of the mails, unless they are there.
prepare = () -> () {
	orm.create(members.all, orm.unique(members.name))
	jobs.prepare()
}

// sign_up adds a member, and the job that welcomes them by mail. It raises '#Taken' if a member has the name already.
sign_up = (name : String, address : String) <- (db : #Sql) -> () {
	catch(() {
		db.transaction(() {
			_ = jobs.add(mail.welcomes, (name = name, address = address))
			_ = orm.insert(members.all, (name = name, address = address))
			()
		})
	})
	|> (#Ok(_)) { () }
	 & (#Error(sql.#Violation(constraint = "unique", ..))) { raise(#Taken(name = name)) }
	 & (#Error(other)) { raise(other) }
}
