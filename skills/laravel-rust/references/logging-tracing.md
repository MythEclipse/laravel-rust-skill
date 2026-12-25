> Verified against the laravel-rust 0.5.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-25 — re-verify before relying on signatures if the project pins a different 0.5.x.

# Logging and tracing

Official guides: `logging`, `tracing`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ A logging framework of your own. ✅ `tracing` macros — Laravel builds on `tracing`, so every dependency that logs writes to the same channels in the same format.
- ❌ Interpolating IDs into the message string. ✅ Structured fields: `tracing::info!(post.id = post.id, "Post published")` — searchable in JSON logs.
- ❌ Logging the request ID or path by hand. ✅ Context is attached automatically.
- ❌ Expecting log files by default. ✅ A new app writes `info` and above to **stderr**; files need the `daily` channel.
- ❌ `tracing::warn!(user.email, ..)` on a non-primitive. ✅ Prefix with `%` for `Display` or `?` for `Debug`, or it won't compile.
- ❌ Enabling the OTel exporter and expecting a second manual instrumentation pass. ✅ Requests, commands, jobs, queries, and cache/HTTP calls already emit spans.
- ❌ `OTEL_*` set but the `opentelemetry` feature missing. ✅ Traces export only with the feature enabled.
- ❌ Secrets in paths, cache keys, or your own log messages. ✅ Laravel exports those verbatim — it only redacts query parameters and phone numbers/addresses it owns.
- ❌ Initializing Sentry in `main`. ✅ A `booted` hook, after Laravel loads `.env` into the environment.
- ❌ `tokio::spawn` for work you want traced. ✅ `task::spawn` inherits the active span.
- ❌ Expecting an OTLP-over-gRPC exporter registered via `tracer_provider` to work. ✅ It panics — Laravel installs the provider before the Tokio runtime starts.

## Logging

```rust
tracing::trace!("Checking the post's tags");
tracing::debug!("Looking up the user");
tracing::info!(post.id = post.id, user.id = user.id, "Post published");
tracing::warn!("The mail provider is slow");
tracing::error!("The welcome email couldn't be sent");
```

Each message automatically includes the context of the active request, command, or job, so you never
log the request ID or path yourself.

### Configuration

| Variable | Sets | Default |
|---|---|---|
| `LOG_LEVEL` or `RUST_LOG` | Minimum level: `trace`, `debug`, `info`, `warn`, `error`, or `off` | `info` |
| `LOG_FORMAT` | `text` or `json` | `text` |
| `LOG_CHANNEL` | Channels, e.g. `stderr,daily` | `stderr` |
| `LOG_DAILY_LEVEL`, `LOG_STDERR_LEVEL`, `LOG_STDOUT_LEVEL` | Per-channel level | `LOG_LEVEL` |
| `LOG_DAILY_DAYS` | Days of files the `daily` channel keeps, or `0` for all | `14` |

Laravel writes messages at the configured level and above, so `info` records `info`, `warn`, and
`error`; `off` disables logging. `LOG_LEVEL` and `RUST_LOG` accept `tracing`'s filter syntax, so one
subsystem can be noisier than the rest:

```ini
LOG_LEVEL=info,app=debug,hyper=warn
LOG_LEVEL=info,laravel::cache=debug,laravel::http::client=debug
```

If both `LOG_LEVEL` and `RUST_LOG` are set, `RUST_LOG` wins — a shell export overrides `.env`.

| Channel | Destination |
|---|---|
| `stderr` | Standard error, where process managers and containers collect logs. The default |
| `stdout` | Standard output |
| `daily` | A daily rotating file in `storage/logs` (e.g. `laravel.2026-10-04.log`) |

Comma-separate channels in `LOG_CHANNEL` to write to several at once. This keeps `info` and above on
stderr but saves only warnings and errors to disk:

```ini
LOG_CHANNEL=stderr,daily
LOG_LEVEL=info
LOG_DAILY_LEVEL=warn
```

To give a channel its own **format**, configure channels in `src/config/logging.rs`:

