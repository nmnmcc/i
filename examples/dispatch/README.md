# Dispatch

Sends a day's orders to a gateway with several workers at the same time, tries again when the gateway is unavailable,
and reports what became of each order.

## What it demonstrates

- **Structured concurrency.** A producer and the workers run as tasks. A bounded queue keeps the producer at the pace
  of the workers. No task outlives [`dispatch`](src/dispatcher.i).
- **Retries as data.** The delays are a schedule: exponential, and only so many. Only a failure that can pass is tried
  again, which the types of the failures tell apart.
- **Services in place of the world.** [`gateway`](src/gateway.i) is a simulation behind the service `#Gateway`, and
  `clock.virtual` makes the delays take no time, so the output is the same in every run.
- **Settings with a schema.** [`model`](src/model.i) describes the settings, and `config.load` reads them from
  environment variables, with defaults.
- **A cache.** Each order goes to the address of its customer, which [`dispatcher`](src/dispatcher.i) looks up once for
  every customer, also when several workers want it at the same time.
- **Spans and measurements.** Each order has a span, and each attempt one that is a part of it. The program reads them
  with `telemetry.capture` and says how many attempts failed; a program that runs for others sends them to a collector
  with [`otel`](../../pkgs/otel).

## Modules

| Module | Contents |
|---|---|
| [`main`](src/main.i) | the orders, the report, and the settings |
| [`model`](src/model.i) | orders, settings, and outcomes |
| [`gateway`](src/gateway.i) | the service and its simulation |
| [`dispatcher`](src/dispatcher.i) | the queue, the workers, and the retries |

```console
$ i run examples/dispatch
$ DISPATCH_WORKERS=8 DISPATCH_RETRIES=1 i run examples/dispatch
```
