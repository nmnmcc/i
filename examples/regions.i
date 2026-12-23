// Foreign regions. The public functions of a region are names of the program.

twice = (n : Int) { n * 2 }
greeting = "Hello"

// A region can call generic functions and functions that need services.
first = <A>(a : A, b : A) { a }
#Clock = (now = () -> Int)
stamp = (message : String) <- (clock : #Clock) { show(clock.now()) <> " " <> message }

--- C#
using System.Linq;

public static long Quadruple(long n) => I.Twice(I.Twice(n));
public static long Sum(long[] items) => items.Sum();
public static void Repeat(long times, System.Action<long> body)
{
    for (var i = 0L; i < times; i++) body(i);
}
private static string Hidden() => "not exported";
public static string Greet(string name) => $"Hello, {name}!";

public static string Pick() => I.First("a", "b") + I.First(1L, 2L);
public static string Log([Need] Clock clock) => I.Stamp("started", clock);

--- F#
open System

let shout (text: string) = text.ToUpperInvariant()
let clamped (n: int64) = Math.Clamp(I.quadruple n, 0L, 100L)

--- HTML page
<h1>Hello</h1>

--- i
main = () {
	print(show((quadruple(10), sum([1, 2, 3]), clamped(50))))
	print(shout(greet("i")))
	repeat(2, (i) { print("callback " <> show(i)) })
	print(page)
	print(pick())
	print(log() <- (#Clock(now = () { 9 })))
}
