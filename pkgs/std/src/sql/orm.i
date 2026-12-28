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
	(catch, raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok, Result) = std/results,
	(#Sql, SqlError) = std/sql,
	std/syntax,
	(#Instant) = std/system/time,
)

(
	#Table(..),
	#Fragment(..),
	#Column(..),
	#Expression(..),
	Operand,
	#Order(..),
	#Selection(..),
	#Query(..),
	#Change(..),
	#Constraint(..),
	table,
	fields,
	subquery,
	define,
	column,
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
	record,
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
	insert_returning,
	insert_all,
	insert_new,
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
	migration,
)

// ---- Tables ----

// table, called as '@orm.table(name, columns)', makes a table of these columns, each with its schema: a set of the
// table as 'all', a column with the same name as each, and 'aliased', which makes the set for another name. With 'key',
// the table has one column more, of integers that the database numbers.
table = (name : #Syntax, columns : #Syntax, key : String = "") -> #Syntax {
	named_fields(columns, "@orm.table", "(title = schemas.string)")
	|> (#Ok(members)) { keyed_table(name, members, key) }
	 & (#Error(mistake)) { mistake }
}

// The table of these columns, and of the one that 'key' names, if it is not empty.
keyed_table = (name : #Syntax, members : Array[(String, #Syntax)], key : String) -> #Syntax {
	@if(
		key == "all" || key == "aliased" || arrays.exists(members, ((label, _)) { label == key }),
		syntax.error("@orm.table: 'key' is the name of a further column, so it cannot be '" <> key <> "'."),
		{
			keyed = @if(key == "", members, arrays.append(arrays.of((key, `{ schemas.int })), members))
			number = syntax.text(key)
			key_column = @if(key == "", `{ #None() }, `{ #Some(~number) })
			table_syntax(name, keyed, (known_as : #Syntax) -> #Syntax {
				row = schemas.of(syntax.labeled(keyed))
				new = schemas.of(syntax.labeled(members))
				syntax.call(`define, arrays.of(known_as, name, key_column, row, new))
			})
		},
	)
}

// fields, called as '@orm.fields(columns)', makes a selection of a record, such as
// '(title = books.title, written = orm.count_all())'.
fields = (columns : #Syntax) -> #Syntax {
	named_fields(columns, "@orm.fields", "(title = books.title)")
	|> (#Ok(members)) { syntax.call(`record, arrays.of(schemas.of(syntax.labeled(schemas_of(members))), fragments_of(members))) }
	 & (#Error(mistake)) { mistake }
}

// subquery, called as '@orm.subquery(name, query, columns)', makes a table of what a query selects, with 'all', the
// columns, and 'aliased' as those of 'table':
//
//     busy = @orm.subquery("busy", orm.from(books.all) |> orm.group_by(books.author), (
//         author = books.author,
//         books  = orm.count_all(),
//     ))
//     orm.from(authors.all)
//     |> orm.join(busy.all, orm.same(busy.author, authors.id))
//     |> orm.where(orm.gt(busy.books, 9))
//
// A query that uses two subqueries of one name that differ panics.
subquery = (name : #Syntax, query : #Syntax, columns : #Syntax) -> #Syntax {
	named_fields(columns, "@orm.subquery", "(author = books.author)")
	|> (#Error(mistake)) { mistake }
	 & (#Ok(members)) {
		column_schemas = schemas_of(members)
		table_syntax(name, column_schemas, (known_as : #Syntax) -> #Syntax {
			syntax.call(`derived, arrays.of(known_as, name, query, schemas.of(syntax.labeled(column_schemas)), fragments_of(members)))
		})
	 }
}

// The columns that a set with labels names, or the diagnostic that says what is wrong with them.
named_fields = (columns : #Syntax, macro : String, example : String) -> Result[Array[(String, #Syntax)], #Syntax] {
	labeled_set = syntax.unbraced(columns)
	@if(
		is_labeled(labeled_set),
		{
			members = syntax.fields(labeled_set)
			@if(
				arrays.exists(members, ((label, _)) { label == "all" || label == "aliased" }),
				#Error(syntax.error(macro <> ": a column cannot be named 'all' or 'aliased'. Write the others as in '" <> example <> "'.")),
				#Ok(members),
			)
		},
		#Error(syntax.error(macro <> ": the columns are a set with labels, such as '" <> example <> "'.")),
	)
}

// Whether the syntax is a set whose items all have labels.
is_labeled : (#Syntax) -> Bool =
	  (#Syntax("Set", _, parts)) { arrays.all(arrays.at(parts, 0).2, (item : #Syntax) { item.0 == "Field" }) }
	& (_) { #False() }

// The schema of each column, as syntax.
schemas_of = (members : Array[(String, #Syntax)]) -> Array[(String, #Syntax)] {
	arrays.map(members, ((label, member)) { (label, `{ { ~member }.schema }) })
}

// The SQL of each column with its name, as the syntax of an array of pairs.
fragments_of = (members : Array[(String, #Syntax)]) -> #Syntax {
	syntax.call(`{ arrays.of }, arrays.map(members, ((label, member)) {
		name = syntax.text(label)
		`{ (~name, { ~member }.sql) }
	}))
}

// The set of a table and its columns, and the function 'aliased', which makes that set for another name.
table_syntax = (name : #Syntax, members : Array[(String, #Syntax)], table_for : (#Syntax) -> #Syntax) -> #Syntax {
	known_as = syntax.fresh("known_as")
	columns = arrays.map(members, ((label, schema)) {
		(label, syntax.call(`column, arrays.of(known_as, name, syntax.text(label), schema)))
	})
	body = syntax.labeled(arrays.append(arrays.of(("all", table_for(known_as))), columns))
	set_for = syntax.function(arrays.of((arrays.of(known_as), body)))
	`{
		aliased = (alias : String) { alias |> ~set_for }
		(..aliased(~name), aliased = aliased)
	}
}

// A #Table is a table of a database: 'R' is a row as it is read, and 'I' is a new one, without the key that the
// database numbers. 'name' is what a query calls it, and 'stored' what the database does. 'key' is the column of the
// numbers that the database gives, if there is one. 'selection' has every column, and 'commons' the subqueries that the
// table consists of.
#Table = [R, I](
	name      = String,
	stored    = String,
	key       = Option[String],
	columns   = Array[(String, schemas.Shape)],
	row       = schemas.#Schema[R],
	new       = schemas.#Schema[I],
	selection = #Selection[R],
	commons   = Array[(String, #Fragment)],
)

// A #Fragment is SQL with the values of its parameters, which are written '?'.
#Fragment = (text = String, values = Array[sql.Value])

// A #Column is a column of a table, of values that its schema describes.
#Column = [A](sql = #Fragment, schema = schemas.#Schema[A], stored = String, name = String)

// An #Expression is what the database computes, and the schema that reads it. A condition is an expression of 'Bool'.
#Expression = [A](sql = #Fragment, schema = schemas.#Schema[A])

// Operand is what stands for a value of each row, or of each group of rows.
Operand = [A] #Column[A] | #Expression[A]

// define returns the table that '@orm.table' describes, which the macro calls. 'key' names the column of the numbers
// that the database gives, if there is one. A 'row' that is not the schema of a record panics.
define = [R, I](
	name   : String,
	stored : String,
	key    : Option[String],
	row    : schemas.#Schema[R],
	new    : schemas.#Schema[I],
) -> #Table[R, I] {
	columns = members_of(row.shape)
	#Table(
		name      = name,
		stored    = stored,
		key       = key,
		columns   = columns,
		row       = row,
		new       = new,
		selection = record(row, arrays.map(columns, ((label, _)) { (label, plain(reference(name, label))) })),
		commons   = arrays.of(),
	)
}

// column returns the column of a table that a query calls 'table' and the database 'stored', which '@orm.table' and
// '@orm.subquery' call.
column = [A](table : String, stored : String, name : String, schema : schemas.#Schema[A]) -> #Column[A] {
	#Column(sql = plain(reference(table, name)), schema = schema, stored = stored, name = name)
}

// derived returns the table of what 'query' selects, with the columns of 'row', which '@orm.subquery' calls.
derived = [A, R](
	name    : String,
	stored  : String,
	query   : #Query[A],
	row     : schemas.#Schema[R],
	columns : Array[(String, #Fragment)],
) -> #Table[R, R] {
	body = body_of(select(query, record(row, columns)), arrays.map(columns, ((label, _)) { label }))
	#Table(..define(name, stored, #None(), row, row), commons = merge("subquery", query.commons, arrays.of((stored, body))))
}

// The members of the shape of a record, which the rows of a table are.
members_of : (schemas.Shape) -> Array[(String, schemas.Shape)] =
	  (schemas.#Object(members)) { members }
	& (schemas.#Named(shape = inner, ..)) { members_of(inner) }
	& (_) { panic("orm.define: the rows of a table are records.") }

// ---- Expressions ----

// expression returns an expression that is written in SQL, for what the other functions cannot say. Each '?' in 'text'
// takes the next of the parts: a value, or the 'sql' of a column or of another expression. Another number of parts than
// of '?' panics:
//
//     orm.expression(schemas.int, "? % ?", books.year.sql, 100)
expression = [A](schema : schemas.#Schema[A], text : String, ..parts : sql.Value | #Fragment) -> #Expression[A] {
	pieces = strings.split(text, "?")
	arguments = arrays.of(..parts)
	@if(
		arrays.length(pieces) == arrays.length(arguments) + 1,
		(),
		panic(
			"orm.expression: the count of '?' in the text is " <> show(arrays.length(pieces) - 1)
				<> ", but the value count is " <> show(arrays.length(arguments)) <> ".",
		),
	)
	rest = arrays.map(arrays.zip(arguments, arrays.skip(pieces, 1)), ((argument, piece)) {
		concat(fragment_of(argument), plain(piece))
	})
	#Expression(sql = glue(arrays.append(arrays.of(plain(arrays.at(pieces, 0))), rest), ""), schema = schema)
}

// The SQL of a part of an expression, which is a parameter unless it is SQL already.
fragment_of : (sql.Value | #Fragment) -> #Fragment =
	(fragment : #Fragment) { fragment } & (value : sql.Value) { parameter(value) }

// eq returns the condition that the operand is equal to 'value'. '#None' is equal to '#None', as in i.
eq = [A](operand : Operand[A], value : A) -> #Expression[Bool] {
	@if(
		is_null(operand.schema, value),
		truth(concat(operand.sql, plain(" is null"))),
		comparison(operand, " = ", value),
	)
}

// ne returns the condition that the operand is not equal to 'value'. '#None' is not equal to a value, as in i.
ne = [A](operand : Operand[A], value : A) -> #Expression[Bool] {
	@if(is_null(operand.schema, value), truth(concat(operand.sql, plain(" is not null"))), {
		differs = comparison(operand, " <> ", value)
		@if(can_be_null(operand.schema.shape), any_of(differs, truth(concat(operand.sql, plain(" is null")))), differs)
	})
}

// lt returns the condition that the operand is less than 'value'.
lt = [A](operand : Operand[A], value : A) -> #Expression[Bool] { comparison(operand, " < ", value) }

// le returns the condition that the operand is less than 'value', or equal to it.
le = [A](operand : Operand[A], value : A) -> #Expression[Bool] { comparison(operand, " <= ", value) }

// gt returns the condition that the operand is greater than 'value'.
gt = [A](operand : Operand[A], value : A) -> #Expression[Bool] { comparison(operand, " > ", value) }

// ge returns the condition that the operand is greater than 'value', or equal to it.
ge = [A](operand : Operand[A], value : A) -> #Expression[Bool] { comparison(operand, " >= ", value) }

// like returns the condition that the text matches 'pattern', in which '%' is any text and '_' any character. The
// database decides whether case matters: it does in PostgreSQL, and does not for the letters of ASCII in SQLite.
like = (operand : Operand[String] | Operand[Option[String]], pattern : String) -> #Expression[Bool] {
	truth(glue(arrays.of(operand.sql, parameter(pattern)), " like "))
}

// among returns the condition that the operand is one of 'values', or of those that a query selects. Nothing is one of
// none.
among = [A](operand : Operand[A], values : Array[A] | #Query[A]) -> #Expression[Bool] {
	inside = values
		|> (query : #Query[A]) { statement(query) }
		 & (items : Array[A]) { glue(arrays.map(items, (item) { parameter(encode(operand.schema, item)) }), ", ") }
	@if(inside.text == "", truth(plain("1 = 0")), truth(glue(arrays.of(operand.sql, plain(" in ("), inside, plain(")")), "")))
}

// same returns the condition that two columns are equal, as in the condition of a join. NULL is equal to nothing here,
// not even to itself.
same = [A](first : Operand[A], second : Operand[A]) -> #Expression[Bool] {
	truth(glue(arrays.of(first.sql, second.sql), " = "))
}

// exists returns the condition that the query has a row. Its conditions can mention the columns of the query around it.
exists = (query : #Query[Any]) -> #Expression[Bool] {
	truth(glue(arrays.of(plain("exists ("), statement(query), plain(")")), ""))
}

// all_of returns the condition that every one of 'conditions' holds, which none at all does.
all_of = (..conditions : Operand[Bool]) -> #Expression[Bool] { combine(arrays.of(..conditions), " and ", "1 = 1") }

// any_of returns the condition that at least one of 'conditions' holds, which none at all does not.
any_of = (..conditions : Operand[Bool]) -> #Expression[Bool] { combine(arrays.of(..conditions), " or ", "1 = 0") }

// negate returns the condition that 'operand' does not hold.
negate = (operand : Operand[Bool]) -> #Expression[Bool] { truth(glue(arrays.of(plain("not ("), operand.sql, plain(")")), "")) }

combine = (conditions : Array[Operand[Bool]], joint : String, none : String) -> #Expression[Bool] {
	truth(@if(arrays.is_empty(conditions), plain(none), parenthesize(arrays.map(conditions, (condition) { condition.sql }), joint)))
}

// The conditions, each in parentheses, with 'joint' between them.
parenthesize = (conditions : Array[#Fragment], joint : String) -> #Fragment {
	glue(arrays.map(conditions, (condition) { glue(arrays.of(plain("("), condition, plain(")")), "") }), joint)
}

comparison = [A](operand : Operand[A], operator : String, value : A) -> #Expression[Bool] {
	truth(glue(arrays.of(operand.sql, parameter(encode(operand.schema, value))), operator))
}

truth = (condition : #Fragment) -> #Expression[Bool] { #Expression(sql = condition, schema = schemas.bool) }

// Whether the value is written as NULL.
is_null = [A](schema : schemas.#Schema[A], value : A) -> Bool {
	encode(schema, value) |> (_ : #Null) { #True() } & (_) { #False() }
}

can_be_null : (schemas.Shape) -> Bool =
	  (_ : schemas.#Nullable | schemas.#Anything) { #True() }
	& (schemas.#Noted(inner, _)) { can_be_null(inner) }
	& (schemas.#Named(shape = inner, ..)) { can_be_null(inner) }
	& (schemas.#Lazy(make)) { can_be_null(make()) }
	& (_) { #False() }

// some returns a column that can be empty as one that cannot, to compare it with such a column or to let it refer to
// one. An empty one is equal to none of them, so what it reads is only for rows in which the column has a value.
some =
	[A](operand : #Column[Option[A]]) -> #Column[A] { #Column(..operand, schema = required(operand.schema)) }
	 & (operand : #Expression[Option[A]]) -> #Expression[A] { #Expression(..operand, schema = required(operand.schema)) }

// The schema of a value that is there, of a schema of one that can be missing.
required = [A](schema : schemas.#Schema[Option[A]]) -> schemas.#Schema[A] {
	schemas.#Schema(
		shape = filled(schema.shape),
		read = (document : Json) {
			schema.read(document)
			|> (#Ok(#Some(value))) { #Ok(value) }
			 & (#Ok(#None())) { #Error(arrays.of(schemas.#Issue(path = "$", message = "Expected a value, but found null."))) }
			 & (#Error(issues)) { #Error(issues) }
		},
		write = (value : A) { schema.write(#Some(value)) },
	)
}

// The shape of the values that are there.
filled : (schemas.Shape) -> schemas.Shape =
	  (schemas.#Nullable(inner)) { inner }
	& (schemas.#Noted(inner, _)) { filled(inner) }
	& (schemas.#Named(shape = inner, ..)) { filled(inner) }
	& (schemas.#Lazy(make)) { filled(make()) }
	& (shape) { shape }

// otherwise returns the value of the operand, or 'value' where there is none.
otherwise = [A](operand : Operand[Option[A]], value : A) -> #Expression[A] {
	schema = required(operand.schema)
	coalesced = glue(arrays.of(plain("coalesce("), operand.sql, plain(", "), parameter(encode(schema, value)), plain(")")), "")
	#Expression(sql = coalesced, schema = schema)
}

// count_all returns the number of rows in each group, or in all.
count_all = () -> #Expression[Int] { #Expression(sql = plain("count(*)"), schema = schemas.int) }

// count_of returns the number of rows in which the operand has a value, or with 'is_distinct', of the different values
// that it has.
count_of = [A](operand : Operand[A], is_distinct : Bool = #False()) -> #Expression[Int] {
	#Expression(sql = call(@if(is_distinct, "count(distinct ", "count("), operand.sql), schema = schemas.int)
}

// sum returns the sum of the values, or '#None' if there are none. That of a column that can be empty is
// 'orm.sum(orm.some(column))', as with 'sum_float' and 'average'.
sum = (operand : Operand[Int]) -> #Expression[Option[Int]] { aggregate("sum(", operand.sql, schemas.int) }

// sum_float returns the sum of fractions, or '#None' if there are none.
sum_float = (operand : Operand[Float]) -> #Expression[Option[Float]] { aggregate("sum(", operand.sql, schemas.float) }

// average returns the average of the values, or '#None' if there are none.
average = (operand : Operand[Int] | Operand[Float]) -> #Expression[Option[Float]] { aggregate("avg(", operand.sql, schemas.float) }

// min returns the least value, or '#None' if there is none.
min = [A](operand : Operand[A]) -> #Expression[Option[A]] { aggregate("min(", operand.sql, operand.schema) }

// max returns the greatest value, or '#None' if there is none.
max = [A](operand : Operand[A]) -> #Expression[Option[A]] { aggregate("max(", operand.sql, operand.schema) }

aggregate = [A](name : String, operand : #Fragment, schema : schemas.#Schema[A]) -> #Expression[Option[A]] {
	#Expression(sql = call(name, operand), schema = schemas.optional(schema))
}

// A call of SQL whose 'name' ends with '('.
call = (name : String, operand : #Fragment) -> #Fragment { glue(arrays.of(plain(name), operand, plain(")")), "") }

// An #Order is the order of the rows by an expression.
#Order = (sql = #Fragment, direction = "asc" | "desc")

// asc returns the order by the operand, lowest first. The database decides whether NULL is the lowest or the highest:
// the highest in PostgreSQL, and the lowest in the others.
asc = [A](operand : Operand[A]) -> #Order { #Order(sql = operand.sql, direction = "asc") }

// desc returns the order by the operand, highest first.
desc = [A](operand : Operand[A]) -> #Order { #Order(sql = operand.sql, direction = "desc") }

// ---- Queries ----

// A #Selection is what a query takes from each row. 'read' receives the values of a row, and the index of the first
// that this selection has to read.
#Selection = [A](columns = Array[#Fragment], read = (Array[sql.Value], Int) <- (#Fail[SqlError]) -> A)

// A #Query is a query whose rows are values of 'A'. The functions below refine it, and 'all', 'first', 'count', 'each',
// 'update', and 'delete' run it.
#Query = [A](
	selection = #Selection[A],
	// The tables, or the statement if the query is a combination of others.
	source     = #Fragment,
	commons    = Array[(String, #Fragment)],
	conditions = Array[#Fragment],
	groups     = Array[#Fragment],
	having     = Array[#Fragment],
	orders     = Array[#Order],
	most       = Option[Int],
	skipped    = Int,
	// How the rows are locked, if they are.
	lock     = Option[(strength = "update" | "share", others = "wait" | "skip" | "fail")],
	distinct = Bool,
	kind     = "table" | "tables" | "combination",
)

// from returns the query of every row of a table.
from = [R, I](table : #Table[R, I]) -> #Query[R] {
	#Query(
		selection  = table.selection,
		source     = source_of(table),
		commons    = table.commons,
		conditions = arrays.of(),
		groups     = arrays.of(),
		having     = arrays.of(),
		orders     = arrays.of(),
		most       = #None(),
		skipped    = 0,
		lock       = #None(),
		distinct   = #False(),
		kind       = "table",
	)
}

// where returns the query with only the rows for which the condition also holds.
where = [A](query : #Query[A], operand : Operand[Bool]) -> #Query[A] {
	#Query(..require_uncombined(query, "where"), conditions = arrays.append(query.conditions, arrays.of(operand.sql)))
}

// group_by returns the query with one row for each value of 'by'. If the query is grouped already, there is one for
// each combination of values. What the query selects is computed for each group.
group_by = [A, B](query : #Query[A], by : Operand[B]) -> #Query[A] {
	#Query(..require_uncombined(query, "group_by"), groups = arrays.append(query.groups, arrays.of(by.sql)))
}

// having returns the query with only the groups for which the condition also holds, such as
// 'orm.gt(orm.count_all(), 1)'.
having = [A](query : #Query[A], operand : Operand[Bool]) -> #Query[A] {
	#Query(..require_uncombined(query, "having"), having = arrays.append(query.having, arrays.of(operand.sql)))
}

// distinct returns the query without the rows that are equal to another one in all that it selects.
distinct = [A](query : #Query[A]) -> #Query[A] { #Query(..require_uncombined(query, "distinct"), distinct = #True()) }

// order_by returns the query with its rows sorted by 'orders', after those that it has already.
order_by = [A](query : #Query[A], ..orders : #Order) -> #Query[A] {
	#Query(..query, orders = arrays.append(query.orders, arrays.of(..orders)))
}

// limit returns the query with at most 'count' rows.
limit = [A](query : #Query[A], count : Int) -> #Query[A] { #Query(..query, most = #Some(math.max(0, count))) }

// offset returns the query without the first 'count' rows.
offset = [A](query : #Query[A], count : Int) -> #Query[A] { #Query(..query, skipped = math.max(0, count)) }

// locked returns the query that locks its rows until the transaction ends: with "update" against every other, or with
// "share" only against changes. If another transaction has a row, the query waits for it, skips the row, or fails with
// '#Busy', as 'others' says. This is how workers share a table of jobs. SQLite runs one transaction after another, so
// there the query is written without locks.
locked = [A](
	query    : #Query[A],
	strength : "update" | "share" = "update",
	others   : "wait" | "skip" | "fail" = "wait",
) -> #Query[A] {
	#Query(..query, lock = #Some((strength = strength, others = others)))
}

// join returns the query of each row of 'query' with each row of the table for which the condition 'on' holds.
join = [A, R, I](query : #Query[A], table : #Table[R, I], on : Operand[Bool]) -> #Query[(A, R)] {
	with_table(query, table, on, "join", pair(query.selection, table.selection))
}

// left_join is as 'join', but keeps a row of 'query' for which there is no row of the table, with '#None'. A selection
// of single columns of the table takes them with 'optional', since they are NULL in such a row.
left_join = [A, R, I](query : #Query[A], table : #Table[R, I], on : Operand[Bool]) -> #Query[(A, Option[R])] {
	with_table(query, table, on, "left_join", pair(query.selection, optional(table.selection)))
}

with_table = [A, B, R, I](
	query     : #Query[A],
	table     : #Table[R, I],
	on        : Operand[Bool],
	operation : "join" | "left_join",
	selection : #Selection[B],
) -> #Query[B] {
	word = operation |> ("join") { " join " } & ("left_join") { " left join " }
	#Query(
		..require_uncombined(query, operation),
		selection = selection,
		source    = glue(arrays.of(query.source, plain(word), source_of(table), plain(" on "), on.sql), ""),
		commons   = merge(operation, query.commons, table.commons),
		kind      = "tables",
	)
}

// union returns the rows of either query, without those that are equal to another one. The result can be sorted by what
// the first query selects, and limited. 'where', 'group_by', 'having', 'distinct', 'select', and the joins panic for
// it, and so does another order: make it a 'subquery' for those.
union = [A](first : #Query[A], second : #Query[A]) -> #Query[A] { combination(first, "union", second) }

// union_all returns the rows of either query, one after the other.
union_all = [A](first : #Query[A], second : #Query[A]) -> #Query[A] { combination(first, "union_all", second) }

// intersect returns the rows that both queries have, each once.
intersect = [A](first : #Query[A], second : #Query[A]) -> #Query[A] { combination(first, "intersect", second) }

// except returns the rows of the first query that the second one does not have, each once.
except = [A](first : #Query[A], second : #Query[A]) -> #Query[A] { combination(first, "except", second) }

combination = [A](
	first     : #Query[A],
	operation : "union" | "union_all" | "intersect" | "except",
	second    : #Query[A],
) -> #Query[A] {
	word = operation
		|> ("union") { " union " }
		 & ("union_all") { " union all " }
		 & ("intersect") { " intersect " }
		 & ("except") { " except " }
	#Query(
		selection  = first.selection,
		source     = glue(arrays.of(side(first), side(second)), word),
		commons    = merge(operation, first.commons, second.commons),
		conditions = arrays.of(),
		groups     = arrays.of(),
		having     = arrays.of(),
		orders     = arrays.of(),
		most       = #None(),
		skipped    = 0,
		lock       = #None(),
		distinct   = #False(),
		kind       = "combination",
	)
}

// A query as a part of a combination. SQLite allows an order, a limit, and another combination only in a subquery.
side = (query : #Query[Any]) -> #Fragment {
	body = body_of(query, positions(query))
	@if(
		query.kind == "combination" || not(arrays.is_empty(query.orders)) || query.most != #None() || query.skipped > 0,
		glue(arrays.of(plain("select * from ("), body, plain(") as \"side\"")), ""),
		body,
	)
}

// The query, if it does not combine others: the rows of a combination are not those of a table any more, so
// 'operation' panics for one.
require_uncombined = [A](query : #Query[A], operation : String) -> #Query[A] {
	@if(
		query.kind == "combination",
		panic("orm." <> operation <> ": the query combines others. Use it through '@orm.subquery'."),
		query,
	)
}

// only returns the selection of one column, or of one expression.
only = [A](operand : Operand[A]) -> #Selection[A] {
	load = sql.to_json(operand.schema.shape)
	#Selection(
		columns = arrays.of(operand.sql),
		read    = (values, from) { validate(operand.schema, load(arrays.at(values, from))) },
	)
}

// whole returns the selection of every column of a table.
whole = [R, I](table : #Table[R, I]) -> #Selection[R] { table.selection }

// record returns the selection of a record of the columns, which '@orm.fields' and '@orm.subquery' call.
record = [R](row : schemas.#Schema[R], columns : Array[(String, #Fragment)]) -> #Selection[R] {
	document = sql.record_of(members_of(row.shape))
	#Selection(
		columns = arrays.map(columns, ((_, fragment)) { fragment }),
		read    = (values, from) { validate(row, document(values, from)) },
	)
}

// pair returns the two selections together. More are pairs of pairs.
pair = [A, B](first : #Selection[A], second : #Selection[B]) -> #Selection[(A, B)] {
	before = arrays.length(first.columns)
	#Selection(
		columns = arrays.append(first.columns, second.columns),
		read    = (values, from) { (first.read(values, from), second.read(values, from + before)) },
	)
}

// optional returns the selection that is '#None' where all its columns are NULL, as those of a row that a left join did
// not find are.
optional = [A](selection : #Selection[A]) -> #Selection[Option[A]] {
	count = arrays.length(selection.columns)
	#Selection(
		columns = selection.columns,
		read = (values, from) {
			is_empty = arrays.all(arrays.range(from, from + count), (index) {
				arrays.at(values, index) |> (_ : #Null) { #True() } & (_) { #False() }
			})
			@if(is_empty, #None(), #Some(selection.read(values, from)))
		},
	)
}

// select returns the query that takes from each row only what the selection does.
select = [A, B](query : #Query[A], selection : #Selection[B]) -> #Query[B] {
	#Query(..require_uncombined(query, "select"), selection = selection)
}

// all returns the rows of the query.
all = [A](query : #Query[A]) -> Array[A] {
	arrays.map(run(statement(suited(query))).rows, (values) { query.selection.read(values, 0) })
}

// first returns the first row of the query, if there is one.
first = [A](query : #Query[A]) -> Option[A] {
	arrays.get(all(#Query(..query, most = #Some(@if(query.most == #Some(0), 0, 1)))), 0)
}

// count returns the number of rows of the query.
count = (query : #Query[Any]) -> Int {
	inside = #Query(..suited(query), orders = @if(query.most == #None() && query.skipped == 0, arrays.of(), query.orders))
	counted = glue(
		arrays.of(with_commons(query.commons), plain("select count(*) from ("), body_of(inside, positions(query)), plain(") as \"counted\"")),
		"",
	)
	first_number(run(counted))
}

// each calls 'action' with each row of the query, one after the other, and never holds more than some of them, however
// many there are. 'action' has to use another connection for statements of its own, so it cannot run any in a
// transaction.
each = [A, N](query : #Query[A], action : (A) <- (..N) -> ()) <- (db : #Sql) -> () {
	fragment = statement(suited(query))
	db.stream(fragment.text, fragment.values, (part : sql.#Answer) {
		arrays.each(part.rows, (values) { action(query.selection.read(values, 0)) })
	})
}

// with_many returns each of the rows, such as authors, with the rows of 'query' that belong to it, such as their books:
// those in which 'column' is its key. They have the order of the query. It takes one statement for every few thousand
// rows:
//
//     orm.with_many(orm.all(orm.from(authors.all)), (author) { author.id }, orm.from(books.all), books.author)
with_many = [A, K, B, N](
	rows   : Array[A],
	key    : (A) <- (..N) -> K,
	query  : #Query[B],
	column : Operand[K],
) -> Array[(A, Array[B])] {
	keyed = arrays.map(rows, (row) { (encode(column.schema, key(row)), row) })
	related = arrays.chunks(arrays.distinct(arrays.map(keyed, ((value, _)) { value })), keys_per_statement)
		|> arrays.flat_map((keys) {
			inside = glue(arrays.map(keys, parameter), ", ")
			query
			|> where(truth(glue(arrays.of(column.sql, plain(" in ("), inside, plain(")")), "")))
			|> select(pair(only(column), query.selection))
			|> all
		})
	groups = maps.from_array(arrays.group_by(related, ((value, _)) { encode(column.schema, value) }))
	arrays.map(keyed, ((value, row)) {
		(row, arrays.map(maps.get_or(groups, value, arrays.of()), ((_, own)) { own }))
	})
}

// The most keys that one statement of 'with_many' asks for.
keys_per_statement = 5000

// ---- Statements ----

// statement returns the SQL of a query, to look at it, or to ask the database how it runs it.
statement = (query : #Query[Any]) -> #Fragment { concat(with_commons(query.commons), body_of(query, arrays.of())) }

// The query as this database takes it.
suited = [A](query : #Query[A]) <- (db : #Sql) -> #Query[A] {
	@if(db.dialect.locks_rows, query, #Query(..query, lock = #None()))
}

with_commons = (commons : Array[(String, #Fragment)]) -> #Fragment {
	list_clause("with ", arrays.map(commons, ((name, body)) {
		glue(arrays.of(plain(quote(name) <> " as ("), body, plain(")")), "")
	}), " ")
}

// The statement without its subqueries. The names, if there are any, are those of the columns.
body_of = (query : #Query[Any], names : Array[String]) -> #Fragment {
	columns = @if(
		arrays.is_empty(names),
		query.selection.columns,
		arrays.map_indexed(query.selection.columns, (index, column) {
			concat(column, plain(" as " <> quote(arrays.at(names, index))))
		}),
	)
	chosen = @if(
		query.kind == "combination",
		arrays.of(query.source),
		arrays.of(
			plain(@if(query.distinct, "select distinct ", "select ")),
			glue(columns, ", "),
			plain(" from "),
			query.source,
			condition_clause(" where ", query.conditions),
			list_clause(" group by ", query.groups, ""),
			condition_clause(" having ", query.having),
		),
	)
	orders = arrays.map(query.orders, (order) { concat(order_expression(query, order), plain(" " <> order.direction)) })
	lock = query.lock |> options.map((lock) { lock_clause(..lock) }) |> options.default_value("")
	glue(arrays.append(chosen, arrays.of(list_clause(" order by ", orders, ""), plain(window(query.most, query.skipped) <> lock))), "")
}

// The clause that takes a window of the rows, as in 'limit 10 offset 20'.
window = (most : Option[Int], skipped : Int) -> String {
	// SQLite and MySQL take an offset only after a limit.
	limit_clause = @if(most == #None() && skipped == 0, "", " limit " <> show(options.default_value(most, math.max_int)))
	limit_clause <> @if(skipped == 0, "", " offset " <> show(skipped))
}

lock_clause = (strength : "update" | "share", others : "wait" | "skip" | "fail") -> String {
	" for " <> strength <> {
		others
		|> ("wait") { "" }
		 & ("skip") { " skip locked" }
		 & ("fail") { " nowait" }
	}
}

// The expression of an order. The rows of a combination have no table, so they are sorted by the position of a column.
order_expression = (query : #Query[Any], order : #Order) -> #Fragment {
	@if(
		query.kind == "combination",
		arrays.find_index(query.selection.columns, (column) { column == order.sql })
		|> (#Some(index)) { plain(show(index + 1)) }
		 & (#None()) {
			panic("orm.order_by: a combination of queries is sorted by what they select, and not by '" <> order.sql.text <> "'.")
		 },
		order.sql,
	)
}

// The names that the columns of a part of a combination get.
positions = (query : #Query[Any]) -> Array[String] {
	arrays.init(arrays.length(query.selection.columns), (index) { "c" <> show(index) })
}

condition_clause = (word : String, conditions : Array[#Fragment]) -> #Fragment {
	arrays.length(conditions)
	|> (0) { plain("") }
	 & (1) { concat(plain(word), arrays.at(conditions, 0)) }
	 & (_) { concat(plain(word), parenthesize(conditions, " and ")) }
}

// The items with commas between them, after 'word' and before 'after', or nothing if there are no items.
list_clause = (word : String, items : Array[#Fragment], after : String) -> #Fragment {
	@if(arrays.is_empty(items), plain(""), glue(arrays.of(plain(word), glue(items, ", "), plain(after)), ""))
}

// The subqueries of two queries, each once. Two of one name that differ make 'operation' panic.
merge = (operation : String, commons : Array[(String, #Fragment)], more : Array[(String, #Fragment)]) -> Array[(String, #Fragment)] {
	arrays.append(commons, arrays.filter(more, (common) {
		arrays.find(commons, ((name, _)) { name == common.0 })
		|> (#None()) { #True() }
		 & (#Some(known)) {
			@if(known == common, #False(), panic("orm." <> operation <> ": two subqueries are named '" <> common.0 <> "'."))
		 }
	}))
}

run = (fragment : #Fragment) <- (db : #Sql) -> sql.#Answer { db.run(fragment.text, fragment.values) }

first_number = (answer : sql.#Answer) -> Int {
	arrays.at(arrays.at(answer.rows, 0), 0) |> (number : Int) { number } & (_) { 0 }
}

plain = (text : String) -> #Fragment { #Fragment(text = text, values = arrays.of()) }

parameter = (value : sql.Value) -> #Fragment { #Fragment(text = "?", values = arrays.of(value)) }

concat = (first : #Fragment, second : #Fragment) -> #Fragment {
	#Fragment(text = first.text <> second.text, values = arrays.append(first.values, second.values))
}

glue = (parts : Array[#Fragment], separator : String) -> #Fragment {
	#Fragment(
		text   = strings.join(arrays.map(parts, (part) { part.text }), separator),
		values = arrays.flat_map(parts, (part) { part.values }),
	)
}

// ---- Changes ----

// insert adds a row, and returns the number that the database gave its key, or 0 if the table has no key.
insert = [R, I](table : #Table[R, I], value : I) <- (db : #Sql) -> Int {
	fragment = insertion(table, arrays.of(value))
	table.key
	|> (#Some(key) ? db.dialect.returning) { first_number(run(concat(fragment, plain(" returning " <> quote(key))))) }
	 & (#Some(_)) { options.default_value(run(fragment).id, 0) }
	 & (#None()) {
		_ = run(fragment)
		0
	 }
}

// insert_returning adds a row, and returns it as the database has it, with its key. MySQL cannot do this.
insert_returning = [R, I](table : #Table[R, I], value : I) -> R {
	run_returning(insertion(table, arrays.of(value)), written_columns(table)) |> arrays.at(0)
}

// insert_all adds several rows, all of them or none.
insert_all = [R, I](table : #Table[R, I], values : Array[I]) <- (db : #Sql) -> () {
	width = arrays.length(members_of(table.new.shape))
	// Rows that are only their keys are written one by one.
	size = @if(width == 0, 1, math.max(1, math.min(rows_per_statement, values_per_statement / width)))
	add = (rows : Array[I]) {
		_ = run(insertion(table, rows))
		()
	}
	arrays.length(values)
	|> (0) { () }
	 & (count ? count <= size) { add(values) }
	 & (_) { db.transaction(() { arrays.each(arrays.chunks(values, size), add) }) }
}

// The most rows and values of one statement of 'insert_all'. SQLite takes at most 32,766 values in one statement, and
// the other databases 65,535.
rows_per_statement = 1000
values_per_statement = 30000

// insert_new adds a row unless there is one already that has the same values in the columns of the constraint 'by',
// which is 'unique' or 'primary', and reports whether it did.
insert_new = [R, I](table : #Table[R, I], value : I, by : #Constraint) <- (db : #Sql, _ : #Fail[SqlError]) -> Bool {
	fragment = insertion(table, arrays.of(value))
	db.dialect.instead(arrays.map(by.columns, quote), arrays.of())
	|> (#Some(unless)) { run(concat(fragment, plain(unless))).changed > 0 }
	 & (#None()) {
		catch(() { run(fragment) })
		|> (#Ok(_)) { #True() }
		 & (#Error(sql.#Violation(constraint = "unique", ..))) { #False() }
		 & (#Error(failure)) { raise(failure) }
	 }
}

// upsert adds a row, or if there is one already that has the same values in the columns of the constraint 'by', which
// is 'unique' or 'primary', changes that one. Without 'changes', it takes over all the values. A change can use the
// value that the column has, and the one that it was to receive:
//
//     one_per_isbn = orm.unique(stock.isbn)
//     sum = orm.expression(schemas.int, "? + ?", stock.copies.sql, orm.proposed(stock.copies).sql)
//     orm.upsert(stock.all, (isbn = "0141439580", copies = 3), one_per_isbn, orm.set_to(stock.copies, sum))
upsert = [R, I](table : #Table[R, I], value : I, by : #Constraint, ..changes : #Change) <- (db : #Sql) -> () {
	others = arrays.filter(names_of(table.new.shape), (name) { not(arrays.contains(by.columns, name)) })
	taken = arrays.map(@if(arrays.is_empty(others), by.columns, others), (name) {
		#Change(column = name, sql = plain(db.dialect.proposed(quote(name))))
	})
	requested = arrays.of(..changes)
	assignments = arrays.map(@if(arrays.is_empty(requested), taken, requested), assignment)
	// With changes, a dialect always has a statement.
	instead = options.or_panic(db.dialect.instead(
		arrays.map(by.columns, quote),
		arrays.map(assignments, (fragment) { fragment.text }),
	))
	values = arrays.flat_map(assignments, (fragment) { fragment.values })
	_ = run(concat(insertion(table, arrays.of(value)), #Fragment(text = instead, values = values)))
	()
}

// proposed returns, in a change of 'upsert', the value that the column would have received.
proposed = [A](column : #Column[A]) <- (db : #Sql) -> #Expression[A] {
	#Expression(sql = plain(db.dialect.proposed(quote(column.name))), schema = column.schema)
}

// The statement that adds the rows.
insertion = [R, I](table : #Table[R, I], rows : Array[I]) <- (db : #Sql) -> #Fragment {
	members = members_of(table.new.shape)
	tuples = arrays.map(rows, (row) {
		document = table.new.write(row)
			|> (object : #Map[String, Json]) { object }
			 & (_) { panic("orm.insert: a new row is a record.") }
		values = arrays.map(members, ((name, shape)) { parameter(sql.from_json(maps.get_or(document, name, #Null()), shape)) })
		list_clause("(", values, ")")
	})
	names = arrays.map(members, ((name, _)) { plain(quote(name)) })
	@if(
		arrays.is_empty(members),
		plain("insert into " <> quote(table.stored) <> " " <> db.dialect.no_values),
		glue(arrays.of(plain("insert into " <> quote(table.stored)), list_clause(" (", names, ") values "), glue(tuples, ", ")), ""),
	)
}

// A #Change is a new value for a column.
#Change = (column = String, sql = #Fragment)

// set returns the change of a column to 'value'.
set = [A](column : #Column[A], value : A) -> #Change {
	#Change(column = column.name, sql = parameter(encode(column.schema, value)))
}

// set_to returns the change of a column to what the database computes, such as
// 'orm.expression(schemas.int, "? + 1", counter.total.sql)'.
set_to = [A](column : #Column[A], value : Operand[A]) -> #Change { #Change(column = column.name, sql = value.sql) }

assignment = (change : #Change) -> #Fragment { concat(plain(quote(change.column) <> " = "), change.sql) }

// update changes the rows of the query, which takes a whole table, and returns how many there were. A query with what
// no change of rows can have, such as a join or a limit, panics.
update = (query : #Query[Any], ..changes : #Change) -> Int {
	list = arrays.of(..changes)
	@if(arrays.is_empty(list), 0, run(update_statement(query, list)).changed)
}

// update_returning changes the rows of the query as 'update' does, and returns them as they are then. There must be a
// change. MySQL cannot do this.
update_returning = [A](query : #Query[A], ..changes : #Change) -> Array[A] {
	run_returning(update_statement(query, arrays.of(..changes)), query.selection)
}

update_statement = (query : #Query[Any], changes : Array[#Change]) -> #Fragment {
	require_table(query, "update")
	glue(
		arrays.of(
			with_commons(query.commons),
			plain("update "),
			query.source,
			plain(" set "),
			glue(arrays.map(changes, assignment), ", "),
			condition_clause(" where ", query.conditions),
		),
		"",
	)
}

// delete removes the rows of the query, which takes a whole table, and returns how many there were. It panics for the
// queries that 'update' panics for.
delete = (query : #Query[Any]) -> Int { run(delete_statement(query)).changed }

// delete_returning removes the rows of the query as 'delete' does, and returns them. MySQL cannot do this.
delete_returning = [A](query : #Query[A]) -> Array[A] { run_returning(delete_statement(query), query.selection) }

delete_statement = (query : #Query[Any]) -> #Fragment {
	require_table(query, "delete")
	glue(arrays.of(with_commons(query.commons), plain("delete from "), query.source, condition_clause(" where ", query.conditions)), "")
}

// Panics unless the query takes a whole table, without what a statement that changes rows cannot do.
require_table = (query : #Query[Any], operation : String) {
	is_whole = arrays.is_empty(query.groups) && not(query.distinct) && query.lock == #None()
		&& query.most == #None() && query.skipped == 0
	@if(
		query.kind == "table" && is_whole,
		(),
		panic("orm." <> operation <> ": the query cannot have joins, groups, 'distinct', a lock, a limit, or an offset."),
	)
}

run_returning = [A](fragment : #Fragment, selection : #Selection[A]) -> Array[A] {
	answer = run(glue(arrays.of(fragment, plain(" returning "), glue(selection.columns, ", ")), ""))
	arrays.map(answer.rows, (values) { selection.read(values, 0) })
}

// Every column of a table, by the name that the database has for it.
written_columns = [R, I](table : #Table[R, I]) -> #Selection[R] {
	record(table.row, arrays.map(table.columns, ((name, _)) { (name, plain(quote(name))) }))
}

// ---- The definition of tables ----

// A #Constraint is what a table requires of its columns beyond their types. 'clause' follows the names of the columns,
// and 'target' is the table and the column that a foreign key refers to.
#Constraint = (
	table   = String,
	columns = Array[String],
	kind    = "unique" | "primary key" | "foreign key" | "index",
	clause  = String,
	target  = Option[(String, String)],
)

// unique returns the constraint that no two rows have the same value in the column.
unique = [A](column : #Column[A]) -> #Constraint { constraint(column.stored, column.name, "unique") }

// primary returns the constraint that the column identifies the row, in a table without a key that the database
// numbers.
primary = [A](column : #Column[A]) -> #Constraint { constraint(column.stored, column.name, "primary key") }

// references returns the constraint that a value of 'column' is one of 'target', which is a key or unique. 'removed'
// says what happens to the row when the one it refers to is removed: "cascade" removes it too, and "set null" empties
// the column. A column that can be empty refers with 'orm.some'.
references = [A](
	column  : #Column[A],
	target  : #Column[A],
	removed : "" | "cascade" | "set null" = "",
) -> #Constraint {
	rule = @if(removed == "", "", " on delete " <> removed)
	clause = " references " <> quote(target.stored) <> " (" <> quote(target.name) <> ")" <> rule
	constraint(column.stored, column.name, "foreign key", clause = clause, target = #Some((target.stored, target.name)))
}

// index returns an index on the column, which makes looking rows up by it fast.
index = [A](column : #Column[A]) -> #Constraint { constraint(column.stored, column.name, "index") }

// together returns a constraint of 'unique', 'primary', or 'index' with one more column, such as
// 'orm.unique(seat.row) |> orm.together(seat.number)': the columns together have no value twice, or are looked up
// together. It panics for a foreign key, and for a column of another table.
together = [A](constraint : #Constraint, column : #Column[A]) -> #Constraint {
	@if(
		constraint.kind != "foreign key" && constraint.table == column.stored,
		#Constraint(..constraint, columns = arrays.append(constraint.columns, arrays.of(column.name))),
		panic("orm.together: '" <> column.stored <> "." <> column.name <> "' cannot be a part of this constraint."),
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

// Panics in 'operation' if a constraint is not of the table.
require_own = (operation : String, table : String, constraints : Array[#Constraint]) {
	arrays.each(constraints, (constraint) {
		@if(
			constraint.table == table,
			(),
			panic(
				"orm." <> operation <> ": the constraint on '" <> constraint.table <> "." <> arrays.at(constraint.columns, 0)
					<> "' is not of the table '" <> table <> "'.",
			),
		)
	})
}

// definition returns the SQL that creates the table and its indexes, if they are not there, in the words of the
// database. A constraint of another table panics.
definition = [R, I](table : #Table[R, I], ..constraints : #Constraint) <- (db : #Sql) -> String {
	list = arrays.of(..constraints)
	require_own("definition", table.stored, list)
	columns = arrays.map(table.columns, ((name, shape)) {
		quote(name) <> " " <> @if(table.key == #Some(name), db.dialect.key, declaration(shape))
	})
	(separate, inside) = arrays.partition(list, (constraint) {
		constraint.kind == "index" && not(db.dialect.declares_indexes)
	})
	rules = arrays.map(inside, (constraint) {
		constraint.kind <> @if(constraint.kind == "index", " " <> index_name(constraint), "") <> column_list(constraint)
			<> constraint.clause
	})
	indexes = arrays.map(separate, (constraint) {
		"; create index if not exists " <> index_name(constraint) <> " on " <> quote(table.stored) <> column_list(constraint)
	})
	"create table if not exists " <> quote(table.stored) <> " (" <> strings.join(arrays.append(columns, rules), ", ") <> ")"
		<> db.dialect.options
		<> strings.join(indexes, "")
}

index_name = (constraint : #Constraint) -> String {
	quote(strings.join(arrays.append(arrays.of(constraint.table), constraint.columns), "_"))
}

column_list = (constraint : #Constraint) -> String { " (" <> strings.join(arrays.map(constraint.columns, quote), ", ") <> ")" }

// create creates the table and its indexes, if they are not there. Programs that start at the same time wait for each
// other. A database that has data is changed by 'sql.migrate'.
create = [R, I](table : #Table[R, I], ..constraints : #Constraint) <- (db : #Sql) -> () {
	sql.exclusively(() { db.script(definition(table, ..constraints)) })
}

// check raises '#Rejected' unless the database has the table with these columns, of these types and as free to be NULL,
// and with this key, so that a program whose definition and database differ stops at its start. More columns in the
// database are not looked at.
check = [R, I](table : #Table[R, I]) <- (db : #Sql, _ : #Fail[SqlError]) -> () {
	described = db.run(db.dialect.columns, arrays.of(table.stored)).rows
	arrays.each(table.columns, ((name, shape)) {
		how = arrays.find(described, (column) { arrays.at(column, 0) == name })
			|> (#Some(column)) { difference(shape, column, is_key = table.key == #Some(name)) }
			 & (#None()) { #Some("is not in the database") }
		options.each(how, (reason) {
			raise(sql.#Rejected(message = "The column '" <> table.stored <> "." <> name <> "' " <> reason <> "."))
		})
	})
}

// migration returns the SQL that adds what the database lacks of the table, its columns and the constraints that are
// given, or all of it, to be the next step of 'sql.migrate'. What it cannot do safely is a comment that says what to
// do: a column that differs, or that only the database has, which can be one with another name, a column that has no
// value for the rows that are there, and a constraint that the database cannot add to them. It is empty if there is
// nothing to do. A constraint of another table panics.
migration = [R, I](table : #Table[R, I], ..constraints : #Constraint) <- (db : #Sql) -> String {
	list = arrays.of(..constraints)
	require_own("migration", table.stored, list)
	described = db.run(db.dialect.columns, arrays.of(table.stored)).rows
	@if(arrays.is_empty(described), definition(table, ..constraints), strings.join(amendments(table, list, described), "\n"))
}

// The statements and comments that bring a table that is there, with the columns that the database describes, to its
// definition.
amendments = [R, I](table : #Table[R, I], constraints : Array[#Constraint], described : Array[Array[sql.Value]]) <- (
	_ : #Sql,
) -> Array[String] {
	arrays.concat(arrays.of(
		column_changes(table, constraints, described),
		constraint_changes(table, constraints, described),
		unknown_columns(table, described),
	))
}

// The comments on the columns that differ, and the statements that add those that the database lacks.
column_changes = [R, I](table : #Table[R, I], constraints : Array[#Constraint], described : Array[Array[sql.Value]]) <- (
	_ : #Sql,
) -> Array[String] {
	arrays.choose(table.columns, ((name, shape)) {
		arrays.find(described, (column) { arrays.at(column, 0) == name })
		|> (#Some(column)) {
			options.map(difference(shape, column, is_key = table.key == #Some(name)), (how) { note(table.stored, name, how) })
		}
		 & (#None()) { #Some(addition(table.stored, (name, shape), constraints)) }
	})
}

// The statements that add the constraints that the database lacks, and the comments on those that it cannot add.
constraint_changes = [R, I](
	table       : #Table[R, I],
	constraints : Array[#Constraint],
	described   : Array[Array[sql.Value]],
) <- (db : #Sql) -> Array[String] {
	stored = arrays.map(described, (column) { text_of(arrays.at(column, 0)) })
	added = arrays.filter(table.columns, ((name, _)) { not(arrays.contains(stored, name)) })
	added_names = arrays.map(added, ((name, _)) { name })
	blocked = arrays.choose(added, (member) { @if(obstacle(member, constraints) == #None(), #None(), #Some(member.0)) })
	key_columns = arrays.choose(described, (column) {
		@if(arrays.at(column, 3) == 1, #Some(text_of(arrays.at(column, 0))), #None())
	})
	indexes = indexes_of(table.stored)
	foreign_keys = references_of(table.stored)
	arrays.choose(constraints, (constraint) {
		on = quote(table.stored) <> column_list(constraint)
		arrays.find(constraint.columns, (column) { arrays.contains(blocked, column) })
		|> (#Some(column)) { #Some("-- The " <> constraint.kind <> " of " <> on <> " waits for the column '" <> column <> "'.") }
		 & (#None()) {
			constraint.kind
			|> ("unique") {
				is_there = is_same_set(key_columns, constraint.columns)
					|| arrays.exists(indexes, ((is_unique, columns)) { is_unique && is_same_set(columns, constraint.columns) })
				// Every row that is there gets the same value in a new column with a default.
				is_equal = arrays.all(constraint.columns, (column) {
					arrays.contains(added_names, column) && has_default(table.columns, column)
				})
				create_index = "create unique index " <> index_name(constraint) <> " on " <> on <> ";"
				@if(
					is_there,
					#None(),
					@if(
						is_equal,
						#Some("-- The rows that are there have the same value: give them their own, then run: " <> create_index),
						#Some(create_index),
					),
				)
			}
			 & ("index") {
				is_there = begins_with(key_columns, constraint.columns)
					|| arrays.exists(indexes, ((_, columns)) { begins_with(columns, constraint.columns) })
				@if(is_there, #None(), #Some("create index " <> index_name(constraint) <> " on " <> on <> ";"))
			 }
			 & ("foreign key") {
				column = arrays.at(constraint.columns, 0)
				is_there = constraint.target
					|> (#Some(target)) { arrays.contains(foreign_keys, (column, target)) }
					 & (#None()) { #False() }
				@if(
					// SQLite adds the key with its column, or not at all.
					is_there || not(db.dialect.alters_keys) && arrays.contains(added_names, column),
					#None(),
					@if(
						db.dialect.alters_keys,
						#Some("alter table " <> quote(table.stored) <> " add foreign key" <> column_list(constraint) <> constraint.clause <> ";"),
						#Some("-- SQLite cannot add a foreign key to '" <> column <> "', which is there: make the table anew in a step of your own."),
					),
				)
			 }
			 & ("primary key") {
				@if(
					is_same_set(key_columns, constraint.columns),
					#None(),
					#Some("-- The primary key " <> on <> " cannot be changed: make the table anew."),
				)
			 }
		 }
	})
}

// The comments on the columns that only the database has.
unknown_columns = [R, I](table : #Table[R, I], described : Array[Array[sql.Value]]) -> Array[String] {
	known = names_of(table.row.shape)
	arrays.choose(described, (column) {
		name = text_of(arrays.at(column, 0))
		@if(arrays.contains(known, name), #None(), #Some(note(table.stored, name, "is only in the database")))
	})
}

// A comment about a column.
note = (table : String, column : String, how : String) -> String { "-- '" <> table <> "." <> column <> "' " <> how <> "." }

// The statement that adds a column, or the comment that says why it cannot be added to the rows that are there.
addition = (table : String, member : (String, schemas.Shape), constraints : Array[#Constraint]) <- (_ : #Sql) -> String {
	(name, shape) = member
	obstacle(member, constraints)
	|> (#Some(reason)) { note(table, name, reason) }
	 & (#None()) {
		"alter table " <> quote(table) <> " add column " <> quote(name) <> " " <> declaration(shape)
			<> inline_key(name, constraints) <> ";"
	 }
}

// Why a column cannot be added to a table that has rows, if it cannot.
obstacle = (member : (String, schemas.Shape), constraints : Array[#Constraint]) <- (db : #Sql) -> Option[String] {
	(name, shape) = member
	has_foreign_key = arrays.exists(constraints, (constraint) {
		constraint.kind == "foreign key" && arrays.contains(constraint.columns, name)
	})
	has_value = default_of(shape) != #None()
	@if(
		can_be_null(shape) || has_value,
		@if(
			has_foreign_key && has_value && not(db.dialect.alters_keys),
			#Some("cannot be added to SQLite with both a default and a foreign key: add it without the default"),
			#None(),
		),
		#Some("has no value for the rows that are there: give its schema a default, as 'schemas.default' does, or add it as optional and fill it in a step of your own"),
	)
}

// The foreign key that SQLite takes with the column, because it cannot add one later.
inline_key = (name : String, constraints : Array[#Constraint]) <- (db : #Sql) -> String {
	clauses = arrays.choose(constraints, (constraint) {
		@if(constraint.kind == "foreign key" && arrays.contains(constraint.columns, name), #Some(constraint.clause), #None())
	})
	@if(db.dialect.alters_keys, "", strings.join(clauses, ""))
}

// Whether each index of the table is unique, and its columns in order.
indexes_of = (table : String) <- (db : #Sql) -> Array[(Bool, Array[String])] {
	arrays.group_by(db.run(db.dialect.indexes, arrays.of(table)).rows, (row) { text_of(arrays.at(row, 0)) })
	|> arrays.map(((_, parts)) {
		(arrays.at(arrays.at(parts, 0), 1) == 1, arrays.map(parts, (part) { text_of(arrays.at(part, 2)) }))
	})
}

// Each column of the table that refers to a column of a table.
references_of = (table : String) <- (db : #Sql) -> Array[(String, (String, String))] {
	arrays.map(db.run(db.dialect.foreign_keys, arrays.of(table)).rows, (row) {
		(text_of(arrays.at(row, 0)), (text_of(arrays.at(row, 1)), text_of(arrays.at(row, 2))))
	})
}

has_default = (columns : Array[(String, schemas.Shape)], column : String) -> Bool {
	arrays.exists(columns, ((name, shape)) { name == column && default_of(shape) != #None() })
}

is_same_set = (first : Array[String], second : Array[String]) -> Bool {
	arrays.length(first) == arrays.length(second) && arrays.all(second, (name) { arrays.contains(first, name) })
}

// Whether the columns start with these, so that an index on them serves a lookup by these.
begins_with = (columns : Array[String], start : Array[String]) -> Bool { arrays.take(columns, arrays.length(start)) == start }

// How the column that the database describes, by its name, type, 'not null', and 'primary key', differs from one of the
// shape, if it does.
difference = (shape : schemas.Shape, column : Array[sql.Value], is_key : Bool) <- (db : #Sql) -> Option[String] {
	wanted = @if(is_key, db.dialect.kind("integer", #None()), type_of(shape))
	actual = text_of(arrays.at(column, 1))
	is_required = is_key || not(can_be_null(shape))
	is_not_null = arrays.at(column, 2) == 1
	actual
	|> (_ ? not(db.dialect.fits(wanted, actual))) {
		#Some("holds " <> actual <> " in the database, and " <> wanted <> " in the program")
	}
	 & (_ ? is_key && arrays.at(column, 3) != 1) { #Some("is not the primary key in the database") }
	 & (_ ? is_required && not(is_not_null)) { #Some("can be NULL in the database, but not in the program") }
	 & (_ ? is_not_null && not(is_required)) { #Some("cannot be NULL in the database, but can in the program") }
	 & (_) { #None() }
}

text_of : (sql.Value) -> String = (text : String) { text } & (_) { "" }

// The declaration of a column: its type, whether it can be NULL, and its default.
declaration = (shape : schemas.Shape) -> String {
	type_of(shape) <> @if(can_be_null(shape), "", " not null") <> {
		default_of(shape) |> (#Some(value)) { " default (" <> literal(value, shape) <> ")" } & (#None()) { "" }
	}
}

default_of : (schemas.Shape) -> Option[Json] =
	  (schemas.#Noted(_, schemas.#Default(value))) { #Some(value) }
	& (schemas.#Noted(inner, _)) { default_of(inner) }
	& (schemas.#Named(shape = inner, ..)) { default_of(inner) }
	& (schemas.#Lazy(make)) { default_of(make()) }
	& (_) { #None() }

// The type of a column that holds values of the shape.
type_of = (shape : schemas.Shape) <- (db : #Sql) -> String { db.dialect.kind(sql.kind_of(shape), max_length_of(shape)) }

// The most characters of a text, if the schema limits them. A column cannot have room for no character, so a limit of 0
// does not count.
max_length_of : (schemas.Shape) -> Option[Int] =
	  (schemas.#Noted(_, schemas.#MaxLength(length))) { positive(length) }
	& (schemas.#Noted(inner, _)) { max_length_of(inner) }
	& (schemas.#Named(shape = inner, ..)) { max_length_of(inner) }
	& (schemas.#Lazy(make)) { max_length_of(make()) }
	& (schemas.#Nullable(inner)) { max_length_of(inner) }
	& (schemas.#Choice(values)) {
		positive(arrays.fold(values, 0, (most, value) {
			value |> (text : String) { math.max(most, strings.length(text)) } & (_) { most }
		}))
	}
	& (_) { #None() }

positive = (length : Int) -> Option[Int] { @if(length > 0, #Some(length), #None()) }

// The default of a column as SQL writes it.
literal = (value : Json, shape : schemas.Shape) <- (db : #Sql) -> String {
	value
	|> (flag : Bool) { @if(flag, "true", "false") }
	 & (_) {
		sql.from_json(value, shape)
		|> (number : Int | Float) { show(number) }
		 & (text : String) { db.dialect.text(text) }
		 & (data : Bytes) { db.dialect.bytes(encoding.to_hex(data)) }
		 & (moment : #Instant) { db.dialect.text(time.format(moment, db.dialect.time)) }
		 & (number : #Decimal) { db.dialect.text(decimals.to_text(number)) }
		 & (_ : #Null) { "null" }
	 }
}

// ---- Helpers ----

// The value of a column that holds what the schema writes for 'value'.
encode = [A](schema : schemas.#Schema[A], value : A) -> sql.Value { sql.from_json(schema.write(value), schema.shape) }

// The value that the schema reads from a document, which has to fit it.
validate = [A](schema : schemas.#Schema[A], document : Json) <- (_ : #Fail[SqlError]) -> A {
	schemas.validate(schema, document)
	|> (#Ok(value)) { value }
	 & (#Error(issues)) { raise(sql.#Mismatch(issues = issues)) }
}

names_of = (shape : schemas.Shape) -> Array[String] { arrays.map(members_of(shape), ((name, _)) { name }) }

quote = (name : String) -> String { "\"" <> strings.replace(name, "\"", "\"\"") <> "\"" }

reference = (table : String, name : String) -> String { quote(table) <> "." <> quote(name) }

// The table as a query names it.
source_of = [R, I](table : #Table[R, I]) -> #Fragment {
	plain(@if(table.name == table.stored, quote(table.stored), quote(table.stored) <> " as " <> quote(table.name)))
}
