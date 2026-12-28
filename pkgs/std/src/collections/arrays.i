// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Arrays: values in order, read by their index in constant time. Arrays cannot change, so a function that 'sets' or
// 'appends' returns a new array, which takes time in proportion to its length.

(
	(compare, not) = std/core,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
)

(
	of,
	length,
	is_empty,
	get,
	at,
	first,
	last,
	init,
	repeat,
	range,
	map,
	map_indexed,
	filter,
	choose,
	flat_map,
	fold,
	fold_back,
	scan,
	reduce,
	each,
	each_indexed,
	find,
	find_index,
	contains,
	exists,
	all,
	count,
	append,
	concat,
	slice,
	take,
	skip,
	take_while,
	skip_while,
	reverse,
	set,
	sort,
	sort_by,
	sort_with,
	sort_descending,
	distinct,
	group_by,
	partition,
	zip,
	unzip,
	indexed,
	chunks,
	windows,
	sum,
	sum_float,
	min,
	max,
	min_by,
	max_by,
)

--- csharp pure
using System;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.Linq;
using I.Runtime;
using System.Threading.Tasks;
using static System.Runtime.InteropServices.ImmutableCollectionsMarshal;

// Whether a loop that calls functions of i is to let other tasks run first, as each function of i that calls itself asks
// when it starts. A cancelled task ends here.
private static bool Due => Scheduler.Preempting && Scheduler.Preempt();

// An array of the arguments, such as 'arrays.of(1, 2, 3)'. An array has no literal.
public static ImmutableArray<A> Of<A>(params ImmutableArray<A> items) => items;

// The number of elements.
public static long Length<A>(ImmutableArray<A> items) => items.Length;

// The element at an index, counting from 0. An index outside the array stops the program.
public static A At<A>(ImmutableArray<A> items, long index) => items[Index(items.Length, index)];

// An array of 'count' elements, each made from its index.
public static async ValueTask<ImmutableArray<A>> Init<A>(long count, Func<long, ValueTask<A>> make)
{
    var result = new A[Size(count)];
    for (var i = 0; i < result.Length; i++)
    {
        if (Due) await Turn.Next;
        result[i] = await make(i);
    }
    return AsImmutableArray(result);
}

// The integers from 'first' up to, but not including, 'last'.
public static long[] Range(long first, long last)
{
    var result = new long[last > first ? Size(checked(last - first)) : 0];
    for (var i = 0; i < result.Length; i++) result[i] = first + i;
    return result;
}

// The results of 'change' for each element, in order.
public static async ValueTask<ImmutableArray<B>> Map<A, B>(ImmutableArray<A> items, Func<A, ValueTask<B>> change)
{
    var result = new B[items.Length];
    for (var i = 0; i < items.Length; i++)
    {
        if (Due) await Turn.Next;
        result[i] = await change(items[i]);
    }
    return AsImmutableArray(result);
}

// The elements that satisfy 'keep', in order.
public static async ValueTask<ImmutableArray<A>> Filter<A>(ImmutableArray<A> items, Func<A, ValueTask<bool>> keep)
{
    var result = new List<A>();
    foreach (var item in items)
    {
        if (Due) await Turn.Next;
        if (await keep(item)) result.Add(item);
    }
    return [.. result];
}

// The arrays that 'expand' makes of each element, joined.
public static async ValueTask<ImmutableArray<B>> FlatMap<A, B>(ImmutableArray<A> items, Func<A, ValueTask<ImmutableArray<B>>> expand)
{
    var result = new List<B>();
    foreach (var item in items)
    {
        if (Due) await Turn.Next;
        result.AddRange((await expand(item)).AsSpan());
    }
    return [.. result];
}

// Combines the elements from the first to the last, as in 'fold(prices, 0, (total, price) { total + price })'.
public static async ValueTask<S> Fold<A, S>(ImmutableArray<A> items, S state, Func<S, A, ValueTask<S>> step)
{
    foreach (var item in items)
    {
        if (Due) await Turn.Next;
        state = await step(state, item);
    }
    return state;
}

