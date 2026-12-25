# Jobs

A table of jobs that workers share. A job that fails is done again later, and one whose worker has disappeared goes to
another worker. The program uses a database in memory and a clock that moves by itself, or a server of PostgreSQL, MySQL,
or MariaDB and the real clock.

## What it demonstrates

- **One program, four databases.** [`queue`](src/queue.i) is written once, with `std/orm`. Only [`main`](src/main.i)
  names a database: it chooses the driver by the URL.
- **Packages of the toolchain.** [`i.toml`](i.toml) asks for `postgresql` and `mysql` with `{ toolchain = true }`.
- **Rows that are locked.** `orm.locked(others = "skip")` lets workers take a job each without waiting for one another,
  also those of other programs that use the same table. SQLite runs one transaction after another, so the same query needs
  no locks there.
- **A promise with an end.** A worker has a job for one minute. After that, another one can take it, and whatever the
  first one still says about the job changes nothing. A job can therefore be done more than once, but it is not lost.
- **Time as a service.** The delays between the tries take seconds with a server, and no time in the tests.

## Modules

| Module | Contents |
|---|---|
| [`main`](src/main.i) | the jobs, what does them, and the choice of the database |
| [`queue`](src/queue.i) | the table, and what can happen to a job |
| [`workers`](src/workers.i) | the workers, and when a job is tried again |
| [`queue_test`](src/queue_test.i) | the tests of `queue` and `workers` |

```console
$ i test examples/jobs
$ i run examples/jobs
$ i run examples/jobs -- postgresql://user:password@localhost/shop
```

The last command creates the table `job` in that database, unless it is there, and leaves it there. Start the command
several times at once to see the programs share the jobs.
