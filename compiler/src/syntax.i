// SPDX-License-Identifier: GPL-3.0-or-later

// The syntax tree: what the parser reads, what macros see as '#Syntax' (Section 7.2 of SPEC.md), and what the checker
// checks. Every expression, pattern, and type has its place and its node. What the shorthand of Section 3.9 stands for is
// written out, so no operator is left: 'a + b' is a call of '+'. A name that starts with '%' is one of the language itself,
// which no definition can hide, such as '%True' and '%neg'.

(
	(#Place, Key, Literal) = compiler/core,
	std/collections/sets,
)

(
	#Place(..),
	Key,
	Literal,
	#Expr(..),
	Node,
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
	#Get(..),
	#Provide(..),
	#Instantiate(..),
	#Quote(..),
	#Unquote(..),
	#Macro(..),
	#Pattern(..),
	PatternNode,
	#Name(..),
	#Ignore(..),
	#Is(..),
	#Equal(..),
	#Constructed(..),
	#Keys(..),
	#Default(..),
	#InsertedPattern(..),
	#Others(..),
	#TypeExpr(..),
	TypeNode,
	#NamedType(..),
	#LiteralType(..),
	#SetType(..),
	#NeedsType(..),
	#ParametersType(..),
	#Parameter(..),
	#UnionType(..),
	#IntersectionType(..),
	#DifferenceType(..),
	#FunctionType(..),
	#Arrow(..),
	#GenericType(..),
	#AppliedType(..),
	#GroupType(..),
	#Hole(..),
	#InsertedType(..),
	Statement,
	#TypeDefinition(..),
	#Bind(..),
	#Run(..),
	#Import(..),
	#Export(..),
	#SourceFile(..),
	Names,
	expr,
	pattern,
	type,
	order,
	is_nominal,
	parameter_name,
	statement_place,
	expr_start,
	pattern_start,
	no_others,
	has_no_others,
	map_others,
	others_parts,
	type_parts,
	need_variables,
	type_names,
	type_insertions,
	places_of_names,
	names,
	pattern_insertions,
	defaults,
	children,
	uses,
	free,
)

// ---- Expressions ----

// An #Expr is an expression [3.5]. 'id' tells two expressions of a module apart after 'numbered', also where a macro has
// written the same one twice. It is 0 before that, and so is the one of a pattern and a type.
#Expr = (at = #Place, id = Int, node = Node)

// Node is what an expression says. The nodes that 'compiler/core' has as well mean the same there.
Node = #Constant | #Variable | #Primitive | #Set | #Call | #Function | #Block | #Get | #Provide | #Instantiate | #Quote | #Unquote | #Macro

#Constant = (value = Literal)
#Variable = (name = String)

// '#Primitive(name)', a function of the runtime.
#Primitive = (name = String)

#Set = (items = Array[Item])

Item = #Element | #Field | #Spread

#Element = (value = #Expr)
#Field = (label = String, value = #Expr)
#Spread = (value = #Expr)

// The arguments are those of a set at the place of the call, which is that of its '(' or its operator.
#Call = (function = #Expr, arguments = Array[Item])

#Function = (parameters = Array[String], branches = Array[#Branch])

// 'pattern' is always '#Keys', and 'body' is a '#Block'.
#Branch = (
	at       = #Place,
	pattern  = #Pattern,
	guard    = Option[#Expr],
	services = Array[(String, #TypeExpr)],
	result   = Option[#TypeExpr],
	body     = #Expr,
)

#Block = (statements = Array[Statement], result = #Expr)

#Get = (value = #Expr, key = Key)

// 'value <- services'
#Provide = (value = #Expr, services = #Expr)

// A generic function with type arguments, such as 'map[Int, String]' [4.10].
#Instantiate = (function = #Expr, arguments = Array[#TypeExpr])

// A template, and an insertion into one [7.2].
#Quote = (template = #Expr)
#Unquote = (value = #Expr)

// A call that the compiler makes [7.1]. 'name' can be that of a module, a '.', and a name. No item is a '#Spread'.
#Macro = (name = String, types = Array[#TypeExpr], arguments = Array[Item])

// ---- Patterns ----

// A #Pattern is a pattern.
#Pattern = (at = #Place, id = Int, node = PatternNode)

// PatternNode is what a pattern says.
PatternNode = #Name | #Ignore | #Is | #Equal | #Constructed | #Keys | #Default | #InsertedPattern

#Name = (name = String)
#Ignore = ()

// 'name : T' or '_ : T'
#Is = (name = Option[String], type = #TypeExpr)

#Equal = (value = Literal)

// '#C(...)', where 'pattern' is always '#Keys'.
#Constructed = (name = String, pattern = #Pattern)

#Keys = (parts = Array[(Key, #Pattern)], others = #Others[#Pattern])

// A pattern with the value that it takes when its key is not there [4.16]. Its place is that of the '='.
#Default = (pattern = #Pattern, value = #Expr)

// An insertion into a pattern of a template [7.2].
#InsertedPattern = (value = #Expr)

// #Others is what a set pattern or a set type says about the keys that its parts leave [3.8]: '..', that there can be any,
// '..x', the further positions, and '.. = x', the other labels.
#Others = [A](open = Bool, positions = Option[A], labels = Option[A])

// ---- Types ----

// A #TypeExpr is a type as it is written.
#TypeExpr = (at = #Place, id = Int, node = TypeNode)

// TypeNode is what a written type says.
TypeNode = #NamedType | #LiteralType | #SetType | #NeedsType | #ParametersType | #UnionType | #IntersectionType | #DifferenceType | #FunctionType | #GenericType | #AppliedType | #GroupType | #Hole | #InsertedType

#NamedType = (name = String, arguments = Array[#TypeExpr])

// The type of one value, written as that value [4.1].
#LiteralType = (value = Literal)

#SetType = (parts = Array[(Key, #TypeExpr)], others = #Others[#TypeExpr])

// A list of needs that is not a set type, such as '(..N, #Timer)': only an argument for a parameter for needs can be
// written this way [4.6].
#NeedsType = (services = Array[#TypeExpr], variables = Array[String])

// The input of a function type that names parameters or leaves them out [4.16].
#ParametersType = (parts = Array[#Parameter], others = #Others[#TypeExpr])
#Parameter = (key = Key, name = Option[String], is_optional = Bool, type = #TypeExpr)

#UnionType = (members = Array[#TypeExpr])

// 'A & B' and 'A - B'
#IntersectionType = (first = #TypeExpr, second = #TypeExpr)
#DifferenceType = (first = #TypeExpr, second = #TypeExpr)

#FunctionType = (arrows = Array[#Arrow])

// 'variables' are the names that stand after '..' among the needs.
#Arrow = (input = #TypeExpr, needs = Array[#TypeExpr], variables = Array[String], output = #TypeExpr)

// A type with parameters, '[A, B] T'. A name can stand for it, as for any type [4.2].
#GenericType = (parameters = Array[String], body = #TypeExpr)

// Type arguments for a type that is written in place, such as '{ [A] (A, A) }[Int]'. Those for a name are part of
// '#NamedType'.
#AppliedType = (body = #TypeExpr, arguments = Array[#TypeExpr])

// '{ T }'
#GroupType = (body = #TypeExpr)

// '_' among the type arguments of a function: the parameter is left to be determined [4.10].
#Hole = ()

// An insertion into a type of a template [7.2].
#InsertedType = (value = #Expr)

// ---- Statements and files ----

// Statement is a statement of a block or a file [3.7].
Statement = #TypeDefinition | #Bind | #Run

#TypeDefinition = (at = #Place, name = String, parameters = Array[String], body = #TypeExpr)
#Bind = (at = #Place, pattern = #Pattern, value = #Expr)
#Run = (at = #Place, value = #Expr)

// An #Import is one item of the imports of a module [3.14]. 'at' is the place of the item, and 'path_at' that of the path in
// it. 'names' are the exports that are also used without the name of the module.
#Import = (at = #Place, path_at = #Place, alias = Option[String], names = Array[(#Place, String)], path = String)

// An #Export is one item of the exports of a module [3.14]. 'constructor' says that '(..)' follows the name.
#Export = (at = #Place, name = String, constructor = Bool)

// A #SourceFile is what a file says.
#SourceFile = (imports = Array[#Import], exports = Array[#Export], statements = Array[Statement])

// ---- Making nodes ----

// expr returns the expression with the node.
expr = (at : #Place, node : Node) -> #Expr { #Expr(at = at, id = 0, node = node) }

// pattern returns the pattern with the node.
pattern = (at : #Place, node : PatternNode) -> #Pattern { #Pattern(at = at, id = 0, node = node) }

// type returns the written type with the node.
type = (at : #Place, node : TypeNode) -> #TypeExpr { #TypeExpr(at = at, id = 0, node = node) }

// ---- Places ----

// order returns a value by which 'compare' orders places as the text does.
order = (at : #Place) -> (Int, Int, Int) { (at.file, at.line, at.column) }

earlier = (first : #Place, second : #Place) -> #Place { @if(compare(order(second), order(first)) < 0, second, first) }

// statement_place returns the place of a statement.
statement_place : (Statement) -> #Place = (statement) { statement.at }

// expr_start returns the place of the first token of an expression. That of a call or an operator is in the middle of it.
expr_start = (expr : #Expr) -> #Place {
	expr.node
	|> (#Call(function, arguments)) {
		arrays.first(arguments)
		|> (#Some(first : #Element | #Spread)) { earlier(expr_start(function), expr_start(first.value)) }
		 & (_) { expr_start(function) }
	}
	 & (node : #Get | #Provide) { expr_start(node.value) }
	 & (#Instantiate(function, ..)) { expr_start(function) }
	 & (_) { expr.at }
}

// pattern_start returns the place of the first token of a pattern. That of one with a default is its '='.
pattern_start = (pattern : #Pattern) -> #Place {
	pattern.node |> (#Default(pattern, ..)) { pattern_start(pattern) } & (_) { pattern.at }
}

// ---- Names ----

// Names is a set of names.
Names = sets.#Set[String]

// is_nominal reports whether the name denotes a nominal type and its constructor [4.2].
is_nominal = (name : String) -> Bool { strings.starts_with(name, "#") }

// parameter_name returns the name of the parameter that a pattern or a service binds: '_port' is the parameter 'port',
// which the function does not use [3.10].
parameter_name = (name : String) -> String {
	@if(strings.length(name) > 1 && strings.starts_with(name, "_"), strings.skip(name, 1), name)
}

// places_of_names returns the names that a pattern binds, each with its place.
places_of_names = (pattern : #Pattern) -> Array[(#Place, String)] {
	pattern.node
	|> (#Name(name)) { arrays.of((pattern.at, name)) }
	 & (#Is(name, ..)) { options.to_array(name) |> arrays.map((name) { (pattern.at, name) }) }
	 & (_) { arrays.flat_map(pattern_parts(pattern), places_of_names) }
}

// names returns the names that a pattern binds.
names = (pattern : #Pattern) -> Array[String] { arrays.map(places_of_names(pattern), ((_, name)) { name }) }

// ---- The keys that a set leaves ----

// no_others says that there are no other keys.
no_others : #Others[Never] = #Others(open = #False(), positions = #None(), labels = #None())

// has_no_others reports whether there are no other keys.
has_no_others = (others : #Others[Any]) -> Bool {
	not(others.open) && options.is_none(others.positions) && options.is_none(others.labels)
}

// map_others returns the same keys with what 'change' makes of what they have.
map_others = [A, B, N](others : #Others[A], change : (A) <- (..N) -> B) -> #Others[B] {
	#Others(
		open      = others.open,
		positions = options.map(others.positions, change),
		labels    = options.map(others.labels, change),
	)
}

// others_parts returns what the other keys have: of the positions, and of the labels.
others_parts = [A](others : #Others[A]) -> Array[A] {
	arrays.append(options.to_array(others.positions), options.to_array(others.labels))
}

// ---- The parts of a node ----

with_others = [A](parts : Array[(Key, A)], others : #Others[A]) -> Array[A] {
	arrays.append(arrays.map(parts, ((_, part)) { part }), others_parts(others))
}

pattern_parts = (pattern : #Pattern) -> Array[#Pattern] {
	pattern.node
	|> (#Constructed(pattern, ..)) { arrays.of(pattern) }
	 & (#Default(pattern, ..)) { arrays.of(pattern) }
	 & (#Keys(parts, others)) { with_others(parts, others) }
	 & (_ : #Name | #Ignore | #Is | #Equal | #InsertedPattern) { arrays.of() }
}

// type_parts returns the types that a type is written with, without regard to scope.
type_parts = (type : #TypeExpr) -> Array[#TypeExpr] {
	type.node
	|> (#NamedType(arguments, ..)) { arguments }
	 & (#UnionType(members)) { members }
	 & (#NeedsType(services, ..)) { services }
	 & (node : #IntersectionType | #DifferenceType) { arrays.of(node.first, node.second) }
	 & (#SetType(parts, others)) { with_others(parts, others) }
	 & (#ParametersType(parts, others)) { arrays.append(arrays.map(parts, (part) { part.type }), others_parts(others)) }
	 & (#FunctionType(arrows)) {
		arrays.flat_map(arrows, (arrow) { arrays.append(arrays.of(arrow.input, arrow.output), arrow.needs) })
	 }
	 & (node : #GenericType | #GroupType) { arrays.of(node.body) }
	 & (#AppliedType(body, arguments)) { arrays.append(arrays.of(body), arguments) }
	 & (_ : #LiteralType | #Hole | #InsertedType) { arrays.of() }
}

// need_variables returns the names that stand after '..' in the needs of a type, but not in those of its parts.
need_variables = (type : #TypeExpr) -> Array[String] {
	type.node
	|> (#NeedsType(variables, ..)) { variables }
	 & (#FunctionType(arrows)) { arrays.flat_map(arrows, (arrow) { arrow.variables }) }
	 & (_) { arrays.of() }
}

// type_names returns the names of other types that a type mentions.
type_names = (type : #TypeExpr) -> Names {
	inner = arrays.fold(type_parts(type), sets.empty(), (found, part) { sets.union(found, type_names(part)) })
	type.node
	|> (#NamedType(name, ..)) { sets.add(inner, name) }
	 & (#GenericType(parameters, ..)) { sets.difference(inner, sets.from_array(parameters)) }
	 & (_) { inner }
}

// type_insertions returns the expressions that a template inserts into a type [7.2].
type_insertions = (type : #TypeExpr) -> Array[#Expr] {
	type.node
	|> (#InsertedType(value)) { arrays.of(value) }
	 & (_) { arrays.flat_map(type_parts(type), type_insertions) }
}

// pattern_insertions returns the expressions that a template inserts into a pattern and its types [7.2].
pattern_insertions = (pattern : #Pattern) -> Array[#Expr] {
	pattern.node
	|> (#InsertedPattern(value)) { arrays.of(value) }
	 & (#Is(type, ..)) { type_insertions(type) }
	 & (_) { arrays.flat_map(pattern_parts(pattern), pattern_insertions) }
}

// defaults returns the default values of a pattern [4.16].
defaults = (pattern : #Pattern) -> Array[#Expr] {
	pattern.node
	|> (#Default(value, ..)) { arrays.of(value) }
	 & (_) { arrays.flat_map(pattern_parts(pattern), defaults) }
}

// What a template inserts into the parameters and the types of a branch.
branch_insertions = (branch : #Branch) -> Array[#Expr] {
	types = arrays.append(arrays.map(branch.services, ((_, type)) { type }), options.to_array(branch.result))
	arrays.append(pattern_insertions(branch.pattern), arrays.flat_map(types, type_insertions))
}

// What a template inserts into the left side of a definition, or into a type.
statement_insertions : (Statement) -> Array[#Expr] =
	  (#Bind(pattern, ..)) { pattern_insertions(pattern) }
	& (#TypeDefinition(body, ..)) { type_insertions(body) }
	& (#Run(..)) { arrays.of() }

item_values = (items : Array[Item]) -> Array[#Expr] { arrays.map(items, (item) { item.value }) }

// children returns the direct parts of an expression that are expressions, without regard to scope.
children = (expr : #Expr) -> Array[#Expr] {
	expr.node
	|> (_ : #Constant | #Variable | #Primitive) { arrays.of() }
	 & (#Set(items)) { item_values(items) }
	 & (#Call(function, arguments)) { arrays.append(arrays.of(function), item_values(arguments)) }
	 & (#Provide(value, services)) { arrays.of(value, services) }
	 & (#Function(branches, ..)) {
		arrays.flat_map(branches, (branch) {
			arrays.concat(arrays.of(
				branch_insertions(branch),
				defaults(branch.pattern),
				options.to_array(branch.guard),
				arrays.of(branch.body),
			))
		})
	 }
	 & (#Block(statements, result)) {
		parts = arrays.flat_map(statements, (statement) {
			arrays.append(statement_insertions(statement), statement_values(statement))
		})
		arrays.append(parts, arrays.of(result))
	 }
	 & (node : #Get | #Unquote) { arrays.of(node.value) }
	 & (#Quote(template)) { arrays.of(template) }
	 & (#Instantiate(function, arguments)) {
		arrays.append(arrays.of(function), arrays.flat_map(arguments, type_insertions))
	 }
	 & (#Macro(types, arguments, ..)) { arrays.append(arrays.flat_map(types, type_insertions), item_values(arguments)) }
}

// The defaults and the value of a statement.
statement_values : (Statement) -> Array[#Expr] =
	  (#Bind(pattern, value, ..)) { arrays.append(defaults(pattern), arrays.of(value)) }
	& (#Run(value, ..)) { arrays.of(value) }
	& (#TypeDefinition(..)) { arrays.of() }

// ---- The names that an expression uses ----

// free returns the names that an expression uses but does not bind, without regard to modules.
free = (expr : #Expr) -> Names { uses(expr, (_) { #False() }) }

// uses returns the names that an expression uses but does not bind [3.10]. 'is_module' tells which names denote modules, so
// that a qualified name such as 'm.x' is returned whole.
uses = (expr : #Expr, is_module : (String) -> Bool) -> Names {
	add_uses(sets.empty(), expr, #Scope(bound = sets.empty(), around = #Nil(), is_module = is_module))
}

// The names that are bound where an expression stands. 'around' has those that are bound around each of the templates that
// contain it, the innermost first: what a template inserts is evaluated there.
#Scope = (bound = Names, around = List[Names], is_module = (String) -> Bool)

add_uses = (found : Names, expr : #Expr, scope : #Scope) -> Names {
	here = (found : Names, values : Array[#Expr]) { add_all(found, values, scope) }
	mention = (found : Names, name : String) { @if(sets.contains(scope.bound, name), found, sets.add(found, name)) }
	expr.node
	|> (#Quote(template)) { add_uses(found, template, #Scope(..scope, around = #Cons(scope.bound, scope.around))) }
	 & (#Unquote(value)) { add_inserted(found, arrays.of(value), scope) }
	 & (#Variable(name)) { mention(found, name) }
	 & (#Get(value = #Expr(node = #Variable(name = module), ..), key = key : String) ? is_member(module, key, scope)) {
		sets.add(found, module <> "." <> key)
	 }
	 & (#Macro(name, types, arguments)) {
		mention(found, name)
		|> add_inserted(arrays.flat_map(types, type_insertions), scope)
		|> here(item_values(arguments))
	 }
	 & (#Function(branches, ..)) { arrays.fold(branches, found, (found, branch) { add_branch(found, branch, scope) }) }
	 & (#Block(statements, result)) { add_block(found, statements, result, scope) }
	 & (#Instantiate(function, arguments)) {
		add_inserted(found, arrays.flat_map(arguments, type_insertions), scope) |> add_uses(function, scope)
	 }
	 & (_) { here(found, children(expr)) }
}

add_all = (found : Names, values : Array[#Expr], scope : #Scope) -> Names {
	arrays.fold(values, found, (found, value) { add_uses(found, value, scope) })
}

// The uses of what a template inserts.
add_inserted = (found : Names, values : Array[#Expr], scope : #Scope) -> Names {
	scope.around
	|> (#Cons(outside, rest)) { add_all(found, values, #Scope(..scope, bound = outside, around = rest)) }
	 & (#Nil()) { add_all(found, values, scope) }
}

is_member = (module : String, key : String, scope : #Scope) -> Bool {
	{ is_nominal(key) || not(sets.contains(scope.bound, module)) } && scope.is_module(module)
}

with_names = (scope : #Scope, names : Array[String]) -> #Scope {
	#Scope(..scope, bound = arrays.fold(names, scope.bound, sets.add))
}

add_branch = (found : Names, branch : #Branch, scope : #Scope) -> Names {
	services = arrays.map(branch.services, ((name, _)) { name })
	inner = with_names(scope, arrays.append(names(branch.pattern), services))
	add_inserted(found, branch_insertions(branch), scope)
	|> add_all(defaults(branch.pattern), inner)
	|> add_all(options.to_array(branch.guard), inner)
	|> add_uses(branch.body, inner)
}

add_block = (found : Names, statements : Array[Statement], result : #Expr, scope : #Scope) -> Names {
	inner = with_names(scope, arrays.flat_map(statements, bound_values))
	arrays.fold(statements, found, (found, statement) {
		add_inserted(found, statement_insertions(statement), inner) |> add_all(statement_values(statement), inner)
	})
	|> add_uses(result, inner)
}

bound_values : (Statement) -> Array[String] =
	  (#Bind(pattern, ..)) { names(pattern) }
	& (#TypeDefinition(name, ..) ? is_nominal(name)) { arrays.of(name) }
	& (_) { arrays.of() }
