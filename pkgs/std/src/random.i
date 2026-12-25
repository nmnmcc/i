// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Pseudo-random numbers. A function that draws them needs '#Random'. 'main' receives 'live', a generator that starts from
// a different place in every run; 'seeded' provides one that always gives the same numbers, for tests and for results
// that must be reproducible. These numbers are not suitable for security.
//
//     roll = () { random.int(1, 7) }              // needs '#Random'
//     random.seeded(42, () { arrays.of(roll(), roll()) })  // the same two numbers in every run

(
	std/arrays,
	(to_float) = std/core,
	(cell) = std/states,
)

(
	#Random(..),
	live,
	int,
	float,
	bool,
	shuffle,
	pick,
	seeded,
)

--- C#
using System;
using I.Runtime;
using System.Threading.Tasks;

public static long Advance(long state) => unchecked(state + (long)0x9E3779B97F4A7C15UL);

// The bound has 64 bits without a sign, and 0 stands for 2 to the power of 64.
public static long Drawn(long bound)
{
    var source = Random.Shared;
    if (bound > 0) return source.NextInt64(bound);
    var bits = (source.NextInt64(1L << 32) << 32) | source.NextInt64(1L << 32);
    return bound == 0 ? bits : (long)Math.BigMul((ulong)bits, (ulong)bound, out _);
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

public static async ValueTask<T[]> Shuffled<T>(T[] items, Func<long, ValueTask<long>> below)
{
    var result = (T[])items.Clone();
    for (var i = result.Length - 1; i > 0; i--)
    {
        var j = (int)await below(i + 1);
        (result[i], result[j]) = (result[j], result[i]);
    }
    return result;
}

--- i
// A source of pseudo-random choices. 'below' gives an integer from 0 up to, but not including, its argument, which has 64
// bits without a sign; 0 stands for 2 to the power of 64. Everything else is made of such choices.
#Random = (below = (Int) -> Int)

// The generator of .NET, which every thread can use at the same time.
live = #Random(below = drawn)

// An integer from 'low' up to, but not including, 'high', which must be greater than 'low'.
int = (low : Int, high : Int) <- (random : #Random) -> Int { moved(low, random.below(distance(low, high))) }

// A number from 0.0 up to, but not including, 1.0.
float = () <- (random : #Random) -> Float { to_float(random.below(steps)) / to_float(steps) }

// How many numbers 'float' can give: 2 to the power of 53, below which every integer is a 'Float'.
steps = 9007199254740992

// '#True' or '#False', equally often.
bool = () <- (random : #Random) -> Bool { random.below(2) == 1 }

// The elements in a pseudo-random order.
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
