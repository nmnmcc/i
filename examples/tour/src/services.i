// SPDX-License-Identifier: GPL-3.0-or-later

// A function asks its caller for what it needs, and its type says what that is. Reading the time is such a need, and so
// are writing to the console and failing. A program can also define services of its own.

(
	#User(..),
	#OddNumber(..),
	stamp,
	greet,
	half,
)

// #User is who runs the program, a service of this program.
#User = (
	// name returns the name of the user.
	name = () -> String,
)

// #OddNumber says that a number cannot be halved, because it is odd.
#OddNumber = (number = Int)

// stamp returns 'message' after the time of the clock, in milliseconds. It needs '#Clock', because it reads the time.
stamp = (message : String) <- (clock : #Clock) -> String { show(clock.now()) <> " " <> message }

// greet greets the user. It needs '#User', which its caller provides.
greet = () <- (user : #User) -> String { "Hello, " <> user.name() <> "!" }

// half returns half of 'n', and raises '#OddNumber' if 'n' is odd. A failure is a need as well.
half = (n : Int) -> Int {
	// '@if' evaluates only the value that it chooses.
	@if(n % 2 == 0, n / 2, raise(#OddNumber(number = n)))
}
