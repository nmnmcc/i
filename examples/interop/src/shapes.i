// SPDX-License-Identifier: GPL-3.0-or-later

// A C function receives a nominal value with the same shape that the code of i uses.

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

// area returns the area of a shape.
area : (Shape) -> Float = @extern("sample_area", pure = #True())
// scaled returns the shape with its size multiplied by the factor.
scaled : (Shape, Float) -> Shape = @extern("sample_scaled", pure = #True())

// measure returns the number at the start of a text such as "2.5 cm", and its unit.
measure = (text : String) -> Option[(Float, String)] {
	strings.index_of(text, " ")
	|> (#None()) { #None() }
	 & (#Some(at)) {
		options.map(strings.parse_float(strings.take(text, at)), (value) { (value, strings.skip(text, at + 1)) })
	 }
}

// largest returns the largest of the sizes, if there is one.
largest = (sizes : Array[Float]) -> Option[Float] { arrays.max(sizes) }
