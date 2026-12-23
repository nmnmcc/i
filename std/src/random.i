// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Pseudo-random numbers (SplitMix64). A generator is a value: each function returns a number and the next generator,
// so the same seed always gives the same numbers. These numbers are not suitable for security.

(
	std/arrays,
)
(#Random, seed, next, int, float, shuffle, pick)

--- C#
using System;
using I.Runtime;

public static long Advance(long state) => unchecked(state + (long)0x9E3779B97F4A7C15UL);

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

public static T[] Shuffled<T>(T[] items, long state)
{
    var result = (T[])items.Clone();
    for (var i = result.Length - 1; i > 0; i--)
    {
        state = Advance(state);
        var j = (int)((ulong)Mix(state) % (ulong)(i + 1));
        (result[i], result[j]) = (result[j], result[i]);
    }
    return result;
}

--- i
#Random = (state = Int)

// A generator that starts from a seed.
seed = (value : Int) -> #Random { #Random(state = value) }

// 64 pseudo-random bits, as an Int.
next = (random : #Random) -> (Int, #Random) {
	state = advance(random.state)
	(mix(state), #Random(state = state))
}

// An integer from 'low' up to, but not including, 'high', which must be greater than 'low'.
int = (random : #Random, low : Int, high : Int) -> (Int, #Random) {
	(bits, after) = next(random)
	(below(bits, low, high), after)
}

// A number from 0.0 up to, but not including, 1.0.
float = (random : #Random) -> (Float, #Random) {
	(bits, after) = next(random)
	(unit(bits), after)
}

// The elements in a pseudo-random order.
shuffle = <A>(random : #Random, items : Array(A)) -> (Array(A), #Random) {
	(bits, after) = next(random)
	(shuffled(items, bits), after)
}

// One element of an array, which must not be empty.
pick = <A>(random : #Random, items : Array(A)) -> (A, #Random) {
	(index, after) = int(random, 0, arrays.length(items))
	(arrays.at(items, index), after)
}
