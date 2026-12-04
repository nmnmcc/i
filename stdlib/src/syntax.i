//// Source syntax values for compile-time programs and tests.
////
//// Stability: experimental. Since: 1.0.0. Tracking: docs/design/std-v3.md#41-marks-and-promises.
(
	i/fail
)

(
	Syntax
	Node(..)
	TypeView(..)
	Name(..)
	Discard(..)
	Up(..)
	Symbol(..)
	Text(..)
	Round(..)
	Square(..)
	Curly(..)
	Bits(..)
	Quote(..)
	Unquote(..)
	Splice(..)
	TypeHandle
	Position
	PatternItem(..)
	ValueItem(..)
	TypeItem(..)
	ImportItem(..)
	ExportItem(..)
	Item(..)
	Attribute(..)
	Type(..)
	FunctionResult(..)
	Expression(..)
	Statement(..)
	Pattern(..)
	Segment(..)
	Format(..)
	SyntaxError(..)
	Definitions(..)
	definition
	node
	make
	same_code
	show
	show_as
	Items(..)
	Diagnostics(..)
	Types(..)
	Truth
	Yes(..)
	No(..)
	NotKnown(..)
	type_of
	signature
	subtype
	members
)

Syntax = Opaque

SyntaxList = Opaque

SyntaxResult = Opaque

TextResult = Opaque

MatchResult = Opaque

DefinitionResult = Opaque

ItemMetadata = Opaque

ItemResult = Opaque

TypeHandle = Opaque

/// A node of syntax. `Int` and `Float` are the built-in types; the other
/// members share a type constructor with another member, so each is its own
/// type.
Node = (
	TypeView
		| Name
		| Discard
		| Up
		| Symbol
		| Int
		| Float
		| Text
		| Round
		| Square
		| Curly
		| Bits
		| Quote
		| Unquote
		| Splice,
)

TypeView = (TypeHandle)

Name = (String)

Discard = (String)

Up = (String)

Symbol = (String)

Text = (String)

Round = (List(Syntax))

Square = (List(Syntax))

Curly = (List(Syntax))

Bits = (List(Syntax))

Quote = (Syntax)

Unquote = (Syntax)

Splice = (Syntax)

Position = ImportItem
	| ExportItem
	| Item
	| Attribute
	| Type
	| TypeItem
	| FunctionResult
	| Expression
	| ValueItem
	| Statement
	| Pattern
	| PatternItem
	| Segment
	| Format

ImportItem = ()

ExportItem = ()

Item = ()

Attribute = ()

Type = ()

TypeItem = ()

FunctionResult = ()

Expression = ()

ValueItem = ()

Statement = ()

Pattern = ()

PatternItem = ()

Segment = ()

Format = ()

SyntaxError = (message = String, at = Syntax)

Definitions = (definition = (Syntax) <- (Fail(SyntaxError)) -> Syntax)

/// Asks the installed definition service for a type's written definition.
definition = (of : Syntax) <- (service : Definitions) -> Syntax {
	service.definition(of)
}

Diagnostics = (note = (String) -> ())

@runtime("i:compiler/syntax/v1", "note")
raw_note : (String) -> ()

/// Constructs the compiler's transactional diagnostic service.
_diagnostics = () -> Diagnostics {
	notify = (message : String) -> () { raw_note(message) }
	Diagnostics(note = notify)
}

Items = (
	add = (Syntax, Syntax, List((String, String)), Syntax) <- (
		Fail(SyntaxError),
	) -> (),
	expose = (Syntax) <- (Fail(SyntaxError)) -> (),
)

@runtime("i:compiler/syntax/v1", "metadata_new")
raw_metadata_new : () -> ItemMetadata

@runtime("i:compiler/syntax/v1", "metadata_push")
raw_metadata_push : (ItemMetadata, String, String) -> ItemMetadata

@runtime("i:compiler/syntax/v1", "items_add")
raw_items_add : (Syntax, Syntax, ItemMetadata, Syntax) -> ItemResult

