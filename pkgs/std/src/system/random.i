// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Random numbers. A function that draws them needs '#Random'. 'main' receives 'live', whose numbers nobody can predict, so
// they also make keys and passwords. 'seeded' provides others that are the same in every run, for tests and for results
// that must be reproducible:
//
//     roll = () { random.int(1, 7) }              // needs '#Random'
//     random.seeded(42, () { arrays.of(roll(), roll()) })  // the same two numbers in every run

(
	std/collections/arrays,
	(cell) = std/concurrency/states,
	(to_float) = std/core,
	data = std/data/bytes,
	(csharp) = std/languages,
)

(
	#Random(..),
	live,
	int,
	float,
	bool,
	bytes,
	shuffle,
	pick,
	seeded,
)

--- csharp pure
using System;
using System.Collections.Immutable;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Threading.Tasks;
using I.Runtime;

// What the system has given to this thread, which asks for many bytes at a time because each time costs the same.
[ThreadStatic] private static byte[] given;
[ThreadStatic] private static int left;

private static ulong Bits()
{
    if (left == 0)
    {
        given ??= new byte[1024];
        RandomNumberGenerator.Fill(given);
        left = given.Length;
    }
    left -= sizeof(ulong);
    var place = given.AsSpan(left, sizeof(ulong));
    var bits = MemoryMarshal.Read<ulong>(place);
    // Whoever reads the memory later does not find what has been drawn.
    place.Clear();
    return bits;
}

public static long Advance(long state) => unchecked(state + (long)0x9E3779B97F4A7C15UL);

// The bound has 64 bits without a sign, and 0 stands for 2 to the power of 64. This is the method of Lemire, "Fast Random
// Integer Generation in an Interval": the product of the bits and the bound has the number in its upper half, and the
// lower half tells whether the bits are among the few that would make some numbers more likely than others.
public static long Drawn(long bound, [Need] Foreign foreign)
{
    var numbers = (ulong)bound;
    if (numbers == 0) return (long)Bits();
    var number = Math.BigMul(Bits(), numbers, out var rest);
    if (rest < numbers)
        for (var few = unchecked(0 - numbers) % numbers; rest < few;)
            number = Math.BigMul(Bits(), numbers, out rest);
    return (long)number;
}

// SplitMix64.
public static long Mix(long state)
{
    unchecked
    {
        var z = (ulong)state;
        z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9UL;
        z = (z ^ (z >> 27)) * 0x94D049BB133111EBUL;
        return (long)(z ^ (z >> 31));
    }
}

// The product of the bits, as a fraction of 1, and the bound.
public static long Scaled(long bits, long bound) =>
    bound == 0 ? bits : (long)Math.BigMul((ulong)bits, (ulong)bound, out _);

public static long Distance(long low, long high) =>
    high > low
        ? unchecked(high - low)
        : throw new ProgramStoppedException($"random.int: there is no integer from {low} up to {high}.");

public static long Moved(long low, long distance) => unchecked(low + distance);

public static async ValueTask<ImmutableArray<A>> Shuffled<A>(ImmutableArray<A> items, Func<long, ValueTask<long>> below)
{
    var result = items.ToArray();
    for (var i = result.Length - 1; i > 0; i--)
    {
        var j = (int)await below(i + 1);
        (result[i], result[j]) = (result[j], result[i]);
    }
    return ImmutableCollectionsMarshal.AsImmutableArray(result);
}

--- i
// A source of random choices. 'below' gives an integer from 0 up to, but not including, its argument, which has 64
// bits without a sign; 0 stands for 2 to the power of 64. Everything else is made of such choices.
#Random = (below = (Int) -> Int)

// The generator of the system, which every thread can use at the same time.
live = () <- (foreign : #Foreign) -> #Random { #Random(below = (bound : Int) -> Int { drawn(bound) <- (foreign) }) }

// An integer from 'low' up to, but not including, 'high', which must be greater than 'low'.
int = (low : Int, high : Int) <- (random : #Random) -> Int { moved(low, random.below(distance(low, high))) }

// A number from 0.0 up to, but not including, 1.0.
float = () <- (random : #Random) -> Float { to_float(random.below(steps)) / to_float(steps) }

// How many numbers 'float' can give: 2 to the power of 53, below which every integer is a 'Float'.
steps = 9007199254740992

// '#True' or '#False', equally often.
bool = () <- (random : #Random) -> Bool { random.below(2) == 1 }

// 'count' bytes, such as for a key or a token. 32 of 'live' are enough for any purpose.
bytes = (count : Int) <- (random : #Random) -> data.Bytes { data.from_array(arrays.init(count, (_ : Int) -> Int { random.below(256) })) }

// The elements in a random order.
shuffle = [A](items : Array[A]) <- (random : #Random) -> Array[A] { shuffled(items, random.below) }

// One element of an array, which must not be empty.
pick = [A](items : Array[A]) <- (random : #Random) -> A {
	arrays.is_empty(items)
	|> (#True()) { panic("random.pick: the array is empty.") }
	 & (#False()) { arrays.at(items, random.below(arrays.length(items))) }
}

// Runs 'body' with the generator that starts from 'seed'.
seeded = [A, N](seed : Int, body : () <- (..N, #Random) -> A) -> A {
	cell(seed, (_ : () -> Int, _ : (Int) -> (), update : ((Int) -> Int) -> Int) {
		body() <- (#Random(below = (bound : Int) -> Int {
			scaled(mix(update((state : Int) -> Int { advance(state) })), bound)
		}))
	})
}
