# PostgreSQL

The driver of PostgreSQL for [`std/sql` and `std/sql/orm`](../std#database), on [libpq](https://www.postgresql.org/docs/current/libpq.html).
Install the PostgreSQL client library and headers so that `pkg-config --cflags --libs libpq` finds them. The i package
comes with the toolchain. Add it to `i.toml` as follows.

```toml
[dependencies]
postgresql = { toolchain = true }
```

```i
(
	postgresql/postgresql,
)

main = () {
	postgresql.open("postgresql://ada:secret@localhost/library", () {
		print(show(sql.all(schemas.string, "select title from book where year < ?", 1900)))
	})
}
```

A URL has the form `postgresql://user:password@host:5432/database`. The driver passes the URL to `libpq`, which checks
its connection parameters and rejects unknown names. By default, the driver waits up to 15 seconds for a connection.
To change the timeout, append `?connect_timeout=30` for 30 seconds or `?connect_timeout=0` for no timeout.

## What to know

- **Parameters.** A parameter is `?`, as with every database. An operator that contains a question mark is written with
  two: `tags ?? 'new'`. PostgreSQL decides from the statement what type a parameter has. Where it cannot, write the
  type: `?::bigint`.
- **A failure ends the transaction.** After a statement that failed, PostgreSQL refuses the others of the transaction,
  and the transaction fails even if its function returns. To go on after a failure that you expect, put the statement in
  a transaction of its own, which is a savepoint of the outer one.
- **Values.** Integers, booleans (as 0 or 1), floating-point numbers, texts, and `bytea` have the types that they have
  in i. Times are texts of ISO 8601 in UTC, and everything else, such as `numeric` or an array, is the text that
  PostgreSQL writes. A schema makes a value of the text, and `decimals.schema` keeps every digit of a `numeric`.
- **Prepared statements.** A connection prepares a statement that it runs for the second time. Pass
  `prepared = #False()` if PgBouncer gives each transaction another connection.
- **Trying again.** `#Busy` stands for a deadlock, a transaction that could not be serialized, a lock that was not
  available, and a statement that ran for longer than the server allows.

## Tests

The tests need a database that is only for them. They remove the tables that they use, and are skipped without it:

```console
$ I_POSTGRESQL=postgresql://user:password@localhost/test i test pkgs/postgresql
```

They include `drivers.verify` of `std`, the tests that every driver passes. They have run against PostgreSQL 18.