@runtime("i:compiler/syntax/v1", "items_expose")
raw_items_expose : (Syntax) -> ItemResult

@runtime("i:compiler/syntax/v1", "items_ok")
raw_items_ok : (ItemResult) -> Bool

@runtime("i:compiler/syntax/v1", "items_message")
raw_items_message : (ItemResult) -> String

@runtime("i:compiler/syntax/v1", "items_at")
raw_items_at : (ItemResult) -> Syntax

build_metadata = (
	data : List((String, String)),
	result : ItemMetadata
) -> ItemMetadata {
	data |>
		([]) { result }
		& ([(key, value), ..rest]) {
			build_metadata(rest, raw_metadata_push(result, key, value))
		}
}

item_result = (result : ItemResult) -> () {
	raw_items_ok(result) |>
		(True()) { () }
		& (False()) {
			fail.raise(
				SyntaxError(
					message = raw_items_message(result),
					at = raw_items_at(result),
				),
			)
		}
}

/// Constructs the compiler's transactional item service for one macro run.
_items = () -> Items {
	Items(
		add = (collection, target, data, at) -> () {
			item_result(
				raw_items_add(
					collection,
					target,
					build_metadata(data, raw_metadata_new()),
					at,
				),
			)
		},
		expose = (name) -> () { item_result(raw_items_expose(name)) },
	)
}

@runtime("i:compiler/syntax/v1", "report_error")
_report_error : (String, Syntax) -> Syntax

@runtime("i:compiler/syntax/v1", "definition")
raw_definition : (Syntax) -> DefinitionResult

@runtime("i:compiler/syntax/v1", "definition_ok")
raw_definition_ok : (DefinitionResult) -> Bool

@runtime("i:compiler/syntax/v1", "definition_value")
raw_definition_value : (DefinitionResult) -> Syntax

@runtime("i:compiler/syntax/v1", "definition_message")
raw_definition_message : (DefinitionResult) -> String

@runtime("i:compiler/syntax/v1", "definition_at")
raw_definition_at : (DefinitionResult) -> Syntax

/// Constructs the compiler's definition service for one macro run.
_definitions = () -> Definitions {
	Definitions(
		definition = (of) -> Syntax {
			result = raw_definition(of)
			raw_definition_ok(result) |>
				(True()) { raw_definition_value(result) }
				& (False()) {
					fail.raise(
						SyntaxError(
							message = raw_definition_message(result),
							at = raw_definition_at(result),
						),
					)
				}
		},
	)
}

@runtime("i:compiler/syntax/v1", "match")
_match : (Syntax, Syntax) -> MatchResult

@runtime("i:compiler/syntax/v1", "match_ok")
_match_ok : (MatchResult) -> Bool

@runtime("i:compiler/syntax/v1", "match_one")
_match_one : (MatchResult, Int) -> Syntax

@runtime("i:compiler/syntax/v1", "match_many_len")
raw_match_many_len : (MatchResult, Int) -> Int

@runtime("i:compiler/syntax/v1", "match_many_child")
raw_match_many_child : (MatchResult, Int, Int) -> Syntax

@runtime("i:compiler/syntax/v1", "template")
_template : (Int) -> Syntax

@runtime("i:compiler/syntax/v1", "rebuild")
raw_rebuild : (Syntax, SyntaxList) -> Syntax

@runtime("i:compiler/syntax/v1", "kind")
raw_kind : (Syntax) -> Int

@runtime("i:compiler/syntax/v1", "text")
raw_text : (Syntax) -> String

@runtime("i:compiler/syntax/v1", "int")
raw_int : (Syntax) -> Int

@runtime("i:compiler/syntax/v1", "float")
raw_float : (Syntax) -> Float

@runtime("i:compiler/syntax/v1", "length")
raw_length : (Syntax) -> Int

@runtime("i:compiler/syntax/v1", "child")
raw_child : (Syntax, Int) -> Syntax

@runtime("i:compiler/syntax/v1", "list_new")
raw_list_new : () -> SyntaxList

