# Checkout

An order is fulfilled in steps: the goods are reserved, the payment is taken, a receipt is sent, and a week later the
customer is asked how the goods are. Each order is a job of `std/jobs`. The program uses a database in memory and a
clock that it moves, so the week passes at once.

## What it demonstrates

- **Steps that are not repeated.** [`orders`](src/orders.i) runs each step once. When the payment service cannot be
  reached, the job is tried again, and the goods are not reserved twice.
- **A wait of a week.** `steps.sleep` puts the job back, so no worker waits for it, and a program that stops meanwhile
  goes on where it was.
- **Undoing what was done.** A payment that is declined releases the goods.
- **A request that can be repeated.** The number of the job tells the payment service that a second request is the first
  one again.
- **Services as test doubles.** The warehouse, the payments, and the mail are the service `#Shop`, which
  [`shops`](src/shops.i) simulates.

## Modules

| Module | Contents |
|---|---|
| [`main`](src/main.i) | two orders, and the workers that fulfil them |
| [`orders`](src/orders.i) | the queue of the orders, and what happens to one |
| [`shops`](src/shops.i) | what the shop can do, and a simulation of it |
| [`orders_test`](src/orders_test.i) | the tests of `orders` |

```console
$ i test examples/checkout
$ i run examples/checkout
```