// Every state of 'fold', from the initial one to the last.
public static async ValueTask<ImmutableArray<S>> Scan<A, S>(ImmutableArray<A> items, S state, Func<S, A, ValueTask<S>> step)
{
    var result = new S[items.Length + 1];
    result[0] = state;
    for (var i = 0; i < items.Length; i++)
    {
        if (Due) await Turn.Next;
        result[i + 1] = await step(result[i], items[i]);
    }
    return AsImmutableArray(result);
}

// Calls 'action' for each element, in order.
public static async ValueTask Each<A>(ImmutableArray<A> items, Func<A, ValueTask> action)
{
    foreach (var item in items)
    {
        if (Due) await Turn.Next;
        await action(item);
    }
}

public static ImmutableArray<A> Append<A>(ImmutableArray<A> first, ImmutableArray<A> second)
{
    var result = new A[Size((long)first.Length + second.Length)];
    first.CopyTo(result, 0);
    second.CopyTo(result, first.Length);
    return AsImmutableArray(result);
}

public static ImmutableArray<A> Concat<A>(ImmutableArray<ImmutableArray<A>> parts)
{
    var result = new List<A>();
    foreach (var part in parts) result.AddRange(part.AsSpan());
    return [.. result];
}

// Up to 'count' elements from the index 'start'. Parts outside the array are left out.
public static ImmutableArray<A> Slice<A>(ImmutableArray<A> items, long start, long count)
{
    var from = (int)Math.Clamp(start, 0, items.Length);
    // What is before the first element counts.
    var inside = Math.Max(count, 0) + Math.Min(start, 0);
    return items[from..(from + (int)Math.Clamp(inside, 0, items.Length - from))];
}

// The elements after the first 'count'.
public static ImmutableArray<A> Skip<A>(ImmutableArray<A> items, long count) => items[(int)Math.Clamp(count, 0, items.Length)..];

public static ImmutableArray<A> Reverse<A>(ImmutableArray<A> items)
{
    var result = items.ToArray();
    Array.Reverse(result);
    return AsImmutableArray(result);
}

// A copy with another value at one index. An index outside the array stops the program.
public static ImmutableArray<A> Set<A>(ImmutableArray<A> items, long index, A value) =>
    items.SetItem(Index(items.Length, index), value);

// The elements in the order of 'compare' of std/core, which sorting needs no call of an i function for.
public static ImmutableArray<A> Sorted<A>(ImmutableArray<A> items) => Arranged(items, items, false);

public static ImmutableArray<A> SortedDescending<A>(ImmutableArray<A> items) => Arranged(items, items, true);

// The items in the order of their keys, which are in the same order as the items.
public static ImmutableArray<A> SortedByKeys<K, A>(ImmutableArray<K> keys, ImmutableArray<A> items) => Arranged(keys, items, false);

// The place of each item decides between equal keys, so that equal ones keep their order. Keys that are all numbers, as
// most are, are sorted without 'Order', which is several times as fast.
private static ImmutableArray<A> Arranged<K, A>(ImmutableArray<K> keys, ImmutableArray<A> items, bool descending)
{
    var result = new A[items.Length];
    if (Numbers(keys) is { } numbers)
    {
        var placed = new (long Key, int Place)[items.Length];
        // '~' reverses the order of all numbers, also of the least, which has no negation.
        for (var i = 0; i < placed.Length; i++) placed[i] = (descending ? ~numbers[i] : numbers[i], i);
        Array.Sort(placed);
        for (var i = 0; i < placed.Length; i++) result[i] = items[placed[i].Place];
    }
    else
    {
        var keyed = new (object Key, A Item)[items.Length];
        for (var i = 0; i < keyed.Length; i++) keyed[i] = (keys[i], items[i]);
        var sign = descending ? -1 : 1;
        MergeSort(keyed.ToArray(), keyed, 0, keyed.Length, sign);
        for (var i = 0; i < keyed.Length; i++) result[i] = keyed[i].Item;
    }
    return AsImmutableArray(result);
}

