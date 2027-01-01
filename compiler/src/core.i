// SPDX-License-Identifier: GPL-3.0-or-later

// The core language: what a program is after it has been checked. The command 'i core' writes the reachable
// definitions and the call that runs the program. The native back end works on the same bindings. Each name has one
// definition in the program. Types remain only where a pattern asks about a value at run time.
//
// The core language has a text, so that two front ends can be compared, and a back end can be tested without one. A node
// is written as '(Name part part ...)', with its parts in the order of the definitions below:
//
//     (Call (Place 0 3 7) (Variable "area~shop") (Set 0 (Array (Element (Constant 1)))))
//
// An integer is written in decimal, a float with a decimal point, a string in double quotes, where
// '\\', '\"', '\n', '\r', '\t', and '\u{x}' stand for what they stand for in i. An array is '(Array part ...)', '#None()' is
// 'None', '#Some(x)' is '(Some x)', and a Boolean is 'True' or 'False'. Nodes are separated by one space, and each member of
// 'statements' of a '#Program' starts a line.

(
	#Program(..),
	#Constructor(..),
	#Place(..),
	Key,
	Literal,
	Core,
	#Constant(..),
	#Variable(..),
	#Primitive(..),
	#Set(..),
	Item,
	#Element(..),
	#Field(..),
	#Spread(..),
	#Call(..),
	#Function(..),
	#Branch(..),
	#Block(..),
	Statement,
	#Bind(..),
	#Run(..),
	#Get(..),
	#Provide(..),
	Pattern,
	#Name(..),
	#Ignore(..),
	#Equal(..),
	#Is(..),
	#Keys(..),
	#Part(..),
	Test,
	#Anything(..),
	#Nothing(..),
	#IsInt(..),
	#IsFloat(..),
	#IsString(..),
	#IsBytes(..),
	#IsHandle(..),
	#IsFunction(..),
	#IsData(..),
	#IsLiteral(..),
	#IsArray(..),
	#IsSet(..),
	#AnyOf(..),
	#AllOf(..),
	#Not(..),
	#Named(..),
)

// A #Program evaluates the statements in order and then evaluates 'result'.
// The file numbers in '#Place' index the paths in 'files'.
#Program = (
	files        = Array[String],
	constructors = Array[#Constructor],
	tests        = Array[(String, Test)],
	statements   = Array[Statement],
	result       = Core,
)

// A #Constructor makes values of a nominal type. Its number determines the order
// used by 'compare'. Plain sets use 0. The first six numbers belong to '#True',
// '#False', '#Syntax', '#Foreign', '#Compiler' and '#Fail', in that order.
// 'source' names the function that writes these values for 'show' [5.8].
#Constructor = (number = Int, name = String, source = Option[String])

// A #Place identifies a source file, line and column. Generated code uses file number -1.
#Place = (file = Int, line = Int, column = Int)

// A Key is a zero-based position or a label. Positions precede labels.
// Labels sort by their code units.
Key = Int | String

// A Literal is a number or string in an expression or a pattern.
Literal = Int | Float | String

// Core describes an expression after name resolution and type checking.
Core = #Constant | #Variable | #Primitive | #Set | #Call | #Function | #Block | #Get | #Provide

#Constant = (value = Literal)

#Variable = (name = String)

// A #Primitive names a C symbol declared with '@extern' or a built-in
// operator such as '+' or '<>'. Both can be passed as function values.
#Primitive = (name = String)

// A #Set builds a value with the given constructor. Zero makes a plain set.
#Set = (constructor = Int, items = Array[Item])

// An Item adds a positional element, a labeled field or the keys of another set.
Item = #Element | #Field | #Spread

#Element = (value = Core)
#Field = (label = String, value = Core)

// A #Spread records the keys when they are the same for every possible value.
#Spread = (value = Core, keys = Option[Array[Key]])

// A #Call applies a function to a plain set. A function that takes its
// argument by keys can receive the items directly.
#Call = (place = #Place, function = Core, arguments = #Set)

// A #Function carries a name for traces. The first branch whose pattern
// matches and whose guard holds supplies the result.
#Function = (place = #Place, name = String, branches = Array[#Branch])

// A #Branch binds each service name to the innermost value of the given
// constructor [4.14].
#Branch = (pattern = Pattern, guard = Option[Core], services = Array[(String, Int)], body = Core)

// A #Block introduces a scope. A binding of a single '#Name' to a '#Function'
// is a function definition and can be used before its statement [3.11].
#Block = (statements = Array[Statement], result = Core)

// A Statement evaluates an expression and either matches it against a pattern
// or discards the result.
Statement = #Bind | #Run

#Bind = (pattern = Pattern, value = Core)
#Run = (value = Core)

// A #Get selects an item by position or label.
#Get = (value = Core, key = Key)

// A #Provide evaluates 'value' with the given services in scope.
#Provide = (value = Core, services = #Set)

// A Pattern binds names, ignores a value or tests its contents.
Pattern = #Name | #Ignore | #Equal | #Is | #Keys

#Name = (name = String)
#Ignore = ()
#Equal = (value = Literal)

// An #Is implements a type pattern. The test only needs to distinguish
// the values that can reach this pattern.
#Is = (name = Option[String], test = Test)

// A #Keys pattern matches a constructor and its items [4.16]. Positions come
// first in 'parts', followed by labels. The two rest patterns collect the
// remaining positions and labels. 'others' permits unmatched keys. When
// 'exact' holds, every possible value has the same keys as the pattern.
#Keys = (
	constructor = Int,
	parts       = Array[#Part],
	positions   = Option[Pattern],
	labels      = Option[Pattern],
	others      = Bool,
	exact       = Bool,
)

// A #Part matches one item. A position can have a name that accepts a label.
// Evaluate 'default' only if the item is absent.
#Part = (key = Key, name = Option[String], pattern = Pattern, default = Option[Core])

// A Test is a question about a value.
Test = #Anything | #Nothing | #IsInt | #IsFloat | #IsString | #IsBytes | #IsHandle | #IsFunction | #IsData | #IsLiteral | #IsArray | #IsSet | #AnyOf | #AllOf | #Not | #Named

#Anything = ()
#Nothing = ()
#IsInt = ()
#IsFloat = ()
#IsString = ()
#IsBytes = ()
#IsHandle = ()
#IsFunction = ()

// Neither a function nor anything of the host, in all of its parts [4.1].
#IsData = ()
#IsLiteral = (value = Literal)

// An array, whose elements each pass the test.
#IsArray = (element = Test)

// A set of this constructor with these keys, whose values pass the tests. It can have further positions only if 'positions'
// is a test, which each of them passes, and other labels only if 'labels' is one.
#IsSet = (constructor = Int, keys = Array[(Key, Test)], positions = Option[Test], labels = Option[Test])

#AnyOf = (tests = Array[Test])
#AllOf = (tests = Array[Test])
#Not = (test = Test)

// The test of this name of the program, so that a test can ask about a value of a recursive type.
#Named = (name = String)
