// SPDX-License-Identifier: GPL-3.0-or-later

// The mails that welcome new members, and how one is sent. Workers take them from the table of the jobs.

(
	#Mailer(..),
	#Unavailable(..),
	#NoSuchAddress(..),
	SendError,
	welcomes,
	welcome,
	is_temporary,
)

// #Mailer is a mail server.
#Mailer = (
	// send sends 'text' to the address. A mail with the same 'request' as one that it has sent is that one, so it is
	// sent once.
	send = (request : String, address : String, text : String) <- (#Fail[SendError]) -> (),
)

// #Unavailable says that the mail server cannot take a mail now.
#Unavailable = ()

// #NoSuchAddress says that the mail server knows no such address.
#NoSuchAddress = (address = String)

// SendError is what sending a mail can raise.
SendError = #Unavailable | #NoSuchAddress

// welcomes is the queue of the welcome mails: each waits in the table until it has been sent.
welcomes = jobs.queue("welcome", @schemas.of[(name = String, address = String)]())

// welcome sends a member their welcome. A mail that a worker sends again, after a crash, has the number of the same
// job, so it reaches the member once.
welcome = (member : (name = String, address = String)) <- (mailer : #Mailer, attempt : jobs.#Attempt) -> () {
	mailer.send("welcome-" <> show(attempt.job), member.address, "Welcome, " <> member.name <> "!")
}

// is_temporary reports whether sending a mail can be tried again after the failure. An address that does not exist will
// not exist later either.
is_temporary : (SendError) -> Bool = (#Unavailable(..)) { #True() } & (#NoSuchAddress(..)) { #False() }
