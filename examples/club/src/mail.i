// SPDX-License-Identifier: GPL-3.0-or-later

// The mails that welcome new members, and how one is sent. Workers take them from the table of the jobs.

(
	#Mailer(..),
	#Unavailable(..),
	#NoSuchAddress(..),
	welcomes,
	welcome,
	worth_another_try,
)

// A mail server, which sends a text to an address. A mail with the same 'request' as one that it has sent is that one,
// so it is sent once.
#Mailer = (send = (String, String, String) <- (#Fail[#Unavailable | #NoSuchAddress]) -> ())

#Unavailable = ()
#NoSuchAddress = (address = String)

// Each mail waits in the table until it has been sent.
welcomes = jobs.queue("welcome", @schemas.of[(name = String, address = String)]())

// Sends one welcome. A mail that a worker sends again, after a crash, has the number of the same job, so it reaches the
// member once.
welcome = (member : (name = String, address = String)) <- (mailer : #Mailer, attempt : jobs.#Attempt) {
	mailer.send("welcome-" <> show(attempt.job), member.address, "Welcome, " <> member.name <> "!")
}

// An address that does not exist will not exist later either.
worth_another_try = (error : #Unavailable | #NoSuchAddress) -> Bool {
	error |> (#Unavailable(..)) { #True() } & (#NoSuchAddress(..)) { #False() }
}
