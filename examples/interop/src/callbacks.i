// SPDX-License-Identifier: GPL-3.0-or-later

// Regions that call the i functions above them.

(
	#Counter(..),
	quadruple,
	sum,
	repeat,
	greet,
	pick,
	status,
	shout,
	clamped,
	page,
)

// #Counter numbers messages.
#Counter = (
	// next returns the number of the next message.
	next = () -> Int,
)

twice = (n : Int) -> Int { n * 2 }

// A region can also call generic functions, and functions that need services.

first = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Option[A] { arrays.find(items, wanted) }

stamp = (message : String) <- (counter : #Counter) -> String { show(counter.next()) <> " " <> message }

--- csharp pure
using System.Collections.Immutable;
using System.Linq;

// quadruple returns 4 times 'n'.
public static long Quadruple(long n) => I.Twice(I.Twice(n));

// sum returns the sum of the items.
public static long Sum(ImmutableArray<long> items) => items.Sum();

// repeat calls 'action' with each number from 0 to 'count' - 1, in order.
public static void Repeat(long count, System.Action<long> action)
{
    for (var i = 0L; i < count; i++) action(i);
}

private static string Hidden() => "not exported";

// greet returns a greeting for 'name'.
public static string Greet(string name) => $"Hello, {name}!";

// pick returns the first of a few words that has more than three characters.
public static Option<string> Pick() => I.First(["one", "three"], word => word.Length > 3);

// status returns the message that says that the program has started, with its number.
public static string Status([Need] Counter counter) => I.Stamp("started", counter);

--- fsharp pure
open System

// shout returns 'text' in capitals.
let shout (text: string) = text.ToUpperInvariant()

// clamped returns 4 times 'n', kept between 0 and 100.
let clamped (n: int64) = Math.Clamp(I.quadruple n, 0L, 100L)

--- i
// page is a page of HTML.
--- html page
<h1>Hello</h1>