// A stable merge sort, which reads memory in order: comparing values waits mostly for memory. 'to' and 'from' hold the
// same elements between 'start' and 'end', and the result goes to 'to'.
private static void MergeSort<A>((object Key, A Item)[] from, (object Key, A Item)[] to, int start, int end, int sign)
{
    if (end - start < 2) return;
    var middle = (start + end) / 2;
    MergeSort(to, from, start, middle, sign);
    MergeSort(to, from, middle, end, sign);
    // What is in order already needs no merge.
    if (sign * Operations.Order(from[middle - 1].Key, from[middle].Key) <= 0)
    {
        Array.Copy(from, start, to, start, end - start);
        return;
    }
    for (int at = start, left = start, right = middle; at < end; at++)
        to[at] = right >= end || left < middle && sign * Operations.Order(from[left].Key, from[right].Key) <= 0
            ? from[left++]
            : from[right++];
}

private static long[] Numbers<K>(ImmutableArray<K> keys)
{
    var numbers = new long[keys.Length];
    for (var i = 0; i < numbers.Length; i++)
    {
        if ((object)keys[i] is not long number) return null;
        numbers[i] = number;
    }
    return numbers;
}

// The elements in the order that 'order' gives, which returns -1, 0, or 1. Equal elements keep their order.
public static async ValueTask<ImmutableArray<A>> SortWith<A>(ImmutableArray<A> items, Func<A, A, ValueTask<long>> order)
{
    var sorted = items.ToArray();
    await Merge(items.ToArray(), sorted, 0, items.Length, order);
    return AsImmutableArray(sorted);
}

// The elements without repetitions, in the order in which each first appears.
public static ImmutableArray<A> Different<A>(ImmutableArray<A> items)
{
    var seen = new HashSet<object>(new Structural());
    return items.RemoveAll(item => !seen.Add(item));
}

public static async ValueTask<ImmutableArray<(K, ImmutableArray<A>)>> Groups<A, K>(
    ImmutableArray<A> items, Func<A, ValueTask<K>> key)
{
    var groups = new Dictionary<object, List<A>>(new Structural());
    var keys = new List<K>();
    foreach (var item in items)
    {
        if (Due) await Turn.Next;
        var found = await key(item);
        if (!groups.TryGetValue(found, out var group))
        {
            groups.Add(found, group = new List<A>());
            keys.Add(found);
        }
        group.Add(item);
    }
    return [.. from found in keys select (found, groups[found].ToImmutableArray())];
}

// The elements that satisfy 'keep', and the others. 'keep' is called once for each element.
public static async ValueTask<(ImmutableArray<A>, ImmutableArray<A>)> Partition<A>(
    ImmutableArray<A> items, Func<A, ValueTask<bool>> keep)
{
    var yes = new List<A>();
    var no = new List<A>();
    foreach (var item in items)
    {
        if (Due) await Turn.Next;
        (await keep(item) ? yes : no).Add(item);
    }
    return ([.. yes], [.. no]);
}

// The index of the first element that satisfies 'wanted'.
public static async ValueTask<Option<long>> FindIndex<A>(ImmutableArray<A> items, Func<A, ValueTask<bool>> wanted)
{
    for (var i = 0; i < items.Length; i++)
    {
        if (Due) await Turn.Next;
        if (await wanted(items[i])) return new Some<long>(i);
    }
    return new None();
}

public static long Sum(ImmutableArray<long> items)
{
    var total = 0L;
    foreach (var item in items) total = checked(total + item);
    return total;
}

public static double SumFloat(ImmutableArray<double> items)
{
    var total = 0.0;
    foreach (var item in items) total += item;
    return total;
}