```rust
// src/config/logging.rs
use laravel::config::logging::{LogChannel, LogFormat, Logging};
use laravel::config::{self, Env};

#[config::section]
fn logging(env: &Env) -> Logging {
    Logging {
        channels: vec![
            LogChannel::stderr(),
            LogChannel::daily().level("warn").format(LogFormat::Json),
        ],
        ..Logging::from_env(env)
    }
}
```

Declare `mod logging;` in `src/config/mod.rs`. Channels configured in code **replace** `LOG_CHANNEL`
and ignore the `LOG_<CHANNEL>_LEVEL` variables, so set each level with `.level(..)`.

### Formats

`text` writes one human-readable line per message; `json` writes one JSON object per line for a log
aggregator. A JSON entry starts with `time` in UTC, `level` (`trace`, `debug`, `info`, `warning`,
`error`), `message`, and `target` (the module that logged it). The request, command, scheduled task,
tick, job, or workflow that wrote it follows as its own object, so aggregators can query
`request.path`, `job.queue`, or `workflow.step`. The entry's own fields are under `fields`; context
values you add are under `context`.

```json
{
    "time": "2026-11-25T15:02:58.476885Z",
    "level": "info",
    "message": "Order shipped",
    "target": "app::orders",
    "request": { "id": "4bf92f…", "method": "POST", "path": "/orders/42/ship", "route": "/orders/{order}/ship" },
    "fields": { "order.id": 42 }
}
```

A command, scheduled task, tick, job, or workflow names itself with `name`, e.g.
`"job": {"name": "podcasts.process", "queue": "podcasts", …}` or
`"workflow": {"name": "orders.fulfil", "run": "…", "step": "charge", "attempt": 1}`. On Laravel
Cloud the `laravel-cloud-socket` channel sends these lines to Cloud's Logs page, and a request's
object also carries `cloud_request_id`. With OpenTelemetry tracing enabled, JSON lines also include
`trace_id` and `span_id`.

In `text` format, fields follow the message; in `json` each becomes a key under `fields`. Values
added with `laravel::context::add` appear after the message's fields in `text`, and under `context`
in `json`. `add_hidden` stores a context value without logging it.

```text
INFO request{id=4bf92f… method=POST path=/posts/42/publish route=/posts/{post}/publish}: app::http::handlers::posts: Post published post.id=42 user.id=7
```

Structured fields accept numbers, strings, and booleans directly. For another type, prefix the field
with `%` (`Display`) or `?` (`Debug`) — without a prefix, types like `Timestamp` won't compile:

```rust
tracing::warn!(%user.email, ?user.email_verified_at, "The welcome email bounced");
```

### Request context

Every request runs inside a `request` span carrying `id`, `method`, `path`, and `route`, so
interleaved concurrent lines can still be traced. Any `laravel::context::add` value attaches to every
subsequent log entry in that request, including reported errors.

```text
INFO request{id=4bf92f3577b34da6a3ce929d0e0e4736 method=GET path=/users/1 route=/users/{user}}: app::users: Looking up the user
```

When a request finishes Laravel writes a summary line with its status and duration; for a streamed
response, download, or event stream that line comes after the last chunk, so the duration covers the
whole response. A client that disconnects before finishing is logged as `499`.

Every response carries its request ID in `X-Request-Id`; an inbound `X-Request-Id` (from a load
balancer, say) is preserved. Read it in a handler with a `RequestId` argument:

```rust
use laravel::http::RequestId;

pub async fn show(id: RequestId) -> String {
    format!("Your request was {id}")
}
```

Work outside HTTP gets a span too: every console command runs inside a `command` span recording its
name. Long-running commands (`serve`, `schedule:work`, `queue:work`) don't wrap their whole lifetime —
each request, scheduled task, or queued job they execute gets its own span, with `scheduled_task`
recording the description and `job` recording the ID, name, connection, queue, and attempt.

```text
INFO command{command=reports:generate}: app::reports: Generating the monthly report
```

### Errors and panics

