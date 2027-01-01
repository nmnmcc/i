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
	(Option) = std/options,
)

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

// A #Program is evaluated from the first statement to the last, and then 'result' is. 'files' has the paths that a
// '#Place' means by number.
#Program = (
	files        = Array[String],
	constructors = Array[#Constructor],
	tests        = Array[(String, Test)],
	statements   = Array[Statement],
	result       = Core,
)

// A #Constructor makes the values of a nominal type. Its number is its place in the order of definition, by which
// 'compare' orders, and 0 is that of a plain set. These are fixed: 1 is '#True', 2 '#False', 3 '#Syntax', 4 '#Foreign',
// 5 '#Compiler', and 6 '#Fail'. 'source' is the name of the function that says how 'show' writes the values [5.8].
#Constructor = (number = Int, name = String, source = Option[String])

// A #Place is where something is written: the number of a file, or -1 for what the compiler has made, a line, and a column.
#Place = (file = Int, line = Int, column = Int)

// A position, from 0, or a label. Positions order before labels, and labels by their code units.
Key = Int | String

Literal = Int | Float | String

Core = #Constant | #Variable | #Primitive | #Set | #Call | #Function | #Block | #Get | #Provide

#Constant = (value = Literal)

#Variable = (name = String)

// A C symbol from an external declaration, or an operator such as '+', '-', '*', '/', '%', 'negate', '<', '<=', '>', '>=', '==', '!=', and
// '<>'. It is called as any function, and can be used as a value.
#Primitive = (name = String)

// A set that a constructor makes, or a plain one if the number is 0.
#Set = (constructor = Int, items = Array[Item])

Item = #Element | #Field | #Spread

#Element = (value = Core)
#Field = (label = String, value = Core)

// 'keys' are those of the value, if every value that can be there has the same.
#Spread = (value = Core, keys = Option[Array[Key]])

// The arguments are always a plain set. A function whose branches take a set by its keys receives the items without one.
#Call = (place = #Place, function = Core, arguments = #Set)

// 'name' is what a trace shows. The first branch that takes the argument and whose guard holds is evaluated.
#Function = (place = #Place, name = String, branches = Array[#Branch])

// 'services' binds each name to the innermost service that the constructor of this number has made [4.14].
#Branch = (pattern = Pattern, guard = Option[Core], services = Array[(String, Int)], body = Core)

// The statements can use the names that they bind, in the order of Section 3.11: a '#Bind' of a '#Name' to a '#Function' is
// a function definition, which can be used before its statement, and everything else has been computed before.
#Block = (statements = Array[Statement], result = Core)

Statement = #Bind | #Run

#Bind = (pattern = Pattern, value = Core)
#Run = (value = Core)

#Get = (value = Core, key = Key)

// 'value <- services'
#Provide = (value = Core, services = #Set)

Pattern = #Name | #Ignore | #Equal | #Is | #Keys

#Name = (name = String)
#Ignore = ()
#Equal = (value = Literal)

// 'name : T', where 'test' tells the values of 'T' from the others that can be here. '#Anything' asks nothing.
#Is = (name = Option[String], test = Test)

// '#C(...)' or '(...)', which takes sets by their keys as Section 4.16 says. 'parts' has the positions, in order, and then
// the labels, in order. 'positions' binds the further positions as a set, 'labels' the other labels, and 'others' says
// that there can be keys that nothing takes. 'exact' says that every set that can be here has exactly these keys, with
// labels as labels, so that nobody has to look for them.
#Keys = (
	constructor = Int,
	parts       = Array[#Part],
	positions   = Option[Pattern],
	labels      = Option[Pattern],
	others      = Bool,
	exact       = Bool,
)

// 'name' is the name of a position, by which a label can reach it. 'default' is computed if the set has no value here.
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