// A merge sort, which is stable, and which passes on what 'order' raises.
private static async ValueTask Merge<A>(A[] work, A[] sorted, int from, int to, Func<A, A, ValueTask<long>> order)
{
    if (to - from < 2) return;
    var middle = (from + to) / 2;
    await Merge(sorted, work, from, middle, order);
    await Merge(sorted, work, middle, to, order);
    int left = from, right = middle;
    for (var i = from; i < to; i++)
    {
        if (Due) await Turn.Next;
        sorted[i] = right >= to || left < middle && await order(work[left], work[right]) <= 0 ? work[left++] : work[right++];
    }
}

private static int Index(int length, long index) =>
    index >= 0 && index < length ? (int)index : throw new ProgramStoppedException($"Index {index} is out of range.");

private static int Size(long count) =>
    count >= 0 && count <= Array.MaxLength
        ? (int)count
        : throw new ProgramStoppedException($"An array cannot have {count} elements.");

private sealed class Structural : IEqualityComparer<object>
{
    public new bool Equals(object a, object b) => ReferenceEquals(a, b) || Operations.AreEqual(a, b);
    public int GetHashCode(object value) => Operations.Hash(value).GetHashCode();
}

--- i

is_empty = [A](items : Array[A]) -> Bool { length(items) == 0 }

