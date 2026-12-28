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
	GatewayError,
	is_temporary,
	simulated,
)

// #Gateway takes orders.
#Gateway = (
	// address returns where the customer lives, which the gateway looks up in its directory.
	address = (customer : String) -> String,
	// send sends an order to an address.
	send = (#Order, String) <- (#Fail[GatewayError]) -> (),
)

// #Unavailable says that the gateway cannot take an order now, so sending it can be tried again.
#Unavailable = (order = Int)

// #Rejected says why the gateway refuses an order, which no other attempt changes.
#Rejected = (message = String)

// GatewayError is what sending an order can raise.
GatewayError = #Unavailable | #Rejected

// is_temporary reports whether sending an order can be tried again after the failure.
is_temporary : (GatewayError) -> Bool = (#Unavailable(..)) { #True() } & (#Rejected(..)) { #False() }

// simulated runs 'body' with a gateway that is unavailable for the first 'outages(id)' attempts at an order, and
// rejects an order without a total. 'body' receives a function that tells how often an order was sent.
simulated = [A, N](outages : (Int) -> Int, body : ((Int) -> Int) <- (..N, #Gateway) -> A) -> A {
	// Workers call the gateway at the same time, so it counts with 'update', which reads and writes in one step. The
	// count is the gateway's own, so it is a 'states.cell' and not a service that 'body' would see.
	states.cell(maps.empty[Int, Int](), (counts, _, update) -> A {
		address = (customer : String) -> String { "the house of " <> customer }
		send = (order : #Order, _address : String) -> () {
			after = update((before) { maps.insert(before, order.id, maps.get_or(before, order.id, 0) + 1) })
			@if(order.total <= 0.0, raise(#Rejected(message = "Nothing to pay.")), ())
			@if(maps.get_or(after, order.id, 0) <= outages(order.id), raise(#Unavailable(order = order.id)), ())
		}
		body((id) { maps.get_or(counts(), id, 0) }) <- (#Gateway(address = address, send = send))
	})
}