The error handler logs every `5xx` at `error` with the error's message, type, source location,
request context, and cause chain; a panic records the file and line.

```text
ERROR request{id=… method=GET path=/reports}: laravel::errors: No such file or directory (os error 2) type="core::io::error::Error" location=src/http/handlers/reports.rs:42:31
ERROR request{id=… method=GET path=/reports}: laravel::errors: panic at src/http/handlers/reports.rs:42:9: the disk is full type="laravel::errors::panic::Panic" location=src/http/handlers/reports.rs:42:9
```

In `json` format the type, location, and causes live under the entry's `error` object instead of
`fields`:

```json
{"time": "2026-11-25T15:02:58.476885Z", "level": "error", "message": "the report couldn't be read", "target": "laravel::errors", "error": {"type": "core::io::error::Error", "location": "src/http/handlers/reports.rs:42:31", "causes": ["No such file or directory (os error 2)"]}, "request": {"id": "4bf92f…", "method": "GET", "path": "/reports", "route": "/reports"}}
```

Only `5xx` failures are logged. Client errors like `404` or failed validation are expected outcomes
and produce no `error` entries; to exclude a specific server error too, ignore its type.

### Framework log lines

Laravel logs its own activity under `laravel::` targets. Most are `debug`, so they stay quiet at the
default `info` level — raise a target to inspect them.

| Target | Level | What it logs |
|---|---|---|
| `laravel::request` | `info` locally, `debug` otherwise | Each completed request, with `status` and `duration_ms` |
| `laravel::console` | `debug` | Each completed console command, with `exit_code` and `duration_ms` |
| `laravel::queue` | `debug` | Each processed job, with `outcome` and `duration_ms` |
| `laravel::workflow` | `warn` | Each failed workflow step attempt that will be retried, with `run`, `step`, `error` |
| `laravel::http::client` | `debug` | Each completed outgoing request, with `status` or `error`, and `duration_ms` |
| `laravel::cache` | `debug` | Each key the cache reads, writes, or removes |
| `laravel::redis` | `debug` | Each Redis command, without its arguments |
| `laravel::mail` | `debug` | Each email sent by a mailer |
| `laravel::view` | `debug` | Each rendered view, with `duration_ms` |

Request lines log at `info` only while `APP_ENV` is `local`; in production your platform's access
logs usually record requests already, so Laravel logs them at `debug` to avoid writing everything
twice. Turn them back on with `LOG_LEVEL=info,laravel::request=debug`.

### Sending logs elsewhere

Any service that integrates with `tracing` can receive your logs through a layer registered with
`with_logging` in `src/app.rs`. Custom layers receive events at **every** level by default, so attach
a filter with `with_filter` from `tracing_subscriber`. A service provider may also register a layer
via `app.logging()` in its `register` method.

```toml
[dependencies]
sentry = { version = "0.49", features = ["tracing"] }
tracing-subscriber = "0.3"
```

```rust
// src/app.rs
use laravel::prelude::*;
use sentry::integrations::tracing::{LogLayer, SpanLayer};
use tracing_subscriber::Layer;
use tracing_subscriber::filter::LevelFilter;

Application::configure()
    .with_logging(|logging, _| {
        logging
            .layer(SpanLayer::new().with_filter(LevelFilter::DEBUG))
            .layer(LogLayer::new().with_filter(LevelFilter::INFO));
    })
    .with_services(|app| {
        app.singleton(|_| async {
            Ok(sentry::init(
                sentry::ClientOptions::new()
                    .maybe_release(sentry::release_name!())
                    .traces_sample_rate(1.0),
            ))
        });
    })
    .booted(|app| async move { app.resolve::<sentry::ClientInitGuard>().await.map(drop) })
```

Since 0.4.0 the guide uses Sentry's tracing layers: `SpanLayer` turns each request, command, and
job into a trace (database, cache, and Redis spans come with the `DEBUG` filter) and `LogLayer`
forwards `info`+ log lines linked to the active trace. Lower `traces_sample_rate` in production
(e.g. `0.1`) to control volume.