// The element at an index, if the array has one.
get = [A](items : Array[A], index : Int) -> Option[A] {
	index >= 0 && index < length(items) |> (#True()) { #Some(at(items, index)) } & (#False()) { #None() }
}

first = [A](items : Array[A]) -> Option[A] { get(items, 0) }

last = [A](items : Array[A]) -> Option[A] { get(items, length(items) - 1) }

// An array of 'count' copies of a value.
repeat = [A](value : A, count : Int) -> Array[A] { init(count, (_ : Int) -> A { value }) }

// Like 'map', with the index of each element.
map_indexed = [A, B, N](items : Array[A], change : (Int, A) <- (..N) -> B) -> Array[B] {
	init(length(items), (index : Int) { change(index, at(items, index)) })
}

// The values that 'pick' finds, in order.
choose = [A, B, N](items : Array[A], pick : (A) <- (..N) -> Option[B]) -> Array[B] {
	flat_map(items, (item : A) {
		pick(item) |> (#Some(value)) { of(value) } & (#None()) { of() }
	})
}

// Combines the elements from the last to the first.
fold_back = [A, S, N](items : Array[A], state : S, step : (S, A) <- (..N) -> S) -> S {
	fold(reverse(items), state, step)
}

// Combines the elements with each other, if there are any.
reduce = [A, N](items : Array[A], step : (A, A) <- (..N) -> A) -> Option[A] {
	length(items) == 0 |> (#True()) { #None() } & (#False()) { #Some(fold(skip(items, 1), at(items, 0), step)) }
}

each_indexed = [A, N](items : Array[A], action : (Int, A) <- (..N) -> ()) -> () {
	each(indexed(items), (pair : (Int, A)) { action(pair.0, pair.1) })
}

// The first element that satisfies 'wanted'.
find = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Option[A] {
	find_index(items, wanted) |> (#Some(index)) { #Some(at(items, index)) } & (#None()) { #None() }
}

contains = (items : Array[Any], value : Data) -> Bool {
	exists(items, (item : Any) -> Bool { item == value })
}

// Whether some element satisfies 'wanted'.
exists = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Bool {
	find_index(items, wanted) |> (#Some(_)) { #True() } & (#None()) { #False() }
}

// Whether every element satisfies 'wanted'.
all = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Bool {
	not(exists(items, (item : A) -> Bool { not(wanted(item)) }))
}

// The number of elements that satisfy 'wanted'.
count = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Int {
	fold(items, 0, (total : Int, item : A) -> Int { wanted(item) |> (#True()) { total + 1 } & (#False()) { total } })
}

// The first 'count' elements.
take = [A](items : Array[A], count : Int) -> Array[A] { slice(items, 0, count) }

// The elements before the first one that does not satisfy 'keep'.
take_while = [A, N](items : Array[A], keep : (A) <- (..N) -> Bool) -> Array[A] {
	find_index(items, (item : A) -> Bool { not(keep(item)) })
	|> (#Some(index)) { take(items, index) }
	 & (#None()) { items }
}

// The elements from the first one that does not satisfy 'drop'.
skip_while = [A, N](items : Array[A], drop : (A) <- (..N) -> Bool) -> Array[A] {
	find_index(items, (item : A) -> Bool { not(drop(item)) })
	|> (#Some(index)) { skip(items, index) }
	 & (#None()) { of() }
}

// The elements in the order of 'compare'. Equal elements keep their order.
sort = [A](items : Array[A & Data]) -> Array[A] { sorted(items) }

sort_descending = [A](items : Array[A & Data]) -> Array[A] { sorted_descending(items) }

// The elements in the order of their keys. 'key' is called once for each element.
sort_by = [A, N](items : Array[A], key : (A) <- (..N) -> Data) -> Array[A] {
	sorted_by_keys(map(items, key), items)
}

// The elements without those that are equal to an earlier one.
distinct = [A](items : Array[A & Data]) -> Array[A] { different(items) }

// The elements in groups of equal keys, in the order in which each key first appears.
group_by = [A, K, N](items : Array[A], key : (A) <- (..N) -> { K & Data }) -> Array[(K, Array[A])] {
	groups(items, key)
}

// The pairs of elements at the same index. The longer array is cut off.
zip = [A, B](first : Array[A], second : Array[B]) -> Array[(A, B)] {
	shorter = length(first) < length(second) |> (#True()) { length(first) } & (#False()) { length(second) }
	init(shorter, (index : Int) { (at(first, index), at(second, index)) })
}

unzip = [A, B](pairs : Array[(A, B)]) -> (Array[A], Array[B]) {
	(map(pairs, (pair : (A, B)) -> A { pair.0 }), map(pairs, (pair : (A, B)) -> B { pair.1 }))
}

// Each element with its index.
indexed = [A](items : Array[A]) -> Array[(Int, A)] {
	init(length(items), (index : Int) { (index, at(items, index)) })
}

// Consecutive parts of 'size' elements. The last part can be shorter. 'size' must be positive.
chunks = [A](items : Array[A], size : Int) -> Array[Array[A]] {
	size > 0
	|> (#True()) {
		rest = length(items) % size == 0 |> (#True()) { 0 } & (#False()) { 1 }
		init(length(items) / size + rest, (index : Int) { slice(items, index * size, size) })
	}
	 & (#False()) { panic("arrays.chunks: the size must be positive.") }
}

// Every run of 'size' consecutive elements. 'size' must be positive.
windows = [A](items : Array[A], size : Int) -> Array[Array[A]] {
	size > 0
	|> (#True()) {
		number = length(items) - size + 1
		init(number > 0 |> (#True()) { number } & (#False()) { 0 }, (index : Int) { slice(items, index, size) })
	}
	 & (#False()) { panic("arrays.windows: the size must be positive.") }
}

// The least element by 'compare', if there is one.
min = [A](items : Array[A & Data]) -> Option[A] {
	reduce(items, (first : A & Data, second : A & Data) { compare(second, first) < 0 |> (#True()) { second } & (#False()) { first } })
}

// The greatest element by 'compare', if there is one.
max = [A](items : Array[A & Data]) -> Option[A] {
	reduce(items, (first : A & Data, second : A & Data) { compare(second, first) > 0 |> (#True()) { second } & (#False()) { first } })
}

// The first element with the least key.
min_by = [A, N](items : Array[A], key : (A) <- (..N) -> Data) -> Option[A] {
	reduce(items, (first : A, second : A) { compare(key(second), key(first)) < 0 |> (#True()) { second } & (#False()) { first } })
}

// The first element with the greatest key.
max_by = [A, N](items : Array[A], key : (A) <- (..N) -> Data) -> Option[A] {
	reduce(items, (first : A, second : A) { compare(key(second), key(first)) > 0 |> (#True()) { second } & (#False()) { first } })
}
