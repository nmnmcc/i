// SPDX-License-Identifier: GPL-3.0-or-later

// The service that accepts orders. The program knows only '#Gateway'; here it is a simulation that fails in the ways
// that a real one does, the same way in every run.

(
	(#Order) = dispatch/model,
)

(
	#Gateway(..),
	#Unavailable(..),
	#Rejected(..),
	simulated,
)

// Sending can be tried again after it was unavailable.
#Unavailable = (order = Int)

// Sending cannot be tried again after the order was rejected.
#Rejected = (message = String)

#Gateway = (
	// Where a customer lives, which the gateway looks up in its directory.
	address = (String) -> String,
	// Sends an order to an address.
	send = (#Order, String) <- (#Fail[#Unavailable | #Rejected]) -> (),
)

// Runs 'body' with a gateway that is unavailable for the first 'outages(id)' attempts at an order, and rejects an
// order without a total. 'body' receives a function that tells how often an order was sent.
//
// Workers call the gateway at the same time, so it counts with 'update', which reads and writes in one step. The
// count is the gateway's own, so it is a 'states.cell' and not a service that 'body' would see.
simulated = [A, N](outages : (Int) -> Int, body : ((Int) -> Int) <- (..N, #Gateway) -> A) -> A {
	states.cell(maps.empty(), (
		counts : () -> #Map[Int, Int],
		_      : (#Map[Int, Int]) -> (),
		update : ((#Map[Int, Int]) -> #Map[Int, Int]) -> #Map[Int, Int],
	) -> A {
		address = (customer : String) -> String { "the house of " <> customer }
		send = (order : #Order, _ : String) <- (fail : #Fail[#Unavailable | #Rejected]) -> () {
			after = update((before : #Map[Int, Int]) -> #Map[Int, Int] {
				maps.insert(before, order.id, maps.get_or(before, order.id, 0) + 1)
			})
			order.total <= 0.0
			|> (#True()) { fail.raise(#Rejected(message = "Nothing to pay.")) }
			 & (#False()) {
				maps.get_or(after, order.id, 0) <= outages(order.id)
				|> (#True()) { fail.raise(#Unavailable(order = order.id)) }
				 & (#False()) { () }
			 }
		}
		body((id : Int) -> Int { maps.get_or(counts(), id, 0) }) <- (#Gateway(address = address, send = send))
	})
}
