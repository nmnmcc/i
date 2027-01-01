# MySQL and MariaDB

The driver of MySQL and MariaDB for [`std/sql` and `std/sql/orm`](../std#database), on
[MariaDB Connector/C](https://mariadb.com/docs/connectors/mariadb-connector-c). Install its headers and library so that
`pkg-config --cflags --libs libmariadb` finds them. The i package comes with the toolchain. Add it to `i.toml` as follows.

```toml
[dependencies]
mysql = { toolchain = true }
```

```i
(
	mysql/mysql,
)

main = () {
	mysql.open("mysql://ada:secret@localhost/library", () {
		print(show(sql.all(schemas.string, "select title from book where year < ?", 1900)))
	})
}
```

A URL has the form `mysql://user:password@host:3306/database`. It can end with parameters, which have the names that the
programs of MySQL give them: `ssl-mode`, `ssl-ca`, `ssl-cert`, `ssl-key`, `tls-version`, `get-server-public-key`,
`connect-timeout`, `compression`, and `socket`. The driver rejects unknown settings. Connector/C manages the server's public key
and accepts only `true` for `get-server-public-key`. Connections prefer TLS by default. Use `ssl-mode=VERIFY_IDENTITY`
and set `ssl-ca` to the path of a trusted CA certificate to require TLS and verify the identity of the server.

## What to know

- **SQL of the standard.** The connections set `ANSI_QUOTES`, `PIPES_AS_CONCAT`, and `NO_BACKSLASH_ESCAPES`, so the same
  statement means the same in every database: `"name"` is a name, a backslash in a text is only a backslash, and `||`
  joins texts. They also refuse a value that does not fit in its column, whatever the server is set to.
- **Changes to tables end the transaction.** MySQL keeps what came before a `create table` or `alter table`. A
  transaction in which that happens fails at its end, so that nobody relies on it. For the same reason, each step of
  `sql.migrate` has one such change.
- **A deadlock undoes the whole transaction**, also when only a part of it has failed. The driver refuses the rest of its
  statements, which the server would keep one by one.
- **Texts.** Tables that `orm.create` makes compare texts by their characters, as the other databases do. `Emma` and
  `emma` are different. A text of at most 768 characters is a `varchar`, and any other is a `longtext`, which cannot
  have an index. Give a column in a constraint a `schemas.max_length`.
- **Isolation.** `#Snapshot` is `repeatable read`, in which a change sees rows that others have changed since, and does
  not fail.
- **Any constraint counts.** MySQL looks at every unique constraint of a table, so `orm.insert_new` and `orm.upsert`
  also find a row that has the same values in the columns of another one.
- **No `returning`.** MySQL cannot return the rows that a statement has changed. `orm.insert` still tells the key of the
  new row.
- **Values.** Integers, booleans (as 0 or 1), floating-point numbers, texts, and binary data have the types that they
  have in i. Times are texts of ISO 8601 in UTC, and a `decimal` is a text, which `decimals.schema` reads with every
  digit. A value that is a `decimals.#Decimal` is sent as a number, and the column of the ORM for it is `decimal(65, 30)`.
- **Prepared statements.** The driver binds parameters separately from the SQL on every execution. A connection
  keeps up to 100 statements for reuse from their second execution. Pass `prepared = #False()` to disable reuse.

## Tests

The tests need a database of each server that is only for them. They remove the tables that they use, and are skipped
without it:

```console
$ I_MYSQL=mysql://user:password@localhost/test I_MARIADB=mysql://user:password@localhost:3307/test i test pkgs/mysql
```

They include `drivers.verify` of `std`, the tests that every driver passes. They have run against MySQL 8.4 and
MariaDB 11.4.
