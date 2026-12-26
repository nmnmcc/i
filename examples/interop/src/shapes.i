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
Shape = #Circle | #Square

--- csharp pure
using System;
using System.Globalization;

// The compiler of C# reports a case that the switch forgets.
public static double Area(Shape shape) => shape switch
{
    Circle(var radius) => Math.PI * radius * radius,
    Square(var side) => side * side,
};

// The number at the start of a text such as "2.5 cm", and its unit, if there is one.
public static Option<(double, string)> Measure(string text)
{
    var space = text.IndexOf(' ');
    return space > 0 && double.TryParse(text[..space], CultureInfo.InvariantCulture, out var number)
        ? new Some<(double, string)>((number, text[(space + 1)..]))
        : new None();
}

--- fsharp pure
// A union of F# stands for the nominal types that its cases name, and 'option' for 'Option'.
type Shape =
    | Circle of radius: float
    | Square of side: float

let scaled shape factor =
    match shape with
    | Circle radius -> Circle(radius * factor)
    | Square side -> Square(side * factor)

let largest (sizes: float[]) = if Array.isEmpty sizes then None else Some(Array.max sizes)
