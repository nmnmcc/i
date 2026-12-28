// SPDX-License-Identifier: GPL-3.0-or-later

// What the shop can do in the world: its warehouse, the payment service that it uses, and its mail. 'simulated' stands
// in for all three, and says what happens.

(
	#Shop(..),
	#Declined(..),
	#Unavailable(..),
	ChargeError,
	simulated,
)

// #Shop is the world outside the shop.
#Shop = (
	// reserve sets the goods aside in the warehouse.
	reserve = (goods : String) -> (),
	// release puts reserved goods back.
	release = (goods : String) -> (),
	// charge takes a payment and returns its receipt. A request that was taken before is answered again, without a
	// second payment.
	charge = (request : String, total : Float) <- (#Fail[ChargeError]) -> String,
	// mail sends a mail to the address.
	mail = (address : String, text : String) -> (),
)

// #Declined says that the payment service refuses the payment.
#Declined = ()

// #Unavailable says that the payment service cannot be reached now.
#Unavailable = ()

// ChargeError is what taking a payment can raise.
ChargeError = #Declined | #Unavailable

// simulated runs 'body' with a shop whose payment service cannot be reached the first time, and declines payments over
// 100. It passes what happens to 'action'.
simulated = [A, N](action : (String) -> (), body : () <- (..N, #Shop) -> A) -> A {
	states.cell(0, (_, _, count) -> A {
		body() <- (#Shop(
			reserve = (goods) { action("reserved " <> goods) },
			release = (goods) { action("released " <> goods) },
			charge = (request, total) -> String {
				@if(count((calls) { calls + 1 }) == 1, raise(#Unavailable()), ())
				@if(total > 100.0, raise(#Declined()), ())
				action("charged " <> show(total) <> " for " <> request)
				"receipt-" <> request
			},
			mail = (address, text) { action("mail to " <> address <> ": " <> text) },
		))
	})
}
