// SPDX-License-Identifier: GPL-3.0-or-later

// Regions that call the i functions above them.

(
	#Clock(..),
	quadruple,
	sum,
	repeat,
	greet,
	pick,
	log,
	shout,
	clamped,
	page,
)

twice = (n : Int) { n * 2 }

// A region can also call generic functions, and functions that need services.
first = [A](a : A, _b : A) { a }
#Clock = (now = () -> Int)
stamp = (message : String) <- (clock : #Clock) { show(clock.now()) <> " " <> message }

--- csharp pure
using System.Collections.Immutable;
using System.Linq;

public static long Quadruple(long n) => I.Twice(I.Twice(n));
public static long Sum(ImmutableArray<long> items) => items.Sum();
public static void Repeat(long times, System.Action<long> body)
{
    for (var i = 0L; i < times; i++) body(i);
}
private static string Hidden() => "not exported";
public static string Greet(string name) => $"Hello, {name}!";

public static string Pick() => I.First("a", "b") + I.First(1L, 2L);
public static string Log([Need] Clock clock) => I.Stamp("started", clock);

--- fsharp pure
open System

let shout (text: string) = text.ToUpperInvariant()
let clamped (n: int64) = Math.Clamp(I.quadruple n, 0L, 100L)

--- html page
<h1>Hello</h1>
