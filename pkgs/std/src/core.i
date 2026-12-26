// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What nearly every program uses: the conditional, values as text, order, and conversion between numbers.

(
	(csharp) = std/languages,
)

(
	if,
	not,
	show,
	compare,
	hash,
	to_float,
	to_int,
	bound,
)

--- csharp pure
using System;
using System.Collections.Generic;
using I.Runtime;
using System.Threading.Tasks;

public static string Show<T>(T value) => global::I.Runtime.Runtime.Show(value);

public static long Ordered(object a, object b) => Order(a, b);

public static long HashOf(object value) => Operations.Hash(value);

public static double ToFloat(long value) => value;

public static long ToInt(double value) => checked((long)value);

// An explicit stack, so that long lists need no deep recursion. Values without parts need none.
private static int Order(object a, object b)
{
    Stack<(object, object)> pending = null;
    while (true)
    {
        var result = 0;
        switch (a, b)
        {
            case (long x, long y): result = x.CompareTo(y); break;
            case (double x, double y): result = x.CompareTo(y); break;
            // An Int is not equal to a Float, so it is before one of the same value.
            case (long x, double y): result = ((double)x).CompareTo(y) is var above and not 0 ? above : -1; break;
            case (double x, long y): result = x.CompareTo((double)y) is var beyond and not 0 ? beyond : 1; break;
            case (string x, string y): result = string.CompareOrdinal(x, y); break;
            // Byte by byte, and then by length, as arrays order.
            case (Bytes x, Bytes y): result = x.Memory.Span.SequenceCompareTo(y.Memory.Span); break;
            case (SetValue x, SetValue y):
                if (x.Shape != y.Shape)
                {
                    result = Rank(x).CompareTo(Rank(y));
                    if (result == 0) result = x.Shape.Positions.CompareTo(y.Shape.Positions);
                    if (result == 0)
                        result = string.CompareOrdinal(string.Join(",", x.Shape.Labels), string.Join(",", y.Shape.Labels));
                }
                if (result == 0 && x.Fields.Length > 0)
                {
                    pending ??= new();
                    for (var i = x.Fields.Length - 1; i >= 0; i--) pending.Push((x.Fields[i], y.Fields[i]));
                }
                break;
            case (object[] x, object[] y):
                // Element by element, and then by length.
                pending ??= new();
                if (x.Length != y.Length) pending.Push(((long)x.Length, (long)y.Length));
                for (var i = Math.Min(x.Length, y.Length) - 1; i >= 0; i--) pending.Push((x[i], y[i]));
                break;
            default: result = Kind(a).CompareTo(Kind(b)); break;
        }
        if (result != 0) return Math.Sign(result);
        if (pending == null || !pending.TryPop(out var next)) return 0;
        (a, b) = next;
    }
}

// The order of values of different kinds.
private static int Kind(object value) => value switch
{
    long or double => 0,
    string => 1,
    Bytes => 2,
    SetValue => 3,
    _ => 4,
};

// '#False' orders before '#True', although '#True' is defined first.
private static int Rank(SetValue value) => value.Shape.ConstructorId switch { 1 => 2, 2 => 1, var id => id };

// A region calls a function that it receives with the services of its own call, so a delegate that it returns keeps
// them.
public static System.Func<A, ValueTask<B>> Bound<A, B>(System.Func<A, ValueTask<B>> function) => value => function(value);

--- i
// '@if(condition, yes, no)' is the value of 'yes' when the condition is true, and of 'no' when it is not. It is a
// macro, so only the chosen expression is evaluated.
if = (condition : #Syntax, yes : #Syntax, no : #Syntax) {
	`{ ~condition |> (#True()) { ~yes } & (#False()) { ~no } }
}

not = (#True()) { #False() } & (#False()) { #True() }

// -1, 0, or 1, as 'a' orders before, equal to, or after 'b'. Numbers order by value and strings by their UTF-16 code
// units. A set orders by constructor, in the order of definition, and then element by element. Values of different kinds
// order as numbers, strings, bytes, sets, and arrays.
compare = (a : Data, b : Data) -> Int { ordered(a, b) }

// A number that equal values share. It is the same in every run.
hash = (value : Data) -> Int { hash_of(value) }

// The region also defines:
// show(value) - the value written as i source text, such as '#Some("a")'. The module of a nominal type can say what is
// written for its values, with a function 'to_source'.
// to_float(value) - the nearest Float.
// to_int(value) - the integer part, rounded toward zero. A value outside the range of Int stops the program.