@runtime("i:compiler/syntax/v1", "list_push")
raw_list_push : (SyntaxList, Syntax) -> SyntaxList

@runtime("i:compiler/syntax/v1", "make_text")
raw_make_text : (Int, String, Syntax) -> SyntaxResult

@runtime("i:compiler/syntax/v1", "make_int")
raw_make_int : (Int, Syntax) -> SyntaxResult

@runtime("i:compiler/syntax/v1", "make_float")
raw_make_float : (Float, Syntax) -> SyntaxResult

@runtime("i:compiler/syntax/v1", "make_list")
raw_make_list : (Int, SyntaxList, Syntax) -> SyntaxResult

@runtime("i:compiler/syntax/v1", "make_one")
raw_make_one : (Int, Syntax, Syntax) -> SyntaxResult

@runtime("i:compiler/syntax/v1", "syntax_ok")
raw_syntax_ok : (SyntaxResult) -> Bool

@runtime("i:compiler/syntax/v1", "syntax_value")
raw_syntax_value : (SyntaxResult) -> Syntax

@runtime("i:compiler/syntax/v1", "syntax_error")
raw_syntax_error : (SyntaxResult) -> String

@runtime("i:compiler/syntax/v1", "same_code")
raw_same_code : (Syntax, Syntax) -> Bool

@runtime("i:compiler/syntax/v1", "show")
raw_show : (Syntax) -> String

@runtime("i:compiler/syntax/v1", "show_as")
raw_show_as : (Syntax, Int) -> TextResult

@runtime("i:compiler/syntax/v1", "text_ok")
raw_text_ok : (TextResult) -> Bool

@runtime("i:compiler/syntax/v1", "text_value")
raw_text_value : (TextResult) -> String

@runtime("i:compiler/syntax/v1", "text_error")
raw_text_error : (TextResult) -> String

@runtime("i:compiler/syntax/v1", "text_error_at")
raw_text_error_at : (TextResult) -> Syntax

reverse = (items : List(Syntax), result : List(Syntax)) -> List(Syntax) {
	items |>
		([]) { result }
		& ([first, ..rest]) { reverse(rest, [first, ..result]) }
}

match_children = (
	match : MatchResult,
	capture : Int,
	index : Int,
	end : Int,
	result : List(Syntax)
) -> List(Syntax) {
	{ index == end } |>
		(True()) { reverse(result, []) }
		& (False()) {
			match_children(
				match,
				capture,
				index + 1,
				end,
				[raw_match_many_child(match, capture, index), ..result],
			)
		}
}

/// Gives a splice capture in source order.
_match_many = (match : MatchResult, capture : Int) -> List(Syntax) {
	match_children(match, capture, 0, raw_match_many_len(match, capture), [])
}

prepend_reversed = (items : List(Syntax), result : List(Syntax)) -> List(
	Syntax,
) {
	items |>
		([]) { result }
		& ([first, ..rest]) { prepend_reversed(rest, [first, ..result]) }
}

/// Appends syntax lists while preserving the identity and order of each item.
_append = (first : List(Syntax), second : List(Syntax)) -> List(Syntax) {
	prepend_reversed(reverse(first, []), second)
}

children = (
	syntax : Syntax,
	index : Int,
	end : Int,
	result : List(Syntax)
) -> List(Syntax) {
	{ index == end } |>
		(True()) { reverse(result, []) }
		& (False()) {
			children(
				syntax,
				index + 1,
				end,
				[raw_child(syntax, index), ..result],
			)
		}
}

