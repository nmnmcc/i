// SPDX-License-Identifier: GPL-3.0-or-later

// Types of i in regions: a nominal type is a struct, a union is a union of C# 15, and a set without labels is a tuple.

(
	#Circle(..),
	#Square(..),
	Shape,
	area,
	measure,
	scaled,
	largest,
)

#Circle = (radius = Float)
#Square = (side = Float)

// Shape is a shape whose size 'area' can measure.
Shape = #Circle | #Square

--- csharp pure
using System;
using System.Globalization;

// area returns the area of a shape. The compiler of C# reports a case that the switch forgets.
public static double Area(Shape shape) => shape switch
{
    Circle(var radius) => Math.PI * radius * radius,
    Square(var side) => side * side,
};

// measure returns the number at the start of a text such as "2.5 cm", and its unit, if the text has both.
public static Option<(double, string)> Measure(string text)
{
    var space = text.IndexOf(' ');
    return space > 0 && double.TryParse(text[..space], CultureInfo.InvariantCulture, out var number)
        ? new Some<(double, string)>((number, text[(space + 1)..]))
        : new None();
}

--- fsharp pure
open System.Collections.Immutable

// A union of F# stands for the nominal types that its cases name, and 'option' for 'Option'.
type Shape =
    | Circle of radius: float
    | Square of side: float

// scaled returns the shape with its size multiplied by 'factor'.
let scaled shape factor =
    match shape with
    | Circle radius -> Circle(radius * factor)
    | Square side -> Square(side * factor)

// largest returns the largest of the sizes, if there is one.
let largest (sizes: ImmutableArray<float>) = if sizes.IsEmpty then None else Some(Seq.max sizes)
