// SPDX-License-Identifier: GPL-3.0-or-later

// A function asks its caller for what it needs, and its type says what that is. Reading the time is such a need, and so
// are writing to the console and failing. A program can also define services of its own.

(
	#Greeting(..),
	stamp,
	greet,
	half,
)

#Greeting = (word = String)

// Needs '#Clock', because it reads the time.
stamp = (message : String) <- (clock : #Clock) { show(clock.now()) <> " " <> message }

// Needs a service of this program, which the caller provides.
greet = (name : String) <- (greeting : #Greeting) { greeting.word <> ", " <> name <> "!" }

// '@if' evaluates only the value that it chooses. A failure is a need as well.
half = (n : Int) { @if(n % 2 == 0, n / 2, raise("odd number: " <> show(n))) }
