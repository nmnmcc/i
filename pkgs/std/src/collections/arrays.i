// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Arrays: values in order, read by their index in constant time. Arrays cannot change, so 'set' and 'append' return a
// new array, which takes time in proportion to its length. An array has no literal: 'of' makes one.
//
//     squares = arrays.init(4, (index) { index * index })
//     arrays.sum(squares) // 14
//
// Unless a function says otherwise, it calls a function that it receives once for each element, in order.

(
	(compare, if, not) = std/core,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
)

(
	of,
	length,
	at,
	init,
	range,
	map,
	filter,
	flat_map,
	fold,
	scan,
	each,
	append,
	concat,
	slice,
	skip,
	reverse,
	set,
	sort_with,
	partition,
	find_index,
	sum,
	sum_float,
	is_empty,
	get,
	first,
	last,
	repeat,
	map_indexed,
	choose,
	fold_back,
	reduce,
	each_indexed,
	find,
	contains,
	exists,
	all,
	count,
	take,
	take_while,
	skip_while,
	sort,
	sort_descending,
	sort_by,
	distinct,
	group_by,
	zip,
	unzip,
	indexed,
	chunks,
	windows,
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

// Whether a loop that calls functions of i is to let other tasks run first, as each function of i that calls itself
// asks when it starts. A cancelled task ends here.
private static bool Due => Scheduler.Preempting && Scheduler.Preempt();

// of returns an array of the arguments, such as 'arrays.of(1, 2, 3)'.
public static ImmutableArray<A> Of<A>(params ImmutableArray<A> items) => items;

// length returns the number of elements.
public static long Length<A>(ImmutableArray<A> items) => items.Length;

// at returns the element at 'index', which counts from 0. An index outside the array stops the program.
public static A At<A>(ImmutableArray<A> items, long index) => items[Index(items.Length, index, "arrays.at")];

// init returns an array of 'count' elements, each made by 'make' from its index, in order. A 'count' below 0 stops the
// program.
public static async ValueTask<ImmutableArray<A>> Init<A>(long count, Func<long, ValueTask<A>> make)
{
    var result = new A[Size(count, "arrays.init")];
    for (var i = 0; i < result.Length; i++)
    {
        if (Due) await Turn.Next;
        result[i] = await make(i);
    }
    return AsImmutableArray(result);
}

// range returns the integers from 'first' up to, but not including, 'last', and none when 'last' is not above 'first'.
public static long[] Range(long first, long last)
{
    // The difference of two numbers that are far apart does not fit a 'long'.
    var result = new long[Size(last > first ? (decimal)last - first : 0, "arrays.range")];
    for (var i = 0; i < result.Length; i++) result[i] = first + i;
    return result;
}

// map returns the results of 'change' for each element, in order.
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

// filter returns the elements that satisfy 'keep', in order.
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

// flat_map returns the arrays that 'expand' makes of each element, joined in order.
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

// fold combines the elements from the first to the last, as in
// 'arrays.fold(prices, 0, (total, price) { total + price })'.
public static async ValueTask<S> Fold<A, S>(ImmutableArray<A> items, S state, Func<S, A, ValueTask<S>> step)
{
    foreach (var item in items)
    {
        if (Due) await Turn.Next;
        state = await step(state, item);
    }
    return state;
}

// scan returns every state of 'fold', from the initial one to the last.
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

// each calls 'action' for each element, in order.
public static async ValueTask Each<A>(ImmutableArray<A> items, Func<A, ValueTask> action)
{
    foreach (var item in items)
    {
        if (Due) await Turn.Next;
        await action(item);
    }
}

// append returns the elements of 'first', and then those of 'second'.
public static ImmutableArray<A> Append<A>(ImmutableArray<A> first, ImmutableArray<A> second)
{
    var result = new A[Size((long)first.Length + second.Length, "arrays.append")];
    first.CopyTo(result, 0);
    second.CopyTo(result, first.Length);
    return AsImmutableArray(result);
}

// concat returns the elements of all the parts, in order.
public static ImmutableArray<A> Concat<A>(ImmutableArray<ImmutableArray<A>> parts)
{
    var result = new List<A>();
    foreach (var part in parts) result.AddRange(part.AsSpan());
    return [.. result];
}

// slice returns up to 'count' elements from the index 'start'. Parts outside the array are left out.
public static ImmutableArray<A> Slice<A>(ImmutableArray<A> items, long start, long count)
{
    var from = (int)Math.Clamp(start, 0, items.Length);
    // What is before the first element counts.
    var inside = Math.Max(count, 0) + Math.Min(start, 0);
    return items[from..(from + (int)Math.Clamp(inside, 0, items.Length - from))];
}

// skip returns the elements after the first 'count', and all of them when 'count' is below 1.
public static ImmutableArray<A> Skip<A>(ImmutableArray<A> items, long count) => items[(int)Math.Clamp(count, 0, items.Length)..];

// reverse returns the elements in the opposite order.
public static ImmutableArray<A> Reverse<A>(ImmutableArray<A> items)
{
    var result = items.ToArray();
    Array.Reverse(result);
    return AsImmutableArray(result);
}

// set returns a copy with 'value' at 'index'. An index outside the array stops the program.
public static ImmutableArray<A> Set<A>(ImmutableArray<A> items, long index, A value) =>
    items.SetItem(Index(items.Length, index, "arrays.set"), value);

// The elements in the order of 'compare' of std/core, which sorting needs no call of an i function for.
public static ImmutableArray<A> Arrange<A>(ImmutableArray<A> items) => ByKeys(items, items, false);

public static ImmutableArray<A> ArrangeDescending<A>(ImmutableArray<A> items) => ByKeys(items, items, true);

// The items in the order of their keys, which are in the same order as the items.
public static ImmutableArray<A> ArrangeByKeys<K, A>(ImmutableArray<K> keys, ImmutableArray<A> items) => ByKeys(keys, items, false);

// The place of each item decides between equal keys, so that equal ones keep their order. Keys that are all numbers, as
// most are, are sorted without 'Order', which is several times as fast.
private static ImmutableArray<A> ByKeys<K, A>(ImmutableArray<K> keys, ImmutableArray<A> items, bool descending)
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

// sort_with returns the elements in the order that 'order' gives, which returns -1, 0, or 1. Equal elements keep their
// order.
public static async ValueTask<ImmutableArray<A>> SortWith<A>(ImmutableArray<A> items, Func<A, A, ValueTask<long>> order)
{
    var sorted = items.ToArray();
    await Merge(items.ToArray(), sorted, 0, items.Length, order);
    return AsImmutableArray(sorted);
}

// The elements without repetitions, in the order in which each first appears.
public static ImmutableArray<A> DropRepeats<A>(ImmutableArray<A> items)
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

// partition returns the elements that satisfy 'keep', and the others. It calls 'keep' once for each element.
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

// find_index returns the index of the first element that satisfies 'wanted', and calls 'wanted' for no element after
// it.
public static async ValueTask<Option<long>> FindIndex<A>(ImmutableArray<A> items, Func<A, ValueTask<bool>> wanted)
{
    for (var i = 0; i < items.Length; i++)
    {
        if (Due) await Turn.Next;
        if (await wanted(items[i])) return new Some<long>(i);
    }
    return new None();
}

// sum returns the sum of the integers, 0 for none. A sum outside the range of Int stops the program.
public static long Sum(ImmutableArray<long> items)
{
    var total = 0L;
    foreach (var item in items) total = checked(total + item);
    return total;
}

// sum_float returns the sum of the numbers, 0.0 for none.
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

private static int Index(int length, long index, string function) =>
    index >= 0 && index < length
        ? (int)index
        : throw new ProgramStoppedException($"{function}: the index {index} is out of range.");

private static int Size(decimal count, string function) =>
    count >= 0 && count <= Array.MaxLength
        ? (int)count
        : throw new ProgramStoppedException($"{function}: an array cannot have {count} elements.");

private sealed class Structural : IEqualityComparer<object>
{
    public new bool Equals(object a, object b) => ReferenceEquals(a, b) || Operations.AreEqual(a, b);
    public int GetHashCode(object value) => Operations.Hash(value).GetHashCode();
}

--- i

// is_empty reports whether the array has no elements.
is_empty = [A](items : Array[A]) -> Bool { length(items) == 0 }

// get returns the element at 'index', which counts from 0, if the array has one.
get = [A](items : Array[A], index : Int) -> Option[A] {
	@if(index >= 0 && index < length(items), #Some(at(items, index)), #None())
}

// first returns the first element, if there is one.
first = [A](items : Array[A]) -> Option[A] { get(items, 0) }

// last returns the last element, if there is one.
last = [A](items : Array[A]) -> Option[A] { get(items, length(items) - 1) }

// repeat returns an array of 'count' copies of 'value'. A 'count' below 0 stops the program.
repeat = [A](value : A, count : Int) -> Array[A] { init(count, (_) { value }) }

// map_indexed is 'map' with the index of each element.
map_indexed = [A, B, N](items : Array[A], change : (Int, A) <- (..N) -> B) -> Array[B] {
	init(length(items), (index) { change(index, at(items, index)) })
}

// choose returns the values that 'pick' finds in the elements, in order.
choose = [A, B, N](items : Array[A], pick : (A) <- (..N) -> Option[B]) -> Array[B] {
	flat_map(items, (item) { options.to_array(pick(item)) })
}

// fold_back combines the elements from the last to the first.
fold_back = [A, S, N](items : Array[A], state : S, step : (S, A) <- (..N) -> S) -> S {
	fold(reverse(items), state, step)
}

// reduce combines the elements with each other, from the first to the last, if there are any.
reduce = [A, N](items : Array[A], step : (A, A) <- (..N) -> A) -> Option[A] {
	@if(is_empty(items), #None(), #Some(fold(skip(items, 1), at(items, 0), step)))
}

// each_indexed calls 'action' with the index and each element, in order.
each_indexed = [A, N](items : Array[A], action : (Int, A) <- (..N) -> ()) -> () {
	each(indexed(items), ((index, item)) { action(index, item) })
}

// find returns the first element that satisfies 'wanted', and calls 'wanted' for no element after it.
find = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Option[A] {
	options.map(find_index(items, wanted), (index) { at(items, index) })
}

// contains reports whether an element equals 'value'.
contains = (items : Array[Any], value : Data) -> Bool {
	exists(items, (item) { item == value })
}

// exists reports whether some element satisfies 'wanted'. It calls 'wanted' for no element after the first that does.
exists = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Bool {
	options.is_some(find_index(items, wanted))
}

// all reports whether every element satisfies 'wanted'. It stops at the first that does not, and is true for no
// elements.
all = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Bool {
	not(exists(items, (item) { not(wanted(item)) }))
}

// count returns the number of elements that satisfy 'wanted'.
count = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Int {
	fold(items, 0, (total, item) { @if(wanted(item), total + 1, total) })
}

// take returns the first 'count' elements, or all of them if there are fewer.
take = [A](items : Array[A], count : Int) -> Array[A] { slice(items, 0, count) }

// take_while returns the elements before the first one that does not satisfy 'keep'.
take_while = [A, N](items : Array[A], keep : (A) <- (..N) -> Bool) -> Array[A] {
	find_index(items, (item) { not(keep(item)) })
	|> (#Some(index)) { take(items, index) }
	 & (#None()) { items }
}

// skip_while returns the elements from the first one that does not satisfy 'drop'.
skip_while = [A, N](items : Array[A], drop : (A) <- (..N) -> Bool) -> Array[A] {
	find_index(items, (item) { not(drop(item)) })
	|> (#Some(index)) { skip(items, index) }
	 & (#None()) { of() }
}

// sort returns the elements in the order of 'compare'. Equal elements keep their order.
sort = [A](items : Array[A & Data]) -> Array[A] { arrange(items) }

// sort_descending returns the elements from the greatest to the least by 'compare'. Equal elements keep their order.
sort_descending = [A](items : Array[A & Data]) -> Array[A] { arrange_descending(items) }

// sort_by returns the elements in the order of their keys. Equal keys keep their order. It calls 'key' once for each
// element.
sort_by = [A, N](items : Array[A], key : (A) <- (..N) -> Data) -> Array[A] {
	arrange_by_keys(map(items, key), items)
}

// distinct returns the elements without those that are equal to an earlier one.
distinct = [A](items : Array[A & Data]) -> Array[A] { drop_repeats(items) }

// group_by returns the elements in groups of equal keys, in the order in which each key first appears. It calls 'key'
// once for each element.
group_by = [A, K, N](items : Array[A], key : (A) <- (..N) -> { K & Data }) -> Array[(K, Array[A])] {
	groups(items, key)
}

// zip returns the pairs of elements at the same index. The longer array is cut off.
zip = [A, B](first : Array[A], second : Array[B]) -> Array[(A, B)] {
	shorter = @if(length(first) < length(second), length(first), length(second))
	init(shorter, (index) { (at(first, index), at(second, index)) })
}

// unzip returns the first parts of the pairs, and the second parts.
unzip = [A, B](pairs : Array[(A, B)]) -> (Array[A], Array[B]) {
	(map(pairs, ((first, _)) { first }), map(pairs, ((_, second)) { second }))
}

// indexed returns each element with its index.
indexed = [A](items : Array[A]) -> Array[(Int, A)] {
	init(length(items), (index) { (index, at(items, index)) })
}

// chunks returns consecutive parts of 'size' elements. The last part can be shorter. A 'size' below 1 stops the
// program.
chunks = [A](items : Array[A], size : Int) -> Array[Array[A]] {
	@if(size > 0, (), panic("arrays.chunks: the size must be positive."))
	rest = @if(length(items) % size == 0, 0, 1)
	init(length(items) / size + rest, (index) { slice(items, index * size, size) })
}

// windows returns every run of 'size' consecutive elements, in order, and none when there are fewer than 'size'
// elements. A 'size' below 1 stops the program.
windows = [A](items : Array[A], size : Int) -> Array[Array[A]] {
	@if(size > 0, (), panic("arrays.windows: the size must be positive."))
	total = length(items) - size + 1
	init(@if(total > 0, total, 0), (index) { slice(items, index, size) })
}

// min returns the least element by 'compare', if there is one, and the first of equal ones.
min = [A](items : Array[A & Data]) -> Option[A] {
	reduce(items, (first, second) { @if(compare(second, first) < 0, second, first) })
}

// max returns the greatest element by 'compare', if there is one, and the first of equal ones.
max = [A](items : Array[A & Data]) -> Option[A] {
	reduce(items, (first, second) { @if(compare(second, first) > 0, second, first) })
}

// min_by returns the first element with the least key, if there is one. It calls 'key' twice for each comparison.
min_by = [A, N](items : Array[A], key : (A) <- (..N) -> Data) -> Option[A] {
	reduce(items, (first, second) { @if(compare(key(second), key(first)) < 0, second, first) })
}

// max_by returns the first element with the greatest key, if there is one. It calls 'key' twice for each comparison.
max_by = [A, N](items : Array[A], key : (A) <- (..N) -> Data) -> Option[A] {
	reduce(items, (first, second) { @if(compare(key(second), key(first)) > 0, second, first) })
}
