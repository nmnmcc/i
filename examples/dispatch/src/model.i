// SPDX-License-Identifier: GPL-3.0-or-later

// What the program works on: the orders, its settings, and what became of each order.

(
	#Order(..),
	settings,
	#Sent(..),
	#Refused(..),
	#GivenUp(..),
	Outcome,
)

#Order = (id = Int, customer = String, total = Float)

// The program reads these from the variables 'DISPATCH_WORKERS', 'DISPATCH_WAITING', and so on.
settings = @schema.of((
	workers = schema.default(schema.int |> schema.minimum(1), 3),
	// How many orders can wait for a worker.
	waiting = schema.default(schema.int |> schema.minimum(1), 2),
	retries = schema.default(schema.int |> schema.minimum(0), 3),
	delay   = schema.default(schema.int |> schema.minimum(1), 100),
))

#Sent = (order = #Order, attempts = Int)

#Refused = (order = #Order, reason = String)

#GivenUp = (order = #Order, attempts = Int)

Outcome = #Sent | #Refused | #GivenUp
