// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Tables with typed columns, and queries over them, on the databases of 'std/sql'. A table is defined once, with the
// schemas that also describe its rows as JSON:
//
//     books = @orm.table("book", (title = schemas.string, year = schemas.int, read = schemas.bool), key = "id")
//
// 'books.all' is the table, whose rows are '(id = Int, title = String, year = Int, read = Bool)', and 'books.title' is
// its column of titles. 'key' names a column of integers that the database numbers itself, so a new row has no 'id':
//
//     sqlite.open("library.db", () {
//         orm.create(books.all)
//         _ = orm.insert(books.all, (title = "Emma", year = 1815, read = #True()))
//         old = orm.from(books.all) |> orm.where(orm.lt(books.year, 1900)) |> orm.order_by(orm.asc(books.title))
//         print(show(orm.all(old)))
//     })
//
// A column takes only values of its type, and values are always parameters of the statement, never a part of its text.
//
// A query is a value. It takes whole rows, unless 'select' says what else: a column, or a record of columns and of what
// the database computes, for each row or for each group of rows:
//
//     orm.from(books.all)
//     |> orm.group_by(books.year)
//     |> orm.select(@orm.fields((year = books.year, books = orm.count_all())))
//
// 'subquery' makes a table of a query, for others to use. 'aliased' is the same table under another name, which a query
// that joins a table with itself needs:
//
//     people = @orm.table("person", (name = schemas.string, boss = schemas.optional(schemas.int)), key = "id")
//     bosses = people.aliased("boss")
//     orm.from(people.all) |> orm.join(bosses.all, orm.same(orm.some(people.boss), bosses.id))

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if, not, show) = std/core,
	(Bytes) = std/data/bytes,
	(#Decimal) = std/data/decimals,
	std/data/encoding,
	(#Null, Json) = std/data/json,
	std/data/math,
	std/data/schemas,
	std/data/strings,
	(catch) = std/failures,
	options = (#None, #Some, Option) = std/options,
	(#Error, #Ok, Result) = std/results,
	(#Sql, SqlError, Value) = std/sql,
	std/syntax,
	(#Instant) = std/system/time,
)

(
	table,
	fields,
	subquery,
	#Table(..),
	#Column(..),
	#Expression(..),
	#Fragment(..),
	Operand,
	#Selection(..),
	#Query(..),
	#Order(..),
	#Change(..),
	#Constraint(..),
	define,
	column,
	record,
	derived,
	expression,
	eq,
	ne,
	lt,
	le,
	gt,
	ge,
	like,
	among,
	same,
	exists,
	all_of,
	any_of,
	negate,
	some,
	otherwise,
	count_all,
	count_of,
	sum,
	sum_float,
	average,
	min,
	max,
	asc,
	desc,
	from,
	where,
	group_by,
	having,
	distinct,
	order_by,
	limit,
	offset,
	locked,
	join,
	left_join,
	union,
	union_all,
	intersect,
	except,
	only,
	whole,
	pair,
	optional,
	select,
	all,
	first,
	count,
	each,
	with_many,
	statement,
	insert,
	insert_all,
	insert_new,
	insert_returning,
	upsert,
	proposed,
	set,
	set_to,
	update,
	update_returning,
	delete,
	delete_returning,
	unique,
	primary,
	references,
	index,
	together,
	definition,
	create,
	check,
	missing,
)

// ---- Tables ----

// '@orm.table(name, columns)' is a table of these columns, each with its schema: the table as 'all', a column with the
// same name as each, and 'aliased'. With 'key', it has one column more, of integers that the database numbers.
table = (name : #Syntax, columns : #Syntax, key : String = "") -> #Syntax {
	named_fields(columns, "@orm.table", "(title = schemas.string)")
	|> (#Ok(members)) { keyed_table(name, members, key) }
	 & (#Error(mistake)) { mistake }
}

// The table of these columns, and of the one that 'key' names, if it is not empty.
keyed_table = (name : #Syntax, members : Array[(String, #Syntax)], key : String) -> #Syntax {
	key == "all" || key == "aliased" || arrays.exists(members, (member : (String, #Syntax)) -> Bool { member.0 == key })
	|> (#True()) { syntax.error("@orm.table: 'key' is the name of a further column, so it cannot be '" <> key <> "'.") }
	 & (#False()) {
		keyed = @if(key == "", members, arrays.append(arrays.of((key, `{ schemas.int })), members))
		under(name, keyed, (known_as : #Syntax) -> #Syntax {
			row = schemas.of(syntax.labeled(keyed))
			new = schemas.of(syntax.labeled(members))
			syntax.call(`define, arrays.of(known_as, name, syntax.text(key), row, new))
		})
	 }
}

// '@orm.fields(columns)' is a selection of a record, such as '(title = books.title, written = orm.count_all())'.
fields = (columns : #Syntax) -> #Syntax {
	named_fields(columns, "@orm.fields", "(title = books.title)")
	|> (#Ok(members)) { syntax.call(`record, arrays.of(schemas.of(syntax.labeled(schemas_of(members))), fragments_of(members))) }
	 & (#Error(mistake)) { mistake }
}

// '@orm.subquery(name, query, columns)' is a table of what a query selects, with 'all', the columns, and 'aliased' as
// those of 'table':
//
//     busy = @orm.subquery("busy", orm.from(books.all) |> orm.group_by(books.author), (
//         author = books.author,
//         books  = orm.count_all(),
//     ))
//     orm.from(authors.all) |> orm.join(busy.all, orm.same(busy.author, authors.id)) |> orm.where(orm.gt(busy.books, 9))
subquery = (name : #Syntax, query : #Syntax, columns : #Syntax) -> #Syntax {
	named_fields(columns, "@orm.subquery", "(author = books.author)")
	|> (#Error(mistake)) { mistake }
	 & (#Ok(members)) {
		column_schemas = schemas_of(members)
		under(name, column_schemas, (known_as : #Syntax) -> #Syntax {
			syntax.call(`derived, arrays.of(known_as, name, query, schemas.of(syntax.labeled(column_schemas)), fragments_of(members)))
		})
	 }
}

// The columns that a set with labels names, or what is wrong with them.
named_fields = (columns : #Syntax, macro : String, example : String) -> Result[Array[(String, #Syntax)], #Syntax] {
	set = syntax.unbraced(columns)
	is_labeled(set)
	|> (#False()) { #Error(syntax.error(macro <> ": the columns are a set with labels, such as '" <> example <> "'.")) }
	 & (#True()) {
		members = syntax.fields(set)
		@if(
			arrays.exists(members, (member : (String, #Syntax)) -> Bool { member.0 == "all" || member.0 == "aliased" }),
			#Error(syntax.error(macro <> ": a column cannot be named 'all' or 'aliased'. Write the others as in '" <> example <> "'.")),
			#Ok(members),
		)
	 }
}

// Whether syntax is a set whose items all have labels.
is_labeled = (set : #Syntax) -> Bool {
	set
	|> (#Syntax("Set", _, _)) { arrays.all(arrays.at(set.2, 0).2, (item : #Syntax) -> Bool { item.0 == "Field" }) }
	 & (_) { #False() }
}

schemas_of = (members : Array[(String, #Syntax)]) -> Array[(String, #Syntax)] {
	arrays.map(members, (member : (String, #Syntax)) -> (String, #Syntax) {
		given = member.1
		(member.0, `{ { ~given }.schema })
	})
}

fragments_of = (members : Array[(String, #Syntax)]) -> #Syntax {
	syntax.call(`{ arrays.of }, arrays.map(members, (member : (String, #Syntax)) -> #Syntax {
		label = syntax.text(member.0)
		given = member.1
		`{ (~label, { ~given }.sql) }
	}))
}

// The set of a table and its columns, and the function 'aliased', which makes that set for another name.
under = (name : #Syntax, members : Array[(String, #Syntax)], all : (#Syntax) -> #Syntax) -> #Syntax {
	known_as = syntax.fresh("known_as")
	columns = arrays.map(members, (member : (String, #Syntax)) -> (String, #Syntax) {
		(member.0, syntax.call(`column, arrays.of(known_as, name, syntax.text(member.0), member.1)))
	})
	body = syntax.labeled(arrays.append(arrays.of(("all", all(known_as))), columns))
	made = syntax.function(arrays.of((arrays.of(known_as), body)))
	`{
		called = (alias : String) { alias |> ~made }
		(..called(~name), aliased = called)
	}
}

// A table: 'R' is a row as it is read, and 'N' is a new one, without the key that the database numbers. 'name' is what a
// query calls it, and 'stored' what the database does. 'selection' has every column, and 'commons' the subqueries that it
// consists of.
#Table = [R, N](
	name      = String,
	stored    = String,
	key       = String,
	columns   = Array[(String, schemas.Shape)],
	row       = schemas.#Schema[R],
	new       = schemas.#Schema[N],
	selection = #Selection[R],
	commons   = Array[(String, #Fragment)],
)

// SQL with the values of its parameters, which are written '?'.
#Fragment = (text = String, values = Array[Value])

// A column of a table, of values that its schema describes.
#Column = [A](sql = #Fragment, schema = schemas.#Schema[A], stored = String, name = String)

// What the database computes, and the schema that reads it. A condition is an expression of 'Bool'.
#Expression = [A](sql = #Fragment, schema = schemas.#Schema[A])

// What stands for a value of each row, or of each group of rows.
Operand = [A] #Column[A] | #Expression[A]

define = [R, N](
	name   : String,
	stored : String,
	key    : String,
	row    : schemas.#Schema[R],
	new    : schemas.#Schema[N],
) -> #Table[R, N] {
	columns = members_of(row.shape)
	#Table(
		name    = name,
		stored  = stored,
		key     = key,
		columns = columns,
		row     = row,
		new     = new,
		selection = record(row, arrays.map(columns, (member : (String, schemas.Shape)) -> (String, #Fragment) {
			(member.0, plain(reference(name, member.0)))
		})),
		commons = arrays.of(),
	)
}

column = [A](table : String, stored : String, name : String, schema : schemas.#Schema[A]) -> #Column[A] {
	#Column(sql = plain(reference(table, name)), schema = schema, stored = stored, name = name)
}

derived = [A, R](
	name    : String,
	stored  : String,
	query   : #Query[A],
	row     : schemas.#Schema[R],
	columns : Array[(String, #Fragment)],
) -> #Table[R, R] {
	made = body_of(select(query, record(row, columns)), arrays.map(columns, (column : (String, #Fragment)) -> String { column.0 }))
	#Table(..define(name, stored, "", row, row), commons = merged(query.commons, arrays.of((stored, made))))
}

members_of = (shape : schemas.Shape) -> Array[(String, schemas.Shape)] {
	shape
	|> (schemas.#Object(members)) -> Array[(String, schemas.Shape)] { members }
	 & (schemas.#Named(_, _, inner)) -> Array[(String, schemas.Shape)] { members_of(inner) }
	 & (_) -> Array[(String, schemas.Shape)] { panic("orm: the rows of a table are records.") }
}

// ---- Expressions ----

// An expression that is written in SQL, for what the functions cannot say. Each '?' takes the next of the parts: a value,
// or the 'sql' of a column or of another expression:
//
//     orm.expression(schemas.int, "? % ?", books.year.sql, 100)
expression = [A](schema : schemas.#Schema[A], text : String, ..parts : Value | #Fragment) -> #Expression[A] {
	pieces = strings.split(text, "?")
	given = arrays.of(..parts)
	@if(
		arrays.length(pieces) != arrays.length(given) + 1,
		panic(
			"orm.expression: the text has " <> show(arrays.length(pieces) - 1) <> " times '?', but there are "
				<> show(arrays.length(given)) <> " values.",
		),
		(),
	)
	rest = arrays.map_indexed(given, (index : Int, part : Value | #Fragment) -> #Fragment {
		made = part |> (found : #Fragment) -> #Fragment { found } & (value) -> #Fragment { parameter(value) }
		joined(made, plain(arrays.at(pieces, index + 1)))
	})
	#Expression(sql = glued(arrays.append(arrays.of(plain(arrays.at(pieces, 0))), rest), ""), schema = schema)
}

// The column is equal to the value. '#None' is equal to '#None', as in i.
eq = [A](operand : Operand[A], value : A) -> #Expression[Bool] {
	is_nothing(operand.schema, value)
	|> (#True()) { truth(joined(operand.sql, plain(" is null"))) }
	 & (#False()) { compared(operand, " = ", value) }
}

// The column is not equal to the value. '#None' is not equal to a value, as in i.
ne = [A](operand : Operand[A], value : A) -> #Expression[Bool] {
	is_nothing(operand.schema, value)
	|> (#True()) { truth(joined(operand.sql, plain(" is not null"))) }
	 & (#False()) {
		differs = compared(operand, " <> ", value)
		@if(can_be_null(operand.schema.shape), any_of(differs, truth(joined(operand.sql, plain(" is null")))), differs)
	 }
}

// The column is less than the value.
lt = [A](operand : Operand[A], value : A) -> #Expression[Bool] { compared(operand, " < ", value) }

// The column is less than the value, or equal to it.
le = [A](operand : Operand[A], value : A) -> #Expression[Bool] { compared(operand, " <= ", value) }

// The column is greater than the value.
gt = [A](operand : Operand[A], value : A) -> #Expression[Bool] { compared(operand, " > ", value) }

// The column is greater than the value, or equal to it.
ge = [A](operand : Operand[A], value : A) -> #Expression[Bool] { compared(operand, " >= ", value) }

// The text of the column matches a pattern, in which '%' is any text and '_' any character. The database decides whether
// case matters: it does in PostgreSQL, and does not for the letters of ASCII in SQLite.
like = (operand : Operand[String] | Operand[Option[String]], pattern : String) -> #Expression[Bool] {
	truth(glued(arrays.of(operand.sql, parameter(pattern)), " like "))
}

// The column is one of the values, or of those that a query selects. Nothing is one of none.
among = [A](operand : Operand[A], values : Array[A] | #Query[A]) -> #Expression[Bool] {
	inside = values
		|> (query : #Query[A]) -> #Fragment { statement(query) }
		 & (items) -> #Fragment {
			glued(arrays.map(items, (item : A) -> #Fragment { parameter(encoded(operand.schema, item)) }), ", ")
		 }
	@if(inside.text == "", truth(plain("1 = 0")), truth(glued(arrays.of(operand.sql, plain(" in ("), inside, plain(")")), "")))
}

// Two columns are equal, as in the condition of a join. NULL is equal to nothing here, not even to itself.
same = [A](first : Operand[A], second : Operand[A]) -> #Expression[Bool] {
	truth(glued(arrays.of(first.sql, second.sql), " = "))
}

// The query has a row. Its conditions can mention the columns of the query around it.
exists = [A](query : #Query[A]) -> #Expression[Bool] {
	truth(glued(arrays.of(plain("exists ("), statement(query), plain(")")), ""))
}

// Every condition holds.
all_of = (..conditions : Operand[Bool]) -> #Expression[Bool] { combined(arrays.of(..conditions), " and ", "1 = 1") }

// At least one condition holds.
any_of = (..conditions : Operand[Bool]) -> #Expression[Bool] { combined(arrays.of(..conditions), " or ", "1 = 0") }

// The condition does not hold.
negate = (operand : Operand[Bool]) -> #Expression[Bool] { truth(glued(arrays.of(plain("not ("), operand.sql, plain(")")), "")) }

combined = (conditions : Array[Operand[Bool]], joint : String, none : String) -> #Expression[Bool] {
	truth(@if(arrays.is_empty(conditions), plain(none), together_as(arrays.map(conditions, (each : Operand[Bool]) { each.sql }), joint)))
}

together_as = (conditions : Array[#Fragment], joint : String) -> #Fragment {
	glued(arrays.map(conditions, (each : #Fragment) -> #Fragment { glued(arrays.of(plain("("), each, plain(")")), "") }), joint)
}

compared = [A](operand : Operand[A], operator : String, value : A) -> #Expression[Bool] {
	truth(glued(arrays.of(operand.sql, parameter(encoded(operand.schema, value))), operator))
}

truth = (sql : #Fragment) -> #Expression[Bool] { #Expression(sql = sql, schema = schemas.bool) }

is_nothing = [A](schema : schemas.#Schema[A], value : A) -> Bool {
	encoded(schema, value) |> (_ : #Null) { #True() } & (_) { #False() }
}

can_be_null = (shape : schemas.Shape) -> Bool {
	shape
	|> (_ : schemas.#Nullable | schemas.#Anything) { #True() }
	 & (schemas.#Noted(inner, _)) { can_be_null(inner) }
	 & (schemas.#Named(_, _, inner)) { can_be_null(inner) }
	 & (schemas.#Lazy(make)) { can_be_null(make()) }
	 & (_) { #False() }
}

// A column that can be empty, as one that cannot, to compare it with such a column or to let it refer to one. An empty one
// is equal to none of them, so what is read is only for rows in which the column has a value.
some =
	[A](operand : #Column[Option[A]]) -> #Column[A] { #Column(..operand, schema = present(operand.schema)) }
	 & (operand : #Expression[Option[A]]) -> #Expression[A] { #Expression(..operand, schema = present(operand.schema)) }

present = [A](schema : schemas.#Schema[Option[A]]) -> schemas.#Schema[A] {
	schemas.#Schema(
		shape = filled(schema.shape),
		read = (document : Json) {
			schema.read(document)
			|> (#Ok(#Some(value))) { #Ok(value) }
			 & (#Ok(#None())) { #Error(arrays.of(schemas.#Issue(path = "$", message = "Expected a value, but found null."))) }
			 & (#Error(issues)) { #Error(issues) }
		},
		write = (value : A) -> Json { schema.write(#Some(value)) },
	)
}

filled = (shape : schemas.Shape) -> schemas.Shape {
	shape
	|> (schemas.#Nullable(inner)) -> schemas.Shape { inner }
	 & (schemas.#Noted(inner, _)) -> schemas.Shape { filled(inner) }
	 & (schemas.#Named(_, _, inner)) -> schemas.Shape { filled(inner) }
	 & (schemas.#Lazy(make)) -> schemas.Shape { filled(make()) }
	 & (_) -> schemas.Shape { shape }
}

// The value, or another one where there is none.
otherwise = [A](operand : Operand[Option[A]], value : A) -> #Expression[A] {
	schema = present(operand.schema)
	made = glued(arrays.of(plain("coalesce("), operand.sql, plain(", "), parameter(encoded(schema, value)), plain(")")), "")
	#Expression(sql = made, schema = schema)
}

// The number of rows in each group, or in all.
count_all = () -> #Expression[Int] { #Expression(sql = plain("count(*)"), schema = schemas.int) }

// The number of rows in which the column has a value, or of the different values that it has.
count_of = [A](operand : Operand[A], is_distinct : Bool = #False()) -> #Expression[Int] {
	#Expression(sql = called(@if(is_distinct, "count(distinct ", "count("), operand.sql), schema = schemas.int)
}

// The sum of a column, or '#None' if there are no values. That of a column that can be empty is
// 'orm.sum(orm.some(column))', as with the next two.
sum = (operand : Operand[Int]) -> #Expression[Option[Int]] { aggregate("sum(", operand.sql, schemas.int) }

// The sum of a column of fractions, or '#None' if there are no values.
sum_float = (operand : Operand[Float]) -> #Expression[Option[Float]] { aggregate("sum(", operand.sql, schemas.float) }

// The average of a column, or '#None' if there are no values.
average = (operand : Operand[Int] | Operand[Float]) -> #Expression[Option[Float]] { aggregate("avg(", operand.sql, schemas.float) }

// The least value of a column, or '#None' if there is none.
min = [A](operand : Operand[A]) -> #Expression[Option[A]] { aggregate("min(", operand.sql, operand.schema) }

// The greatest value of a column, or '#None' if there is none.
max = [A](operand : Operand[A]) -> #Expression[Option[A]] { aggregate("max(", operand.sql, operand.schema) }

aggregate = [A](name : String, operand : #Fragment, schema : schemas.#Schema[A]) -> #Expression[Option[A]] {
	#Expression(sql = called(name, operand), schema = schemas.optional(schema))
}

called = (name : String, operand : #Fragment) -> #Fragment { glued(arrays.of(plain(name), operand, plain(")")), "") }

// The order of the rows by an expression. 'direction' is " asc" or " desc".
#Order = (sql = #Fragment, direction = String)

// Lowest first. The database decides whether NULL is the lowest or the highest: the highest in PostgreSQL, and the
// lowest in the others.
asc = [A](operand : Operand[A]) -> #Order { #Order(sql = operand.sql, direction = " asc") }

// Highest first.
desc = [A](operand : Operand[A]) -> #Order { #Order(sql = operand.sql, direction = " desc") }

// ---- Queries ----

// What a query takes from each row. 'read' receives the values of a row, and the index of the first that this selection
// has to read.
#Selection = [A](columns = Array[#Fragment], read = (Array[Value], Int) <- (#Fail[SqlError]) -> A)

// A query whose rows are values of 'A'. The functions below refine it, and 'all', 'first', 'count', 'each', 'update', and
// 'delete' run it.
#Query = [A](
	selection = #Selection[A],
	// The tables, or the statement if the query is a combination of others.
	source     = #Fragment,
	commons    = Array[(String, #Fragment)],
	conditions = Array[#Fragment],
	groups     = Array[#Fragment],
	having     = Array[#Fragment],
	orders     = Array[#Order],
	most       = Int,
	skipped    = Int,
	lock       = String,
	distinct   = Bool,
	kind       = "table" | "tables" | "combination",
)

// Every row of a table.
from = [R, N](table : #Table[R, N]) -> #Query[R] {
	#Query(
		selection  = table.selection,
		source     = sourced(table),
		commons    = table.commons,
		conditions = arrays.of(),
		groups     = arrays.of(),
		having     = arrays.of(),
		orders     = arrays.of(),
		most       = -1,
		skipped    = 0,
		lock       = "",
		distinct   = #False(),
		kind       = "table",
	)
}

// Only the rows for which the condition also holds.
where = [A](query : #Query[A], operand : Operand[Bool]) -> #Query[A] {
	#Query(..single(query, "where"), conditions = arrays.append(query.conditions, arrays.of(operand.sql)))
}

// One row for each value of the expression. If the query is grouped already, one for each combination of values. What it
// selects is computed for each group.
group_by = [A, B](query : #Query[A], by : Operand[B]) -> #Query[A] {
	#Query(..single(query, "group_by"), groups = arrays.append(query.groups, arrays.of(by.sql)))
}

// Only the groups for which the condition also holds, such as 'orm.gt(orm.count_all(), 1)'.
having = [A](query : #Query[A], operand : Operand[Bool]) -> #Query[A] {
	#Query(..single(query, "having"), having = arrays.append(query.having, arrays.of(operand.sql)))
}

// Without the rows that are equal to another one in all that the query selects.
distinct = [A](query : #Query[A]) -> #Query[A] { #Query(..single(query, "distinct"), distinct = #True()) }

// Sorted by these orders, after those that the query has already.
order_by = [A](query : #Query[A], ..orders : #Order) -> #Query[A] {
	#Query(..query, orders = arrays.append(query.orders, arrays.of(..orders)))
}

// At most this many rows.
limit = [A](query : #Query[A], count : Int) -> #Query[A] { #Query(..query, most = math.max(0, count)) }

// Without the first rows.
offset = [A](query : #Query[A], count : Int) -> #Query[A] { #Query(..query, skipped = math.max(0, count)) }

// Locks the rows until the transaction ends: with "update" against every other, or with "share" only against changes. If
// another transaction has a row, the query waits for it, skips the row, or fails with '#Busy'. This is how workers share
// a table of jobs. SQLite runs one transaction after another, so there the query is written without locks.
locked = [A](
	query    : #Query[A],
	strength : "update" | "share" = "update",
	others   : "wait" | "skip" | "fail" = "wait",
) -> #Query[A] {
	#Query(..query, lock = " for " <> strength <> { others |> ("skip") { " skip locked" } & ("fail") { " nowait" } & (_) { "" } })
}

// Each row of the query with each row of the table for which the condition holds.
join = [A, R, N](query : #Query[A], table : #Table[R, N], on : Operand[Bool]) -> #Query[(A, R)] {
	with_table(query, table, on, " join ", pair(query.selection, table.selection))
}

// As 'join', but a row of the query for which there is no row of the table is kept, with '#None'. A selection of single
// columns of the table takes them with 'optional', since they are NULL in such a row.
left_join = [A, R, N](query : #Query[A], table : #Table[R, N], on : Operand[Bool]) -> #Query[(A, Option[R])] {
	with_table(query, table, on, " left join ", pair(query.selection, optional(table.selection)))
}

with_table = [A, B, R, N](
	query     : #Query[A],
	table     : #Table[R, N],
	on        : Operand[Bool],
	kind      : String,
	selection : #Selection[B],
) -> #Query[B] {
	#Query(
		..single(query, "join"),
		selection = selection,
		source    = glued(arrays.of(query.source, plain(kind), sourced(table), plain(" on "), on.sql), ""),
		commons   = merged(query.commons, table.commons),
		kind      = "tables",
	)
}

// The rows of either query, without those that are equal to another one. The result can be sorted by what the first query
// selects, and limited. For more, make it a 'subquery'.
union = [A](first : #Query[A], second : #Query[A]) -> #Query[A] { combination(first, " union ", second) }

// The rows of either query, one after the other.
union_all = [A](first : #Query[A], second : #Query[A]) -> #Query[A] { combination(first, " union all ", second) }

// The rows that both queries have, each once.
intersect = [A](first : #Query[A], second : #Query[A]) -> #Query[A] { combination(first, " intersect ", second) }

// The rows of the first query that the second one does not have, each once.
except = [A](first : #Query[A], second : #Query[A]) -> #Query[A] { combination(first, " except ", second) }

combination = [A](first : #Query[A], word : String, second : #Query[A]) -> #Query[A] {
	#Query(
		selection  = first.selection,
		source     = glued(arrays.of(side(first), side(second)), word),
		commons    = merged(first.commons, second.commons),
		conditions = arrays.of(),
		groups     = arrays.of(),
		having     = arrays.of(),
		orders     = arrays.of(),
		most       = -1,
		skipped    = 0,
		lock       = "",
		distinct   = #False(),
		kind       = "combination",
	)
}

// A query as a part of a combination. SQLite allows an order, a limit, and another combination only in a subquery.
side = [A](query : #Query[A]) -> #Fragment {
	body = body_of(query, positions(query))
	@if(
		query.kind == "combination" || not(arrays.is_empty(query.orders)) || query.most >= 0 || query.skipped > 0,
		glued(arrays.of(plain("select * from ("), body, plain(") as \"side\"")), ""),
		body,
	)
}

// The rows of a combination are not those of a table any more.
single = [A](query : #Query[A], operation : String) -> #Query[A] {
	@if(
		query.kind == "combination",
		panic("orm." <> operation <> ": the query combines others. Use it through '@orm.subquery'."),
		query,
	)
}

// One column, to select.
only = [A](operand : Operand[A]) -> #Selection[A] {
	load = sql.to_json(operand.schema.shape)
	#Selection(
		columns = arrays.of(operand.sql),
		read    = (values : Array[Value], from : Int) -> A { checked(operand.schema, load(arrays.at(values, from))) },
	)
}

// Every column of a table.
whole = [R, N](table : #Table[R, N]) -> #Selection[R] { table.selection }

record = [R](row : schemas.#Schema[R], columns : Array[(String, #Fragment)]) -> #Selection[R] {
	document = sql.record_of(members_of(row.shape))
	#Selection(
		columns = arrays.map(columns, (column : (String, #Fragment)) -> #Fragment { column.1 }),
		read    = (values : Array[Value], from : Int) -> R { checked(row, document(values, from)) },
	)
}

// Two selections together. More are pairs of pairs.
pair = [A, B](first : #Selection[A], second : #Selection[B]) -> #Selection[(A, B)] {
	before = arrays.length(first.columns)
	#Selection(
		columns = arrays.append(first.columns, second.columns),
		read = (values : Array[Value], from : Int) -> (A, B) {
			(first.read(values, from), second.read(values, from + before))
		},
	)
}

// A selection that is '#None' where all its columns are NULL, as those of a row that a left join did not find are.
optional = [A](selection : #Selection[A]) -> #Selection[Option[A]] {
	count = arrays.length(selection.columns)
	#Selection(
		columns = selection.columns,
		read = (values : Array[Value], from : Int) -> Option[A] {
			is_empty = arrays.all(arrays.range(from, from + count), (index : Int) -> Bool {
				arrays.at(values, index) |> (_ : #Null) { #True() } & (_) { #False() }
			})
			@if(is_empty, #None(), #Some(selection.read(values, from)))
		},
	)
}

// The same rows, but of each only what the selection takes.
select = [A, B](query : #Query[A], selection : #Selection[B]) -> #Query[B] {
	#Query(..single(query, "select"), selection = selection)
}

// The rows of the query.
all = [A](query : #Query[A]) -> Array[A] {
	arrays.map(answered(statement(suited(query))).rows, (found : Array[Value]) -> A { query.selection.read(found, 0) })
}

// The first row of the query, if there is one.
first = [A](query : #Query[A]) -> Option[A] {
	arrays.get(all(#Query(..query, most = @if(query.most == 0, 0, 1))), 0)
}

// The number of rows of the query.
count = [A](query : #Query[A]) -> Int {
	inside = #Query(..suited(query), orders = @if(query.most < 0 && query.skipped == 0, arrays.of(), query.orders))
	counted = glued(
		arrays.of(with_commons(query.commons), plain("select count(*) from ("), body_of(inside, positions(query)), plain(") as \"counted\"")),
		"",
	)
	number_of(answered(counted))
}

// Calls a function with each row of the query, and never holds more than some of them, however many there are. The
// function has to use another connection for statements of its own, so it cannot run any in a transaction.
each = [A, N](query : #Query[A], action : (A) <- (..N) -> ()) <- (db : #Sql) {
	made = statement(suited(query))
	db.stream(made.text, made.values, (part : sql.#Answer) {
		arrays.each(part.rows, (found : Array[Value]) { action(query.selection.read(found, 0)) })
	})
}

// Each of the rows, such as authors, with the rows of a query that belong to it, such as their books: those in which the
// column is its key. They have the order of the query. It takes one statement for every few thousand rows:
//
//     orm.with_many(orm.all(orm.from(authors.all)), (author) { author.id }, orm.from(books.all), books.author)
with_many = [A, K, B, N](
	rows   : Array[A],
	key    : (A) <- (..N) -> K,
	query  : #Query[B],
	column : Operand[K],
) -> Array[(A, Array[B])] {
	keyed = arrays.map(rows, (row : A) -> (Value, A) { (encoded(column.schema, key(row)), row) })
	found = arrays.chunks(arrays.distinct(arrays.map(keyed, (entry : (Value, A)) -> Value { entry.0 })), 5000)
		|> arrays.flat_map((keys : Array[Value]) -> Array[(K, B)] {
			inside = glued(arrays.map(keys, parameter), ", ")
			query
			|> where(truth(glued(arrays.of(column.sql, plain(" in ("), inside, plain(")")), "")))
			|> select(pair(only(column), query.selection))
			|> all
		})
	groups = maps.from_array(arrays.group_by(found, (each : (K, B)) -> Value { encoded(column.schema, each.0) }))
	arrays.map(keyed, (entry : (Value, A)) -> (A, Array[B]) {
		own = maps.get(groups, entry.0) |> (#Some(some)) { some } & (#None()) { arrays.of() }
		(entry.1, arrays.map(own, (each : (K, B)) -> B { each.1 }))
	})
}

// ---- Statements ----

// The SQL of a query, to look at it, or to ask the database how it runs it.
statement = [A](query : #Query[A]) -> #Fragment { joined(with_commons(query.commons), body_of(query, arrays.of())) }

// The query as this database takes it.
suited = [A](query : #Query[A]) <- (db : #Sql) -> #Query[A] {
	@if(query.lock == "" || db.dialect.locks_rows, query, #Query(..query, lock = ""))
}

with_commons = (commons : Array[(String, #Fragment)]) -> #Fragment {
	listed("with ", arrays.map(commons, (each : (String, #Fragment)) -> #Fragment {
		glued(arrays.of(plain(quoted(each.0) <> " as ("), each.1, plain(")")), "")
	}), " ")
}

// The statement without its subqueries. The names, if there are any, are those of the columns.
body_of = [A](query : #Query[A], names : Array[String]) -> #Fragment {
	columns = @if(
		arrays.is_empty(names),
		query.selection.columns,
		arrays.map_indexed(query.selection.columns, (index : Int, column : #Fragment) -> #Fragment {
			joined(column, plain(" as " <> quoted(arrays.at(names, index))))
		}),
	)
	chosen = @if(
		query.kind == "combination",
		arrays.of(query.source),
		arrays.of(
			plain(@if(query.distinct, "select distinct ", "select ")),
			glued(columns, ", "),
			plain(" from "),
			query.source,
			filtered(" where ", query.conditions),
			listed(" group by ", query.groups, ""),
			filtered(" having ", query.having),
		),
	)
	orders = arrays.map(query.orders, (order : #Order) -> #Fragment { joined(ordered(query, order), plain(order.direction)) })
	window = @if(query.most < 0 && query.skipped == 0, "", " limit " <> show(@if(query.most < 0, 9223372036854775807, query.most)))
		<> @if(query.skipped == 0, "", " offset " <> show(query.skipped))
	glued(arrays.append(chosen, arrays.of(listed(" order by ", orders, ""), plain(window <> query.lock))), "")
}

// The rows of a combination have no table, so they are sorted by the position of a column.
ordered = [A](query : #Query[A], order : #Order) -> #Fragment {
	@if(
		query.kind != "combination",
		order.sql,
		{
			arrays.find_index(query.selection.columns, (column : #Fragment) -> Bool { column == order.sql })
			|> (#Some(index)) -> #Fragment { plain(show(index + 1)) }
			 & (#None()) -> #Fragment {
				panic("orm.order_by: a combination of queries is sorted by what they select, and not by '" <> order.sql.text <> "'.")
			 }
		},
	)
}

positions = [A](query : #Query[A]) -> Array[String] {
	arrays.map_indexed(query.selection.columns, (index : Int, _ : #Fragment) -> String { "c" <> show(index) })
}

filtered = (word : String, conditions : Array[#Fragment]) -> #Fragment {
	arrays.length(conditions)
	|> (0) { plain("") }
	 & (1) { joined(plain(word), arrays.at(conditions, 0)) }
	 & (_) { joined(plain(word), together_as(conditions, " and ")) }
}

listed = (word : String, items : Array[#Fragment], after : String) -> #Fragment {
	@if(arrays.is_empty(items), plain(""), glued(arrays.of(plain(word), glued(items, ", "), plain(after)), ""))
}

merged = (commons : Array[(String, #Fragment)], more : Array[(String, #Fragment)]) -> Array[(String, #Fragment)] {
	arrays.append(commons, arrays.filter(more, (each : (String, #Fragment)) -> Bool {
		arrays.find(commons, (known : (String, #Fragment)) -> Bool { known.0 == each.0 })
		|> (#None()) { #True() }
		 & (#Some(known)) {
			known == each
			|> (#True()) { #False() }
			 & (#False()) { panic("orm: two subqueries are named '" <> each.0 <> "'.") }
		 }
	}))
}

answered = (made : #Fragment) <- (db : #Sql) -> sql.#Answer { db.run(made.text, made.values) }

number_of = (answer : sql.#Answer) -> Int {
	arrays.at(arrays.at(answer.rows, 0), 0) |> (number : Int) { number } & (_) { 0 }
}

plain = (text : String) -> #Fragment { #Fragment(text = text, values = arrays.of()) }

parameter = (value : Value) -> #Fragment { #Fragment(text = "?", values = arrays.of(value)) }

joined = (first : #Fragment, second : #Fragment) -> #Fragment {
	#Fragment(text = first.text <> second.text, values = arrays.append(first.values, second.values))
}

glued = (parts : Array[#Fragment], separator : String) -> #Fragment {
	#Fragment(
		text   = strings.join(arrays.map(parts, (part : #Fragment) -> String { part.text }), separator),
		values = arrays.flat_map(parts, (part : #Fragment) -> Array[Value] { part.values }),
	)
}

// ---- Changes ----

// Adds a row, and returns the number that the database gave its key, or 0 if the table has no key.
insert = [R, N](table : #Table[R, N], value : N) <- (db : #Sql) -> Int {
	made = inserted(table, arrays.of(value))
	@if(
		table.key != "" && db.dialect.returning,
		number_of(answered(joined(made, plain(" returning " <> quoted(table.key))))),
		{
			answer = answered(made)
			@if(table.key == "", 0, options.default_value(answer.id, 0))
		},
	)
}

// Adds a row, and returns it as the database has it, with its key. MySQL cannot do this.
insert_returning = [R, N](table : #Table[R, N], value : N) -> R {
	returned(inserted(table, arrays.of(value)), written_columns(table)) |> arrays.at(0)
}

// Adds several rows, all of them or none.
insert_all = [R, N](table : #Table[R, N], values : Array[N]) <- (db : #Sql) {
	// SQLite takes at most 32,766 values in one statement, and the others 65,535.
	width = arrays.length(members_of(table.new.shape))
	// Rows that are only their keys are written one by one.
	size = @if(width == 0, 1, math.max(1, math.min(1000, 30000 / width)))
	add = (rows : Array[N]) {
		_ = answered(inserted(table, rows))
		()
	}
	arrays.length(values)
	|> (0) { () }
	 & (count) {
		@if(count <= size, add(values), db.transaction(() { arrays.each(arrays.chunks(values, size), add) }))
	 }
}

// Adds a row unless there is one already that has the same values in the columns of the constraint, which is 'unique' or
// 'primary', and tells whether it did.
insert_new = [R, N](table : #Table[R, N], value : N, by : #Constraint) <- (db : #Sql, fail : #Fail[SqlError]) -> Bool {
	made = inserted(table, arrays.of(value))
	unless = db.dialect.instead(arrays.map(by.columns, quoted), arrays.of())
	@if(
		unless != "",
		answered(joined(made, plain(unless))).changed > 0,
		{
			catch(() { answered(made) })
			|> (#Ok(_)) { #True() }
			 & (#Error(sql.#Violation(constraint = "unique", ..))) { #False() }
			 & (#Error(problem)) { fail.raise(problem) }
		},
	)
}

// Adds a row, or if there is one already that has the same values in the columns of the constraint, which is 'unique' or
// 'primary', changes that one. Without 'changes', it takes over all the values. A change can use the value that the
// column has, and the one that it was to receive:
//
//     one_per_isbn = orm.unique(stock.isbn)
//     orm.upsert(stock.all, (isbn = "0141439580", copies = 3), one_per_isbn,
//         orm.set_to(stock.copies, orm.expression(schemas.int, "? + ?", stock.copies.sql, orm.proposed(stock.copies).sql)))
upsert = [R, N](table : #Table[R, N], value : N, by : #Constraint, ..changes : #Change) <- (db : #Sql) {
	given = arrays.of(..changes)
	others = arrays.filter(names_of(table.new.shape), (name : String) -> Bool { not(arrays.contains(by.columns, name)) })
	taken = arrays.map(@if(arrays.is_empty(others), by.columns, others), (name : String) -> #Change {
		#Change(column = name, sql = plain(db.dialect.proposed(quoted(name))))
	})
	list = arrays.map(@if(arrays.is_empty(given), taken, given), assigned)
	instead = db.dialect.instead(arrays.map(by.columns, quoted), arrays.map(list, (each : #Fragment) -> String { each.text }))
	values = arrays.flat_map(list, (each : #Fragment) -> Array[Value] { each.values })
	_ = answered(joined(inserted(table, arrays.of(value)), #Fragment(text = instead, values = values)))
	()
}

// In a change of 'upsert', the value that the column would have received.
proposed = [A](column : #Column[A]) <- (db : #Sql) -> #Expression[A] {
	#Expression(sql = plain(db.dialect.proposed(quoted(column.name))), schema = column.schema)
}

inserted = [R, N](table : #Table[R, N], rows : Array[N]) <- (db : #Sql) -> #Fragment {
	members = members_of(table.new.shape)
	tuples = arrays.map(rows, (row : N) -> #Fragment {
		document = table.new.write(row) |> (found : #Map[String, Json]) { found } & (_) { panic("orm: a new row is a record.") }
		values = arrays.map(members, (member : (String, schemas.Shape)) -> #Fragment {
			value = maps.get(document, member.0) |> (#Some(found)) { found } & (#None()) { #Null() }
			parameter(sql.from_json(value, member.1))
		})
		listed("(", values, ")")
	})
	names = arrays.map(members, (member : (String, schemas.Shape)) -> #Fragment { plain(quoted(member.0)) })
	@if(
		arrays.is_empty(members),
		plain("insert into " <> quoted(table.stored) <> " " <> db.dialect.no_values),
		glued(arrays.of(plain("insert into " <> quoted(table.stored)), listed(" (", names, ") values "), glued(tuples, ", ")), ""),
	)
}

// A new value for a column.
#Change = (column = String, sql = #Fragment)

// The change of a column to a value.
set = [A](column : #Column[A], value : A) -> #Change {
	#Change(column = column.name, sql = parameter(encoded(column.schema, value)))
}

// The change of a column to what the database computes, such as 'orm.expression(schemas.int, "? + 1", counter.total.sql)'.
set_to = [A](column : #Column[A], value : Operand[A]) -> #Change { #Change(column = column.name, sql = value.sql) }

assigned = (change : #Change) -> #Fragment { joined(plain(quoted(change.column) <> " = "), change.sql) }

// Changes the rows of the query, which takes a whole table, and returns how many there were.
update = [A](query : #Query[A], ..changes : #Change) -> Int {
	list = arrays.of(..changes)
	@if(arrays.is_empty(list), 0, answered(updated(query, list)).changed)
}

// Changes the rows of the query as 'update' does, and returns them as they are then. There must be a change. MySQL cannot
// do this.
update_returning = [A](query : #Query[A], ..changes : #Change) -> Array[A] {
	returned(updated(query, arrays.of(..changes)), query.selection)
}

updated = [A](query : #Query[A], changes : Array[#Change]) -> #Fragment {
	changed_table(query, "update")
	glued(
		arrays.of(
			with_commons(query.commons),
			plain("update "),
			query.source,
			plain(" set "),
			glued(arrays.map(changes, assigned), ", "),
			filtered(" where ", query.conditions),
		),
		"",
	)
}

// Removes the rows of the query, which takes a whole table, and returns how many there were.
delete = [A](query : #Query[A]) -> Int { answered(deleted(query)).changed }

// Removes the rows of the query as 'delete' does, and returns them. MySQL cannot do this.
delete_returning = [A](query : #Query[A]) -> Array[A] { returned(deleted(query), query.selection) }

deleted = [A](query : #Query[A]) -> #Fragment {
	changed_table(query, "delete")
	glued(arrays.of(with_commons(query.commons), plain("delete from "), query.source, filtered(" where ", query.conditions)), "")
}

changed_table = [A](query : #Query[A], operation : String) {
	is_plain = arrays.is_empty(query.groups) && not(query.distinct) && query.lock == "" && query.most < 0 && query.skipped == 0
	@if(
		query.kind == "table" && is_plain,
		(),
		panic("orm." <> operation <> ": the query cannot have joins, groups, 'distinct', a lock, a limit, or an offset."),
	)
}

returned = [A](made : #Fragment, selection : #Selection[A]) -> Array[A] {
	answer = answered(glued(arrays.of(made, plain(" returning "), glued(selection.columns, ", ")), ""))
	arrays.map(answer.rows, (found : Array[Value]) -> A { selection.read(found, 0) })
}

// Every column of a table that a statement calls as the database does.
written_columns = [R, N](table : #Table[R, N]) -> #Selection[R] {
	record(table.row, arrays.map(table.columns, (member : (String, schemas.Shape)) -> (String, #Fragment) {
		(member.0, plain(quoted(member.0)))
	}))
}

// ---- The definition of tables ----

// What a table requires of its columns beyond their types. 'clause' follows the names of the columns, and 'target' is the
// table and the column that a foreign key refers to.
#Constraint = (
	table   = String,
	columns = Array[String],
	kind    = "unique" | "primary key" | "foreign key" | "index",
	clause  = String,
	target  = Option[(String, String)],
)

// No two rows have the same value.
unique = [A](column : #Column[A]) -> #Constraint { constraint(column.stored, column.name, "unique") }

// The column identifies the row, in a table without a key that the database numbers.
primary = [A](column : #Column[A]) -> #Constraint { constraint(column.stored, column.name, "primary key") }

// The value is one of another column, which is a key or unique. 'removed' says what happens to the row when the one it
// refers to is removed: "cascade" removes it too, and "set null" empties the column. A column that can be empty refers
// with 'orm.some'.
references = [A](
	column  : #Column[A],
	target  : #Column[A],
	removed : "" | "cascade" | "set null" = "",
) -> #Constraint {
	rule = @if(removed == "", "", " on delete " <> removed)
	clause = " references " <> quoted(target.stored) <> " (" <> quoted(target.name) <> ")" <> rule
	constraint(column.stored, column.name, "foreign key", clause, #Some((target.stored, target.name)))
}

// An index, which makes looking rows up by the column fast.
index = [A](column : #Column[A]) -> #Constraint { constraint(column.stored, column.name, "index") }

// 'unique', 'primary', or 'index' of one more column, such as 'orm.unique(seat.row) |> orm.together(seat.number)': the
// two together have no value twice, or are looked up together.
together = [A](constraint : #Constraint, column : #Column[A]) -> #Constraint {
	@if(
		constraint.kind == "foreign key" || constraint.table != column.stored,
		panic("orm.together: '" <> column.stored <> "." <> column.name <> "' cannot be a part of this constraint."),
		#Constraint(..constraint, columns = arrays.append(constraint.columns, arrays.of(column.name))),
	)
}

constraint = (
	table  : String,
	column : String,
	kind   : "unique" | "primary key" | "foreign key" | "index",
	clause : String = "",
	target : Option[(String, String)] = #None(),
) -> #Constraint {
	#Constraint(table = table, columns = arrays.of(column), kind = kind, clause = clause, target = target)
}

// Stops the program if a constraint is not of the table.
belonging = (table : String, constraints : Array[#Constraint]) {
	arrays.each(constraints, (each : #Constraint) {
		@if(
			each.table == table,
			(),
			panic("orm: the constraint on '" <> each.table <> "." <> arrays.at(each.columns, 0) <> "' is not of the table '" <> table <> "'."),
		)
	})
}

// The SQL that creates the table and its indexes, if they are not there, in the words of the database.
definition = [R, N](table : #Table[R, N], ..constraints : #Constraint) <- (db : #Sql) -> String {
	given = arrays.of(..constraints)
	belonging(table.stored, given)
	columns = arrays.map(table.columns, (member : (String, schemas.Shape)) -> String {
		quoted(member.0) <> " " <> @if(member.0 == table.key, db.dialect.key, declared(member.1))
	})
	(separate, inside) = arrays.partition(given, (each : #Constraint) -> Bool {
		each.kind == "index" && not(db.dialect.declares_indexes)
	})
	rules = arrays.map(inside, (each : #Constraint) -> String {
		each.kind <> @if(each.kind == "index", " " <> index_name(each), "") <> listed_names(each) <> each.clause
	})
	indexes = arrays.map(separate, (each : #Constraint) -> String {
		"; create index if not exists " <> index_name(each) <> " on " <> quoted(table.stored) <> listed_names(each)
	})
	"create table if not exists " <> quoted(table.stored) <> " (" <> strings.join(arrays.append(columns, rules), ", ") <> ")"
		<> db.dialect.options
		<> strings.join(indexes, "")
}

index_name = (constraint : #Constraint) -> String {
	quoted(strings.join(arrays.append(arrays.of(constraint.table), constraint.columns), "_"))
}

listed_names = (constraint : #Constraint) -> String { " (" <> strings.join(arrays.map(constraint.columns, quoted), ", ") <> ")" }

// Creates the table and its indexes, if they are not there. Programs that start at the same time wait for each other. A
// database that has data is changed by 'sql.migrate'.
create = [R, N](table : #Table[R, N], ..constraints : #Constraint) <- (db : #Sql) {
	sql.exclusively(() { db.script(definition(table, ..constraints)) })
}

// Fails unless the database has the table with these columns, of these types and as free to be NULL, and with this key,
// so that a program whose definition and database differ stops at its start. More columns in the database are not
// looked at.
check = [R, N](table : #Table[R, N]) <- (db : #Sql, fail : #Fail[SqlError]) {
	found = db.run(db.dialect.columns, arrays.of(table.stored)).rows
	arrays.each(table.columns, (member : (String, schemas.Shape)) {
		arrays.find(found, (each : Array[Value]) -> Bool { arrays.at(each, 0) == member.0 })
		|> (#Some(each)) { difference(member, each, member.0 == table.key) }
		 & (#None()) { #Some("is not in the database") }
		|> (#Some(how)) {
			fail.raise(sql.#Rejected(message = "The column '" <> table.stored <> "." <> member.0 <> "' " <> how <> "."))
		}
		 & (#None()) { () }
	})
}

// The SQL that adds what the database lacks of the table, its columns and the constraints that are given, or all of it,
// to be the next step of 'sql.migrate'. What it cannot do safely is a comment that says what to do: a column that differs,
// or that only the database has, which can be one with another name, a column that has no value for the rows that are
// there, and a constraint that the database cannot add to them. It is empty if there is nothing to do.
missing = [R, N](table : #Table[R, N], ..constraints : #Constraint) <- (db : #Sql) -> String {
	given = arrays.of(..constraints)
	belonging(table.stored, given)
	found = db.run(db.dialect.columns, arrays.of(table.stored)).rows
	@if(arrays.is_empty(found), definition(table, ..constraints), strings.join(changes(table, given, found), "\n"))
}

// The statements and comments that bring a table that is there to its definition.
changes = [R, N](table : #Table[R, N], constraints : Array[#Constraint], found : Array[Array[Value]]) <- (db : #Sql) -> Array[String] {
	stored = arrays.map(found, (each : Array[Value]) -> String { text_of(arrays.at(each, 0)) })
	added = arrays.filter(table.columns, (member : (String, schemas.Shape)) -> Bool { not(arrays.contains(stored, member.0)) })
	new = arrays.map(added, (member : (String, schemas.Shape)) -> String { member.0 })
	blocked = arrays.choose(added, (member : (String, schemas.Shape)) -> Option[String] {
		@if(why_not(member, constraints) == "", #None(), #Some(member.0))
	})
	columns = arrays.choose(table.columns, (member : (String, schemas.Shape)) -> Option[String] {
		arrays.find(found, (each : Array[Value]) -> Bool { arrays.at(each, 0) == member.0 })
		|> (#Some(each)) {
			options.map(difference(member, each, member.0 == table.key), (how : String) -> String { noted(table, member.0, how) })
		}
		 & (#None()) { #Some(addition(table, member, constraints)) }
	})
	key = arrays.choose(found, (each : Array[Value]) -> Option[String] {
		@if(arrays.at(each, 3) == 1, #Some(text_of(arrays.at(each, 0))), #None())
	})
	indexes = indexes_of(table.stored)
	references = references_of(table.stored)
	rules = arrays.choose(constraints, (each : #Constraint) -> Option[String] {
		on = quoted(table.stored) <> listed_names(each)
		arrays.find(each.columns, (column : String) -> Bool { arrays.contains(blocked, column) })
		|> (#Some(column)) -> Option[String] { #Some("-- The " <> each.kind <> " of " <> on <> " waits for the column '" <> column <> "'.") }
		 & (#None()) -> Option[String] {
			each.kind
			|> ("unique") -> Option[String] {
				there = same_members(key, each.columns)
					|| arrays.exists(indexes, (index : (Bool, Array[String])) -> Bool { index.0 && same_members(index.1, each.columns) })
				// Every row that is there gets the same value in a new column with a default.
				equal = arrays.all(each.columns, (column : String) -> Bool { arrays.contains(new, column) && has_default(table, column) })
				made = "create unique index " <> index_name(each) <> " on " <> on <> ";"
				@if(
					there,
					#None(),
					@if(equal, #Some("-- The rows that are there have the same value: give them their own, then run: " <> made), #Some(made)),
				)
			}
			 & ("index") -> Option[String] {
				there = begins(key, each.columns)
					|| arrays.exists(indexes, (index : (Bool, Array[String])) -> Bool { begins(index.1, each.columns) })
				@if(there, #None(), #Some("create index " <> index_name(each) <> " on " <> on <> ";"))
			 }
			 & ("foreign key") -> Option[String] {
				column = arrays.at(each.columns, 0)
				there = each.target |> (#Some(target)) { arrays.contains(references, (column, target)) } & (#None()) { #False() }
				@if(
					// SQLite adds the key with its column, or not at all.
					there || not(db.dialect.alters_keys) && arrays.contains(new, column),
					#None(),
					@if(
						db.dialect.alters_keys,
						#Some("alter table " <> quoted(table.stored) <> " add foreign key" <> listed_names(each) <> each.clause <> ";"),
						#Some("-- SQLite cannot add a foreign key to '" <> column <> "', which is there: make the table anew in a step of your own."),
					),
				)
			 }
			 & ("primary key") -> Option[String] {
				@if(same_members(key, each.columns), #None(), #Some("-- The primary key " <> on <> " cannot be changed: make the table anew."))
			 }
		 }
	})
	known = names_of(table.row.shape)
	others = arrays.choose(found, (each : Array[Value]) -> Option[String] {
		name = text_of(arrays.at(each, 0))
		@if(arrays.exists(known, (own : String) -> Bool { own == name }), #None(), #Some(noted(table, name, "is only in the database")))
	})
	arrays.concat(arrays.of(columns, rules, others))
}

// A comment about a column.
noted = [R, N](table : #Table[R, N], column : String, how : String) -> String { "-- '" <> table.stored <> "." <> column <> "' " <> how <> "." }

// The statement that adds a column, or the comment that says why it cannot be added to the rows that are there.
addition = [R, N](table : #Table[R, N], member : (String, schemas.Shape), constraints : Array[#Constraint]) <- (_ : #Sql) -> String {
	(name, shape) = member
	reason = why_not(member, constraints)
	@if(
		reason == "",
		"alter table " <> quoted(table.stored) <> " add column " <> quoted(name) <> " " <> declared(shape) <> inline_key(name, constraints) <> ";",
		noted(table, name, reason),
	)
}

// Why a column cannot be added to a table that has rows, or an empty text if it can.
why_not = (member : (String, schemas.Shape), constraints : Array[#Constraint]) <- (db : #Sql) -> String {
	(name, shape) = member
	refers = arrays.exists(constraints, (each : #Constraint) -> Bool { each.kind == "foreign key" && arrays.contains(each.columns, name) })
	has_value = not(default_of(shape) == #None())
	@if(
		not(can_be_null(shape) || has_value),
		"has no value for the rows that are there: give its schema a default, as 'schemas.default' does, or add it as optional and fill it in a step of your own",
		@if(refers && has_value && not(db.dialect.alters_keys), "cannot be added to SQLite with both a default and a foreign key: add it without the default", ""),
	)
}

// The foreign key that SQLite takes with the column, because it cannot add one later.
inline_key = (name : String, constraints : Array[#Constraint]) <- (db : #Sql) -> String {
	keys = arrays.choose(constraints, (each : #Constraint) -> Option[String] {
		@if(each.kind == "foreign key" && arrays.contains(each.columns, name), #Some(each.clause), #None())
	})
	@if(db.dialect.alters_keys, "", strings.join(keys, ""))
}

// Whether each index of the table is unique, and its columns in order.
indexes_of = (table : String) <- (db : #Sql) -> Array[(Bool, Array[String])] {
	arrays.group_by(db.run(db.dialect.indexes, arrays.of(table)).rows, (row : Array[Value]) -> String { text_of(arrays.at(row, 0)) })
	|> arrays.map((found : (String, Array[Array[Value]])) -> (Bool, Array[String]) {
		(arrays.at(arrays.at(found.1, 0), 1) == 1, arrays.map(found.1, (row : Array[Value]) -> String { text_of(arrays.at(row, 2)) }))
	})
}

// Each column of the table that refers to a column of a table.
references_of = (table : String) <- (db : #Sql) -> Array[(String, (String, String))] {
	arrays.map(db.run(db.dialect.foreign_keys, arrays.of(table)).rows, (row : Array[Value]) -> (String, (String, String)) {
		(text_of(arrays.at(row, 0)), (text_of(arrays.at(row, 1)), text_of(arrays.at(row, 2))))
	})
}

has_default = [R, N](table : #Table[R, N], column : String) -> Bool {
	arrays.exists(table.columns, (member : (String, schemas.Shape)) -> Bool { member.0 == column && not(default_of(member.1) == #None()) })
}

same_members = (first : Array[String], second : Array[String]) -> Bool {
	arrays.length(first) == arrays.length(second) && arrays.all(second, (each : String) -> Bool { arrays.contains(first, each) })
}

// Whether the columns start with these, so that an index on them serves a lookup by these.
begins = (columns : Array[String], start : Array[String]) -> Bool { arrays.take(columns, arrays.length(start)) == start }

// How the column that the database describes, by its name, type, 'not null' and 'primary key', differs from the member.
difference = (member : (String, schemas.Shape), found : Array[Value], is_key : Bool) <- (db : #Sql) -> Option[String] {
	wanted = @if(is_key, db.dialect.kind("integer", 0), type_of(member.1))
	actual = text_of(arrays.at(found, 1))
	required = is_key || not(can_be_null(member.1))
	filled = arrays.at(found, 2) == 1
	@if(
		not(db.dialect.fits(wanted, actual)),
		#Some("holds " <> actual <> " in the database, and " <> wanted <> " in the program"),
		@if(
			is_key && arrays.at(found, 3) != 1,
			#Some("is not the primary key in the database"),
			@if(
				required == filled,
				#None(),
				#Some(@if(required, "can be NULL in the database, but not in the program", "cannot be NULL in the database, but can in the program")),
			),
		),
	)
}

text_of = (value : Value) -> String { value |> (text : String) { text } & (_) { "" } }

// The declaration of a column: its type, whether it can be NULL, and its default.
declared = (shape : schemas.Shape) -> String {
	type_of(shape) <> @if(can_be_null(shape), "", " not null") <> {
		default_of(shape) |> (#Some(value)) { " default (" <> literal(value, shape) <> ")" } & (#None()) { "" }
	}
}

default_of = (shape : schemas.Shape) -> Option[Json] {
	shape
	|> (schemas.#Noted(_, schemas.#Default(value))) -> Option[Json] { #Some(value) }
	 & (schemas.#Noted(inner, _)) -> Option[Json] { default_of(inner) }
	 & (schemas.#Named(_, _, inner)) -> Option[Json] { default_of(inner) }
	 & (schemas.#Lazy(make)) -> Option[Json] { default_of(make()) }
	 & (_) -> Option[Json] { #None() }
}

// The type of a column that holds values of the shape.
type_of = (shape : schemas.Shape) <- (db : #Sql) -> String { db.dialect.kind(sql.kind_of(shape), longest(shape)) }

// The most characters of a text, or 0 if the schema does not limit them.
longest = (shape : schemas.Shape) -> Int {
	shape
	|> (schemas.#Noted(_, schemas.#MaxLength(length))) { length }
	 & (schemas.#Noted(inner, _)) { longest(inner) }
	 & (schemas.#Named(_, _, inner)) { longest(inner) }
	 & (schemas.#Lazy(make)) { longest(make()) }
	 & (schemas.#Nullable(inner)) { longest(inner) }
	 & (schemas.#Choice(values)) {
		arrays.fold(values, 0, (most : Int, value : Json) -> Int {
			value |> (text : String) { math.max(most, strings.length(text)) } & (_) { most }
		})
	 }
	 & (_) { 0 }
}

literal = (value : Json, shape : schemas.Shape) <- (db : #Sql) -> String {
	value
	|> (flag : Bool) -> String { @if(flag, "true", "false") }
	 & (_) -> String {
		sql.from_json(value, shape)
		|> (number : Int) -> String { show(number) }
		 & (number : Float) -> String { show(number) }
		 & (text : String) -> String { db.dialect.text(text) }
		 & (data : Bytes) -> String { db.dialect.bytes(encoding.to_hex(data)) }
		 & (moment : #Instant) -> String { db.dialect.text(time.format(moment, db.dialect.time)) }
		 & (number : #Decimal) -> String { db.dialect.text(decimals.to_text(number)) }
		 & (_) -> String { "null" }
	 }
}

// ---- Helpers ----

encoded = [A](schema : schemas.#Schema[A], value : A) -> Value { sql.from_json(schema.write(value), schema.shape) }

checked = [A](schema : schemas.#Schema[A], document : Json) <- (fail : #Fail[SqlError]) -> A {
	schemas.validate(schema, document)
	|> (#Ok(made)) { made }
	 & (#Error(issues)) { fail.raise(sql.#Mismatch(issues = issues)) }
}

names_of = (shape : schemas.Shape) -> Array[String] {
	arrays.map(members_of(shape), (member : (String, schemas.Shape)) -> String { member.0 })
}

quoted = (name : String) -> String { "\"" <> strings.replace(name, "\"", "\"\"") <> "\"" }

reference = (table : String, name : String) -> String { quoted(table) <> "." <> quoted(name) }

// The table as a query names it.
sourced = [R, N](table : #Table[R, N]) -> #Fragment {
	plain(@if(table.name == table.stored, quoted(table.stored), quoted(table.stored) <> " as " <> quoted(table.name)))
}