/// Gives the node without changing the scopes of its children.
node = (syntax : Syntax) -> Node {
	raw_kind(syntax) |>
		(0) { Node(Name(raw_text(syntax))) }
		& (1) { Node(Discard(raw_text(syntax))) }
		& (2) { Node(Up(raw_text(syntax))) }
		& (3) { Node(Symbol(raw_text(syntax))) }
		& (4) { Node(raw_int(syntax)) }
		& (5) { Node(raw_float(syntax)) }
		& (6) { Node(Text(raw_text(syntax))) }
		& (7) { Node(Round(children(syntax, 0, raw_length(syntax), []))) }
		& (8) { Node(Square(children(syntax, 0, raw_length(syntax), []))) }
		& (9) { Node(Curly(children(syntax, 0, raw_length(syntax), []))) }
		& (10) { Node(Bits(children(syntax, 0, raw_length(syntax), []))) }
		& (11) { Node(Quote(raw_child(syntax, 0))) }
		& (12) { Node(Unquote(raw_child(syntax, 0))) }
		& (13) { Node(Splice(raw_child(syntax, 0))) }
		& (14) { Node(TypeView(raw_type_handle(syntax))) }
		& (_) { panic("syntax: invalid node kind") }
}

build_list = (items : List(Syntax), result : SyntaxList) -> SyntaxList {
	items |>
		([]) { result }
		& ([first, ..rest]) { build_list(rest, raw_list_push(result, first)) }
}

/// Rebuilds one quoted template node with its evaluated children.
_rebuild = (template : Syntax, children : List(Syntax)) -> Syntax {
	raw_rebuild(
		template,
		build_list(children, raw_list_new()),
	)
}

/// Makes syntax at the span and scope of `like`.
@runtime("i:compiler/syntax/v1", "type_handle")
raw_type_handle : (Syntax) -> TypeHandle

make = (node : Node, like : Syntax) -> Syntax {
	node |>
		(Node(TypeView(_))) {
			fail.raise(
				SyntaxError(
					message = "make cannot construct a TypeView",
					at = like,
				),
			)
		}
		& (_) { () }
	result = node |>
		(Node(Name(value))) { raw_make_text(0, value, like) }
		& (Node(Discard(value))) { raw_make_text(1, value, like) }
		& (Node(Up(value))) { raw_make_text(2, value, like) }
		& (Node(Symbol(value))) { raw_make_text(3, value, like) }
		& (Node(value : Int)) { raw_make_int(value, like) }
		& (Node(value : Float)) { raw_make_float(value, like) }
		& (Node(Text(value))) { raw_make_text(6, value, like) }
		& (Node(Round(items))) {
			raw_make_list(
				7,
				build_list(items, raw_list_new()),
				like,
			)
		}
		& (Node(Square(items))) {
			raw_make_list(
				8,
				build_list(items, raw_list_new()),
				like,
			)
		}
		& (Node(Curly(items))) {
			raw_make_list(
				9,
				build_list(items, raw_list_new()),
				like,
			)
		}
		& (Node(Bits(items))) {
			raw_make_list(
				10,
				build_list(items, raw_list_new()),
				like,
			)
		}
		& (Node(Quote(item))) { raw_make_one(11, item, like) }
		& (Node(Unquote(item))) { raw_make_one(12, item, like) }
		& (Node(Splice(item))) { raw_make_one(13, item, like) }
		& (Node(TypeView(_))) { panic("TypeView make invariant") }
	raw_syntax_ok(result) |>
		(True()) { raw_syntax_value(result) }
		& (False()) {
			fail.raise(
				SyntaxError(message = raw_syntax_error(result), at = like),
			)
		}
}

/// Compares datums without comparing source locations or scopes.
same_code = (a : Syntax, b : Syntax) -> Bool { raw_same_code(a, b) }

/// Writes a datum in Lisp form on one line.
show = (syntax : Syntax) -> String { raw_show(syntax) }

position_id = (position : Position) -> Int {
	position |>
		(ImportItem()) { 0 }
		& (ExportItem()) { 1 }
		& (Item()) { 2 }
		& (Attribute()) { 3 }
		& (Type()) { 4 }
		& (TypeItem()) { 5 }
		& (FunctionResult()) { 6 }
		& (Expression()) { 7 }
		& (ValueItem()) { 8 }
		& (Statement()) { 9 }
		& (Pattern()) { 10 }
		& (PatternItem()) { 11 }
		& (Segment()) { 12 }
		& (Format()) { 13 }
}

