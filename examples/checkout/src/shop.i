// SPDX-License-Identifier: GPL-3.0-or-later

// What the shop can do in the world: its warehouse, the payment service that it uses, and its mail. 'simulated' stands in
// for all three, and says what happens.

(
	#Shop(..),
	#Declined(..),
	#Unavailable(..),
	simulated,
)

#Shop = (
	reserve = (String) -> (),
	release = (String) -> (),
	// Takes a payment, and returns its receipt. A request that was taken before is answered again, without a second
	// payment.
	charge = (String, Float) <- (#Fail[#Declined | #Unavailable]) -> String,
	mail   = (String, String) -> (),
)

#Declined = ()
#Unavailable = ()

// Runs 'body' with a shop whose payment service cannot be reached the first time, and declines payments over 100. What
// happens goes to 'say'.
simulated = [A, N](say : (String) -> (), body : () <- (..N, #Shop) -> A) -> A {
	states.cell(0, (_ : () -> Int, _ : (Int) -> (), count : ((Int) -> Int) -> Int) -> A {
		body() <- (#Shop(
			reserve = (goods : String) { say("reserved " <> goods) },
			release = (goods : String) { say("released " <> goods) },
			charge = (request : String, total : Float) <- (fail : #Fail[#Declined | #Unavailable]) -> String {
				@if(count((calls) { calls + 1 }) == 1, fail.raise(#Unavailable()), ())
				@if(total > 100.0, fail.raise(#Declined()), ())
				say("charged " <> show(total) <> " for " <> request)
				"receipt-" <> request
			},
			mail = (address : String, text : String) { say("mail to " <> address <> ": " <> text) },
		))
	})
}
