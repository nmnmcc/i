// SPDX-License-Identifier: GPL-3.0-or-later

// A function asks its caller for what it needs. Failure is such a need too.

(#Clock(..), stamp, half)

#Clock = (now = () -> Int)

stamp = (message : String) <- (clock : #Clock) { show(clock.now()) <> " " <> message }

// '@if' evaluates only the value that it chooses.
half = (n : Int) { @if(n % 2 == 0, n / 2, raise("odd number: " <> show(n))) }