Initialize Sentry in the boot hook rather than `main`, because Laravel loads `.env` into the process
environment right before booting, so `sentry::init` picks up `SENTRY_DSN`. Keeping the
`ClientInitGuard` in the container ensures pending events flush on exit, so errors from short-lived
console commands aren't dropped. Because every `5xx` is logged at `error`, server failures arrive
alongside the errors you log yourself.

Sentry's layers do **not** include values added to the request context. To include them (or
to forward failures to a service without a tracing layer), register an error reporter and read them
with `context::all()`.

## Tracing

```toml
[dependencies]
laravel-rust = { version = "0.5", features = ["database-postgres", "opentelemetry"] }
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
| `OTEL_RESOURCE_ATTRIBUTES` | Additional service attributes (`deployment.environment.name=production`) |
| `OTEL_SDK_DISABLED` | `true` disables exporting without removing the endpoint configuration |
| `OTEL_TRACES_SAMPLER` | `always_on`, `always_off`, `traceidratio`, `parentbased_always_on` (default), `parentbased_always_off`, `parentbased_traceidratio` |
| `OTEL_TRACES_SAMPLER_ARG` | The ratio for the `*traceidratio` samplers |

Laravel batches and exports spans in the background so requests never wait on your tracing tool. If
the collector is unreachable the application keeps running and logs the error, and buffered spans are
flushed before a console command exits or the server shuts down. Sampling keeps a percentage of
traces; a request continuing an upstream trace follows that upstream decision instead, so traces are
never split in half.

```ini
OTEL_TRACES_SAMPLER=parentbased_traceidratio
OTEL_TRACES_SAMPLER_ARG=0.1
```

Sentry accepts traces over OTLP; find the endpoint and public key under **Client Keys (DSN)**:

```ini
OTEL_EXPORTER_OTLP_TRACES_ENDPOINT=https://o123456.ingest.us.sentry.io/api/7891011/integration/otlp/v1/traces
OTEL_EXPORTER_OTLP_TRACES_HEADERS="x-sentry-auth=sentry sentry_key=your-public-key"
```

Local trial with Jaeger:

```shell
docker run --rm -p 4318:4318 -p 16686:16686 jaegertracing/jaeger
```

### What's traced

| Span | Name |
|---|---|
| Each HTTP request, except the health route | The method and route (`GET /users/{user}`), with `HTTP` for non-standard methods like `PURGE` |
| Each console command, except long-running ones | The command's name (`reports:generate`) |
| Each attempt of a queued job | The job's name |
| Each scheduled task | The task's description |
| Each tick | The tick's name |
| Each background task started with `task::background` | `background` |
| Each advance of a workflow run | `workflow` and the workflow's name (`workflow users.onboard`) |
| Each attempt of a workflow step | `step` and the step's name (`step charge card`) |
| Each attempt of an outgoing HTTP request | The HTTP method (`GET`), or `HTTP` for a non-standard method |
| Each database query | The SQL operation and table (`SELECT orders`), or the operation alone |
| Each transaction begun, committed, or rolled back | `BEGIN`, `COMMIT`, `ROLLBACK`, plus `SAVEPOINT`/`RELEASE` for nested |
| Each cache operation | The operation name (`cache.get`) |
| Each Redis command or pipeline | The command name (`GET`) or `PIPELINE` |
| Each email rendered and sent | `mail.render` or `mail.send` |
| Each SMS sent | `sms.send` |

A span is marked failed when a request returns `5xx`, a command exits with an error, a job attempt,
scheduled task, tick, background task, workflow run, or workflow step fails, or a query, cache
operation, Redis command, outgoing request, mail send, or SMS send fails. Your own failures
(`laravel::Error::msg("the payment gateway timed out")`) show your message; when the error came from
Laravel the span shows a short summary instead, because the message can quote user data — a
PostgreSQL cast error shows `database error 22P02`, a rejected outgoing request `HTTP 404` without
the body, a Resend rejection `Resend rejected the email with HTTP 422` without Resend's message, and a
JSON encode/decode failure `JSON error` without the value. Every failed span also records
`error.type` (`22P02`, `404`, or `timeout`) for grouping. Logs and error reports still receive the
full error.

Spans never include bound query parameters, Redis arguments, phone numbers, or email addresses,
subjects, and bodies. Every SQL literal becomes `?`, so `where email = 'taylor@laravel.com'` exports
as `where email = ?`. An outgoing URL keeps query parameter names but replaces values with
`REDACTED`; requests sent with `redact_url` (including Slack webhooks and interaction replies) keep
only the scheme and host. A retried HTTP request is one span per attempt, each recording
`http.request.resend_count`, so a `503` then success shows as one failed span followed by one
successful span.

Paths and cache keys are exported **as written**, and the messages you log inside a span are exported
as they are — don't put secrets in paths, cache keys, or your own log messages. With tracing enabled,
JSON log lines also carry the active span's `trace_id` and `span_id`.

### Your own spans

Your span becomes a child of the active request or command span, and queries or outgoing requests
inside it become children of your span. `#[tracing::instrument]` wraps a whole function in a span
named after it:

```rust
#[tracing::instrument(skip_all, fields(user.id = user.id))]
pub async fn popular_posts(user: &User) -> laravel::Result<Vec<Post>> {
    // ...
}
```

By default `#[tracing::instrument]` records every argument as an attribute; `skip_all` keeps
sensitive fields like an email out, and `fields(user.id = user.id)` records just what you name. To
wrap a single future instead of a function, import `tracing::Instrument`:

```rust
use tracing::Instrument;

let posts = load_posts(&user)
    .instrument(tracing::info_span!("popular_posts", user.id = user.id))
    .await?;
```

Laravel exports spans at `debug` and above, so `trace_span!` stays out of exported traces. Messages
you log inside a span at or above your configured log level attach to it as events; Laravel's own log
lines attach with only IDs, counts, durations, and names, and a line about an error shows the error's
summary. The `log` mailer's and SMS sender's previews stay in your local log, as do lines other
libraries log (raw driver debug lines). A task spawned with `task::spawn` inherits the active span; a
`tokio::spawn` task does not, so its queries appear in separate traces.

### Traces across services

Laravel propagates traces with W3C Trace Context headers. An incoming `traceparent` header continues
that upstream trace, and every outgoing HTTP request sends a `traceparent` header so downstream
services join the trace.

If the application serves untrusted clients directly, stop it adopting caller-supplied
`traceparent`/`tracestate` headers (they could choose trace IDs, skew `parentbased_*` sampling, or
forward `tracestate` downstream) with `logging.continue_incoming_traces(false)` inside
`with_logging` (0.4.0).

A queued job also continues the trace of the request or command that
dispatched it, even on another server. When the scheduler runs a scheduled console command, the
command's span is linked beneath the scheduled task so all of `schedule:run` appears in one trace.
Because Laravel passes the context through the `TRACEPARENT` and `TRACESTATE` environment variables,
external programs run via `exec` or `shell` that read those variables join the same trace
automatically.

### Exporting another way

`OTEL_*` configures an OTLP-over-HTTP exporter. For a different exporter (a vendor crate's, or a
stdout exporter for local debugging), build your own provider using the same crate versions Laravel
uses, so the type matches what `tracer_provider` expects:

```toml
opentelemetry_sdk = "0.33"
opentelemetry-stdout = "0.33"
```

```rust
use opentelemetry_sdk::trace::SdkTracerProvider;

Application::configure()
    .with_logging(|logging, _| {
        let provider = SdkTracerProvider::builder()
            .with_batch_exporter(opentelemetry_stdout::SpanExporter::default())
            .build();

        logging.tracer_provider(provider);
    })
```

A custom provider replaces the `OTEL_*` exporter and is shut down cleanly when the application exits.
Because Laravel installs the provider before the Tokio runtime starts, exporters that need an active
runtime during initialization (like OTLP over gRPC) will panic.

Guides: <https://laravel.com/rust/docs/logging> ·
<https://laravel.com/rust/docs/tracing>
