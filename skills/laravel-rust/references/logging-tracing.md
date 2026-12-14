> Verified against the laravel-rust 0.3.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-14 — re-verify before relying on signatures if the project pins a different 0.3.x.

# Logging and tracing

Official guides: `logging`, `tracing`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ A logging framework of your own. ✅ `tracing` macros — Laravel builds on `tracing`, so every dependency that logs writes to the same channels in the same format.
- ❌ Interpolating IDs into the message string. ✅ Structured fields: `tracing::info!(post.id = post.id, "Post published")` — searchable in JSON logs.
- ❌ Logging the request ID or path by hand. ✅ Context is attached automatically.
- ❌ Expecting log files by default. ✅ A new app writes `info` and above to **stderr**; files need the `daily` channel.
- ❌ Enabling the OTel exporter and expecting a second manual instrumentation pass. ✅ Requests, commands, jobs, queries, and cache/HTTP calls already emit spans.
- ❌ `OTEL_*` set but the `opentelemetry` feature missing. ✅ Traces export only with the feature enabled.

## Logging

```rust
tracing::trace!("Checking the post's tags");
tracing::debug!("Looking up the user");
tracing::info!(post.id = post.id, user.id = user.id, "Post published");
tracing::warn!("The mail provider is slow");
tracing::error!("The welcome email couldn't be sent");
```

| Variable | Sets | Default |
|---|---|---|
| `LOG_LEVEL` or `RUST_LOG` | Minimum level: `trace`, `debug`, `info`, `warn`, `error`, or `off` | `info` |
| `LOG_FORMAT` | `text` or `json` | `text` |
| `LOG_CHANNEL` | Channels, e.g. `stderr,daily` | `stderr` |
| `LOG_DAILY_LEVEL`, `LOG_STDERR_LEVEL`, `LOG_STDOUT_LEVEL` | Per-channel level | `LOG_LEVEL` |
| `LOG_DAILY_DAYS` | Days of files the `daily` channel keeps, or `0` for all | `14` |

`RUST_LOG` accepts per-target directives (`LOG_LEVEL=info,laravel::sms=debug`) so one subsystem can
be noisier than the rest.

In `text` format, fields follow the message; in `json` each becomes a key under `fields`. Values
added with `laravel::context::add` appear after the message's fields in `text`, and under
`context` in `json`. `add_hidden` stores a context value without logging it.

The error handler logs every `5xx` at `error` with the error's type, source location, request
context, and cause chain; a panic records the file and line. `stdout`/`stderr` channels skip an
error a console command already printed, so nothing double-prints.

Sentry integration is available through the logging channel configuration.

## Tracing

```toml
[dependencies]
laravel-rust = { version = "0.3", features = ["database-postgres", "opentelemetry"] }
```

```ini
OTEL_SERVICE_NAME=storefront
OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4318
```

| Variable | Does |
|---|---|
| `OTEL_EXPORTER_OTLP_ENDPOINT` | Base URL; Laravel appends `/v1/traces` |
| `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | Full URL, instead of appending `/v1/traces` |
| `OTEL_EXPORTER_OTLP_HEADERS`, `..._TRACES_HEADERS` | Headers such as `x-api-key=secret` |
| `OTEL_SERVICE_NAME` | Service name the tool groups traces under (defaults to `APP_NAME`) |
| `OTEL_RESOURCE_ATTRIBUTES` | Additional service attributes |

Local trial with Jaeger:

```shell
docker run --rm -p 4318:4318 -p 16686:16686 jaegertracing/jaeger
```

Requests, console commands, queued jobs, scheduled tasks, database queries, cache lookups,
outgoing HTTP calls, mail, SMS, broadcasting, workflows, and process runs already emit spans — no
manual instrumentation needed. Add your own with `tracing::info_span!(..)` / `#[tracing::instrument]`.
Cross-service traces propagate the trace context through outgoing HTTP requests.

Guides: <https://laravel.com/rust/docs/logging> ·
<https://laravel.com/rust/docs/tracing>