/// Writes syntax in the normal surface at the requested position.
show_as = (syntax : Syntax, position : Position) -> String {
	result = raw_show_as(syntax, position_id(position))
	raw_text_ok(result) |>
		(True()) { raw_text_value(result) }
		& (False()) {
			fail.raise(
				SyntaxError(
					message = raw_text_error(result),
					at = raw_text_error_at(result),
				),
			)
		}
}

/// Frozen type observations supplied only to typed macro implementations.
Truth = Yes | No | NotKnown

Yes = ()

No = ()

NotKnown = ()

Types = (
	type_of = (Syntax) <- (Fail(SyntaxError)) -> Syntax,
	signature = () -> Syntax,
	subtype = (Syntax, Syntax) <- (Fail(SyntaxError)) -> Truth,
	members = (Syntax) <- (Fail(SyntaxError)) -> List(Syntax),
)

TypeResult = Opaque

@runtime("i:compiler/syntax/v1", "type_of")
raw_type_of : (Syntax) -> TypeResult

@runtime("i:compiler/syntax/v1", "signature")
raw_signature : () -> TypeResult

@runtime("i:compiler/syntax/v1", "subtype")
raw_subtype : (Syntax, Syntax) -> TypeResult

@runtime("i:compiler/syntax/v1", "members")
raw_members : (Syntax) -> TypeResult

@runtime("i:compiler/syntax/v1", "type_ok")
raw_type_ok : (TypeResult) -> Bool

@runtime("i:compiler/syntax/v1", "type_value")
raw_type_value : (TypeResult) -> Syntax

@runtime("i:compiler/syntax/v1", "type_truth")
raw_type_truth : (TypeResult) -> Int

@runtime("i:compiler/syntax/v1", "type_len")
raw_type_len : (TypeResult) -> Int

@runtime("i:compiler/syntax/v1", "type_child")
raw_type_child : (TypeResult, Int) -> Syntax

@runtime("i:compiler/syntax/v1", "type_message")
raw_type_message : (TypeResult) -> String

@runtime("i:compiler/syntax/v1", "type_at")
raw_type_at : (TypeResult) -> Syntax

type_result = (r : TypeResult) -> Syntax {
	raw_type_ok(r) |>
		(True()) { raw_type_value(r) }
		& (False()) {
			fail.raise(
				SyntaxError(message = raw_type_message(r), at = raw_type_at(r)),
			)
		}
}

type_members = (r : TypeResult, index : Int, count : Int) -> List(Syntax) {
	{ index >= count } |>
		(True()) { [] }
		& (False()) {
			[raw_type_child(r, index), ..type_members(r, index + 1, count)]
		}
}

_types = () -> Types {
	Types(
		type_of = (s) -> Syntax { type_result(raw_type_of(s)) },
		signature = () -> Syntax { raw_type_value(raw_signature()) },
		subtype = (a, b) -> Truth {
			r = raw_subtype(a, b)
			raw_type_ok(r) |>
				(False()) {
					fail.raise(
						SyntaxError(
							message = raw_type_message(r),
							at = raw_type_at(r),
						),
					)
				}
				& (True()) {
					raw_type_truth(r) |>
						(0) { Yes() }
						& (1) { No() }
						& (_) { NotKnown() }
				}
		},
		members = (s) -> List(Syntax) {
			r = raw_members(s)
			raw_type_ok(r) |>
				(False()) {
					fail.raise(
						SyntaxError(
							message = raw_type_message(r),
							at = raw_type_at(r),
						),
					)
				}
				& (True()) { type_members(r, 0, raw_type_len(r)) }
		},
	)
}

type_of = (s : Syntax) <- (types : Types) -> Syntax { types.type_of(s) }

signature = () <- (types : Types) -> Syntax { types.signature() }

subtype = (a : Syntax, b : Syntax) <- (types : Types) -> Truth {
	types.subtype(a, b)
}

members = (s : Syntax) <- (types : Types) -> List(Syntax) { types.members(s) }
