// SPDX-License-Identifier: GPL-3.0-or-later

// What the program works on: the orders, its settings, and what became of each order.

(
	#Order(..),
	#Sent(..),
	#Refused(..),
	#GivenUp(..),
	Outcome,
	settings,
	is_sent,
)

// An #Order is what a customer has ordered, and what it costs.
#Order = (id = Int, customer = String, total = Float)

// #Sent is an order that the gateway has taken after this many attempts.
#Sent = (order = #Order, attempts = Int)

// #Refused is an order that the gateway has refused, and why, in its words.
#Refused = (order = #Order, message = String)

// #GivenUp is an order that was given up after this many attempts.
#GivenUp = (order = #Order, attempts = Int)

// Outcome is what became of an order.
Outcome = #Sent | #Refused | #GivenUp

// settings is the schema of the settings. The program reads them from the variables 'DISPATCH_WORKERS',
// 'DISPATCH_WAITING', and so on.
settings = @schemas.of((
	workers = schemas.default(schemas.int |> schemas.minimum(1), 3),
	// How many orders can wait for a worker.
	waiting = schemas.default(schemas.int |> schemas.minimum(1), 2),
	retries = schemas.default(schemas.int |> schemas.minimum(0), 3),
	delay   = schemas.default(schemas.int |> schemas.minimum(1), 100),
))

// is_sent reports whether the gateway has taken the order.
is_sent : (Outcome) -> Bool = (#Sent(..)) { #True() } & (_) { #False() }
