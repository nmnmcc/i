// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Pseudo-random numbers. A function that draws them needs '#Random'. 'main' receives a generator that starts from a
// different place in every run; 'seeded' provides one that always gives the same numbers, for tests and for results
// that must be reproducible. These numbers are not suitable for security.
//
//     roll = () { random.int(1, 7) }              // needs '#Random'
//     random.seeded(42, () { arrays.of(roll(), roll()) })  // the same two numbers in every run

(
	std/arrays,
	(cell) = std/states,
)

(
	#Random(..),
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

public static long Below(long bits, long low, long high) =>
    high > low
        ? unchecked(low + (long)((ulong)bits % (ulong)(high - low)))
        : throw new ProgramStoppedException($"random.int: there is no integer from {low} up to {high}.");

public static double Unit(long bits) => ((ulong)bits >> 11) * (1.0 / (1UL << 53));

public static async ValueTask<T[]> Shuffled<T>(T[] items, Func<ValueTask<long>> next)
{
    var result = (T[])items.Clone();
    for (var i = result.Length - 1; i > 0; i--)
    {
        var j = (int)((ulong)await next() % (ulong)(i + 1));
        (result[i], result[j]) = (result[j], result[i]);
    }
    return result;
}

--- i
// A source of 64 pseudo-random bits at a time.
#Random = (next = () -> Int)

// An integer from 'low' up to, but not including, 'high', which must be greater than 'low'.
int = (low : Int, high : Int) <- (random : #Random) -> Int { below(random.next(), low, high) }

// A number from 0.0 up to, but not including, 1.0.
float = () <- (random : #Random) -> Float { unit(random.next()) }

// '#True' or '#False', equally often.
bool = () <- (random : #Random) -> Bool { below(random.next(), 0, 2) == 1 }

// The elements in a pseudo-random order.
shuffle = [A](items : Array[A]) <- (random : #Random) -> Array[A] { shuffled(items, random.next) }

// One element of an array, which must not be empty.
pick = [A](items : Array[A]) <- (random : #Random) -> A {
	arrays.is_empty(items)
	|> (#True()) { panic("random.pick: the array is empty.") }
	 & (#False()) { arrays.at(items, below(random.next(), 0, arrays.length(items))) }
}

// Runs 'body' with the generator that starts from 'seed'.
seeded = [A, N](seed : Int, body : () <- (..N, #Random) -> A) -> A {
	cell(seed, (_ : () -> Int, _ : (Int) -> (), update : ((Int) -> Int) -> Int) {
		body() <- (#Random(next = () -> Int { mix(update((state : Int) -> Int { advance(state) })) }))
	})
}
