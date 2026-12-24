// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Arrays: values in order, read by their index in constant time. Arrays cannot change, so a function that 'sets' or
// 'appends' returns a new array, which takes time in proportion to its length.

(
	(compare, not) = std/core,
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
	forall,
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

--- C#
using System;
using System.Collections.Generic;
using System.Linq;
using I.Runtime;

// An array of the arguments, such as 'arrays.of(1, 2, 3)'. An array has no literal.
public static T[] Of<T>(params T[] items) => items;

// The number of elements.
public static long Length<T>(T[] items) => items.Length;

// The element at an index, counting from 0. An index outside the array stops the program.
public static T At<T>(T[] items, long index) => items[Index(items.Length, index)];

// An array of 'number' elements, each made from its index.
public static T[] Init<T>(long number, Func<long, T> make)
{
    var result = new T[Size(number)];
    for (var i = 0; i < result.Length; i++) result[i] = make(i);
    return result;
}

// The integers from 'first' up to, but not including, 'last'.
public static long[] Range(long first, long last)
{
    var result = new long[last > first ? Size(checked(last - first)) : 0];
    for (var i = 0; i < result.Length; i++) result[i] = first + i;
    return result;
}

// The results of 'change' for each element, in order.
public static B[] Map<A, B>(A[] items, Func<A, B> change)
{
    var result = new B[items.Length];
    for (var i = 0; i < items.Length; i++) result[i] = change(items[i]);
    return result;
}

// The elements that satisfy 'keep', in order.
public static T[] Filter<T>(T[] items, Func<T, bool> keep)
{
    var result = new List<T>();
    foreach (var item in items)
        if (keep(item)) result.Add(item);
    return result.ToArray();
}

// The arrays that 'expand' makes of each element, joined.
public static B[] FlatMap<A, B>(A[] items, Func<A, B[]> expand)
{
    var result = new List<B>();
    foreach (var item in items) result.AddRange(expand(item));
    return result.ToArray();
}

// Combines the elements from the first to the last, as in 'fold(prices, 0, (total, price) { total + price })'.
public static S Fold<A, S>(A[] items, S state, Func<S, A, S> step)
{
    foreach (var item in items) state = step(state, item);
    return state;
}

// Every state of 'fold', from the initial one to the last.
public static S[] Scan<A, S>(A[] items, S state, Func<S, A, S> step)
{
    var result = new S[items.Length + 1];
    result[0] = state;
    for (var i = 0; i < items.Length; i++) result[i + 1] = step(result[i], items[i]);
    return result;
}

// Calls 'action' for each element, in order.
public static void Each<A>(A[] items, Action<A> action)
{
    foreach (var item in items) action(item);
}

public static T[] Append<T>(T[] first, T[] second)
{
    var result = new T[Size((long)first.Length + second.Length)];
    first.CopyTo(result, 0);
    second.CopyTo(result, first.Length);
    return result;
}

public static T[] Concat<T>(T[][] parts) => parts.SelectMany(part => part).ToArray();

// Up to 'number' elements from the index 'start'. Parts outside the array are left out.
public static T[] Slice<T>(T[] items, long start, long number)
{
    var from = (int)Math.Clamp(start, 0, items.Length);
    var result = new T[(int)Math.Clamp(number, 0, items.Length - from)];
    Array.Copy(items, from, result, 0, result.Length);
    return result;
}

public static T[] Reverse<T>(T[] items)
{
    var result = (T[])items.Clone();
    Array.Reverse(result);
    return result;
}

// A copy with another value at one index. An index outside the array stops the program.
public static T[] Set<T>(T[] items, long index, T value)
{
    var result = (T[])items.Clone();
    result[Index(items.Length, index)] = value;
    return result;
}

// The elements in the order that 'order' gives, which returns -1, 0, or 1. Equal elements keep their order.
public static T[] SortWith<T>(T[] items, Func<T, T, long> order)
{
    var sorted = (T[])items.Clone();
    Merge((T[])items.Clone(), sorted, 0, items.Length, order);
    return sorted;
}

// The elements without repetitions, in the order in which each first appears.
public static T[] Distinct<T>(T[] items)
{
    var seen = new HashSet<object>(new Structural());
    return items.Where(item => seen.Add(item)).ToArray();
}

public static R[] Groups<A, K, R>(A[] items, Func<A, K> key, Func<K, A[], R> make)
{
    var groups = new Dictionary<object, List<A>>(new Structural());
    var keys = new List<K>();
    foreach (var item in items)
    {
        var found = key(item);
        if (!groups.TryGetValue(found, out var group))
        {
            groups.Add(found, group = new List<A>());
            keys.Add(found);
        }
        group.Add(item);
    }
    return keys.Select(k => make(k, groups[k].ToArray())).ToArray();
}

public static R Divide<A, R>(A[] items, Func<A, bool> keep, Func<A[], A[], R> make)
{
    var yes = new List<A>();
    var no = new List<A>();
    foreach (var item in items) (keep(item) ? yes : no).Add(item);
    return make(yes.ToArray(), no.ToArray());
}

public static R Search<T, R>(T[] items, Func<T, bool> wanted, Func<long, R> found, Func<R> missing)
{
    for (var i = 0; i < items.Length; i++)
        if (wanted(items[i])) return found(i);
    return missing();
}

public static long Sum(long[] items)
{
    var total = 0L;
    foreach (var item in items) total = checked(total + item);
    return total;
}

public static double SumFloat(double[] items)
{
    var total = 0.0;
    foreach (var item in items) total += item;
    return total;
}

// A merge sort, which is stable, and which passes on what 'order' raises.
private static void Merge<T>(T[] work, T[] sorted, int from, int to, Func<T, T, long> order)
{
    if (to - from < 2) return;
    var middle = (from + to) / 2;
    Merge(sorted, work, from, middle, order);
    Merge(sorted, work, middle, to, order);
    int left = from, right = middle;
    for (var i = from; i < to; i++)
        sorted[i] = right >= to || left < middle && order(work[left], work[right]) <= 0 ? work[left++] : work[right++];
}

private static int Index(int length, long index) =>
    index >= 0 && index < length ? (int)index : throw new ProgramStoppedException($"Index {index} is out of range.");

private static int Size(long number) =>
    number >= 0 && number <= Array.MaxLength
        ? (int)number
        : throw new ProgramStoppedException($"An array cannot have {number} elements.");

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

// An array of 'number' copies of a value.
repeat = [A](value : A, number : Int) -> Array[A] { init(number, (_ : Int) -> A { value }) }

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

// The index of the first element that satisfies 'wanted'.
find_index = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Option[Int] {
	search(items, wanted, (index : Int) -> Option[Int] { #Some(index) }, () -> Option[Int] { #None() })
}

// The first element that satisfies 'wanted'.
find = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Option[A] {
	find_index(items, wanted) |> (#Some(index)) { #Some(at(items, index)) } & (#None()) { #None() }
}

contains = [A](items : Array[A], value : A) -> Bool {
	exists(items, (item : A) -> Bool { item == value })
}

// Whether some element satisfies 'wanted'.
exists = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Bool {
	find_index(items, wanted) |> (#Some(_)) { #True() } & (#None()) { #False() }
}

// Whether every element satisfies 'wanted'.
forall = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Bool {
	not(exists(items, (item : A) -> Bool { not(wanted(item)) }))
}

// The number of elements that satisfy 'wanted'.
count = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Int {
	fold(items, 0, (total : Int, item : A) -> Int { wanted(item) |> (#True()) { total + 1 } & (#False()) { total } })
}

// The first 'number' elements.
take = [A](items : Array[A], number : Int) -> Array[A] { slice(items, 0, number) }

// The elements after the first 'number'.
skip = [A](items : Array[A], number : Int) -> Array[A] { slice(items, number, length(items)) }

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
sort = [A](items : Array[A]) -> Array[A] { sort_with(items, (a : A, b : A) -> Int { compare(a, b) }) }

sort_descending = [A](items : Array[A]) -> Array[A] {
	sort_with(items, (a : A, b : A) -> Int { compare(b, a) })
}

// The elements in the order of their keys. 'key' is called once for each element.
sort_by = [A, K, N](items : Array[A], key : (A) <- (..N) -> K) -> Array[A] {
	keyed = map(items, (item : A) { (key(item), item) })
	sorted = sort_with(keyed, (a : (K, A), b : (K, A)) -> Int { compare(a.0, b.0) })
	map(sorted, (pair : (K, A)) -> A { pair.1 })
}

// The elements in groups of equal keys, in the order in which each key first appears.
group_by = [A, K, N](items : Array[A], key : (A) <- (..N) -> K) -> Array[(K, Array[A])] {
	groups(items, key, (found : K, group : Array[A]) -> (K, Array[A]) { (found, group) })
}

// The elements that satisfy 'keep', and the others. 'keep' is called once for each element.
partition = [A, N](items : Array[A], keep : (A) <- (..N) -> Bool) -> (Array[A], Array[A]) {
	divide(items, keep, (yes : Array[A], no : Array[A]) -> (Array[A], Array[A]) { (yes, no) })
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
	|> (#True()) { init({ length(items) + size - 1 } / size, (index : Int) { slice(items, index * size, size) }) }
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
min = [A](items : Array[A]) -> Option[A] {
	reduce(items, (a : A, b : A) -> A { compare(b, a) < 0 |> (#True()) { b } & (#False()) { a } })
}

// The greatest element by 'compare', if there is one.
max = [A](items : Array[A]) -> Option[A] {
	reduce(items, (a : A, b : A) -> A { compare(b, a) > 0 |> (#True()) { b } & (#False()) { a } })
}

// The first element with the least key.
min_by = [A, K, N](items : Array[A], key : (A) <- (..N) -> K) -> Option[A] {
	reduce(items, (a : A, b : A) { compare(key(b), key(a)) < 0 |> (#True()) { b } & (#False()) { a } })
}

// The first element with the greatest key.
max_by = [A, K, N](items : Array[A], key : (A) <- (..N) -> K) -> Option[A] {
	reduce(items, (a : A, b : A) { compare(key(b), key(a)) > 0 |> (#True()) { b } & (#False()) { a } })
}
