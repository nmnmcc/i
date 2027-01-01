// SPDX-License-Identifier: GPL-3.0-or-later

// Changed copies of a syntax tree. A #Change says what becomes of each expression, pattern, and type, and the functions
// here apply it to the direct parts of one node, in the order of the text. A walk calls itself for the parts, and answers
// itself for the nodes that it is about, such as those that bind names.
//
//     // renamed returns the expression with 'x' in place of each variable.
//     renamed = (expr : #Expr) -> #Expr {
//         expr.node
//         |> (#Variable(_)) { #Expr(..expr, node = #Variable(name = "x")) }
//          & (_) { changes.expr(expr, #Change(expr = renamed, pattern = (pattern) { pattern }, type = (type) { type })) }
//     }

(
	(
		#AppliedType,
		#Arrow,
		#Bind,
		#Block,
		#Branch,
		#Call,
		#Constant,
		#Constructed,
		#Default,
		#DifferenceType,
		#Element,
		#Equal,
		#Expr,
		#Field,
		#Function,
		#FunctionType,
		#GenericType,
		#Get,
		#GroupType,
		#Hole,
		#Ignore,
		#InsertedPattern,
		#InsertedType,
		#Instantiate,
		#IntersectionType,
		#Is,
		#Keys,
		#LiteralType,
		#Macro,
		#Name,
		#NamedType,
		#NeedsType,
		#Parameter,
		#ParametersType,
		#Pattern,
		#Primitive,
		#Provide,
		#Quote,
		#Run,
		#Set,
		#SetType,
		#Spread,
		#TypeDefinition,
		#TypeExpr,
		#UnionType,
		#Unquote,
		#Variable,
		Item,
		Statement,
	) = compiler/syntax,
)

(
	#Change(..),
	expr,
	pattern,
	type,
	branch,
	items,
	statement,
	numbered,
)

// A #Change says what becomes of each part of a node.
#Change = [N](
	expr    = (#Expr) <- (..N) -> #Expr,
	pattern = (#Pattern) <- (..N) -> #Pattern,
	type    = (#TypeExpr) <- (..N) -> #TypeExpr,
)

// expr returns the expression with changed parts.
expr = [N](expr : #Expr, change : #Change[(..N)]) -> #Expr {
	node = expr.node
		|> (node : #Constant | #Variable | #Primitive) { node }
		 & (#Set(items = parts)) { #Set(items = items(parts, change)) }
		 & (#Call(function, arguments)) {
			#Call(function = change.expr(function), arguments = items(arguments, change))
		 }
		 & (#Function(parameters, branches)) {
			#Function(parameters = parameters, branches = arrays.map(branches, (part) { branch(part, change) }))
		 }
		 & (#Block(statements, result)) {
			#Block(
				statements = arrays.map(statements, (part) { statement(part, change) }),
				result     = change.expr(result),
			)
		 }
		 & (#Get(value, key)) { #Get(value = change.expr(value), key = key) }
		 & (#Provide(value, services)) { #Provide(value = change.expr(value), services = change.expr(services)) }
		 & (#Instantiate(function, arguments)) {
			#Instantiate(function = change.expr(function), arguments = arrays.map(arguments, change.type))
		 }
		 & (#Quote(template)) { #Quote(template = change.expr(template)) }
		 & (#Unquote(value)) { #Unquote(value = change.expr(value)) }
		 & (#Macro(name, types, arguments)) {
			#Macro(name = name, types = arrays.map(types, change.type), arguments = items(arguments, change))
		 }
	#Expr(..expr, node = node)
}

// items returns the items of a set or a call with changed values.
items = [N](items : Array[Item], change : #Change[(..N)]) -> Array[Item] {
	arrays.map(items, (item) {
		item
		|> (#Element(value)) { #Element(value = change.expr(value)) }
		 & (#Field(label, value)) { #Field(label = label, value = change.expr(value)) }
		 & (#Spread(value)) { #Spread(value = change.expr(value)) }
	})
}

// branch returns the branch with changed parts.
branch = [N](branch : #Branch, change : #Change[(..N)]) -> #Branch {
	#Branch(
		at       = branch.at,
		pattern  = change.pattern(branch.pattern),
		guard    = options.map(branch.guard, change.expr),
		services = arrays.map(branch.services, ((name, type)) { (name, change.type(type)) }),
		result   = options.map(branch.result, change.type),
		body     = change.expr(branch.body),
	)
}

// statement returns the statement with changed parts.
statement = [N](statement : Statement, change : #Change[(..N)]) -> Statement {
	statement
	|> (#TypeDefinition(at, name, parameters, body)) {
		#TypeDefinition(at = at, name = name, parameters = parameters, body = change.type(body))
	}
	 & (#Bind(at, pattern, value)) { #Bind(at = at, pattern = change.pattern(pattern), value = change.expr(value)) }
	 & (#Run(at, value)) { #Run(at = at, value = change.expr(value)) }
}

// pattern returns the pattern with changed parts.
pattern = [N](pattern : #Pattern, change : #Change[(..N)]) -> #Pattern {
	node = pattern.node
		|> (node : #Name | #Ignore | #Equal) { node }
		 & (#Is(name, type)) { #Is(name = name, type = change.type(type)) }
		 & (#Constructed(name, pattern)) { #Constructed(name = name, pattern = change.pattern(pattern)) }
		 & (#Keys(parts, others)) {
			#Keys(
				parts  = arrays.map(parts, ((key, part)) { (key, change.pattern(part)) }),
				others = syntax.map_others(others, change.pattern),
			)
		 }
		 & (#Default(pattern, value)) { #Default(pattern = change.pattern(pattern), value = change.expr(value)) }
		 & (#InsertedPattern(value)) { #InsertedPattern(value = change.expr(value)) }
	#Pattern(..pattern, node = node)
}

// type returns the written type with changed parts.
type = [N](type : #TypeExpr, change : #Change[(..N)]) -> #TypeExpr {
	all = (types : Array[#TypeExpr]) { arrays.map(types, change.type) }
	node = type.node
		|> (node : #LiteralType | #Hole) { node }
		 & (#NamedType(name, arguments)) { #NamedType(name = name, arguments = all(arguments)) }
		 & (#SetType(parts, others)) {
			#SetType(
				parts  = arrays.map(parts, ((key, part)) { (key, change.type(part)) }),
				others = syntax.map_others(others, change.type),
			)
		 }
		 & (#NeedsType(services, variables)) { #NeedsType(services = all(services), variables = variables) }
		 & (#ParametersType(parts, others)) {
			#ParametersType(
				parts  = arrays.map(parts, (part) { #Parameter(..part, type = change.type(part.type)) }),
				others = syntax.map_others(others, change.type),
			)
		 }
		 & (#UnionType(members)) { #UnionType(members = all(members)) }
		 & (#IntersectionType(first, second)) {
			#IntersectionType(first = change.type(first), second = change.type(second))
		 }
		 & (#DifferenceType(first, second)) { #DifferenceType(first = change.type(first), second = change.type(second)) }
		 & (#FunctionType(arrows)) {
			#FunctionType(arrows = arrays.map(arrows, (arrow) {
				#Arrow(
					input     = change.type(arrow.input),
					needs     = all(arrow.needs),
					variables = arrow.variables,
					output    = change.type(arrow.output),
				)
			}))
		 }
		 & (#GenericType(parameters, body)) { #GenericType(parameters = parameters, body = change.type(body)) }
		 & (#AppliedType(body, arguments)) { #AppliedType(body = change.type(body), arguments = all(arguments)) }
		 & (#GroupType(body)) { #GroupType(body = change.type(body)) }
		 & (#InsertedType(value)) { #InsertedType(value = change.expr(value)) }
	#TypeExpr(..type, node = node)
}

// numbered returns the statements with a number of its own for each expression, pattern, and type, counted from 'first',
// and the number after the last one. Macros write the same expression several times, so this comes after them.
numbered = (statements : Array[Statement], first : Int) -> (Array[Statement], Int) {
	states.run(first, () { arrays.map(statements, (one) { statement(one, numbers()) }) })
}

numbers = () -> #Change[(#State[Int])] {
	#Change(
		expr    = (one : #Expr) { expr(#Expr(..one, id = next_number()), numbers()) },
		pattern = (one : #Pattern) { pattern(#Pattern(..one, id = next_number()), numbers()) },
		type    = (one : #TypeExpr) { type(#TypeExpr(..one, id = next_number()), numbers()) },
	)
}

next_number = () <- (count : #State[Int]) -> Int {
	number = count.get()
	count.put(number + 1)
	number
}
