> Verified against the laravel-rust 0.7.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-29 — re-verify before relying on signatures if the project pins a different 0.7.x.

# Queues, workflows, tasks, events, broadcasting, and WebSockets

Official guides: `broadcasting`, `events`, `processes`, `queues`, `tasks`, `websockets`,
`workflows`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Bare `database` feature → compile error. ✅ `database-sqlite` / `database-postgres` / `database-mysql`.
- ❌ Running workflows on the `sync` connection or an SQS FIFO queue. ✅ A connection that supports delayed jobs: `database`, `redis`, or `sqs`.
- ❌ Assuming a release is free. ✅ A release counts as an attempt; set `tries` or `retry_for` deliberately.
- ❌ `tokio::spawn` in a handler — `config`, `resolve`, URL generation panic inside it. ✅ `task::spawn` / `task::background`, which carry the app context.
- ❌ `process::run(["node report.js"])` — no shell parses that string, so it is one program name. ✅ One argument per item; `Process::shell` for pipes, redirects, and globs.
- ❌ Non-durable side effects between workflow steps. ✅ Every durable operation is a method on `&Run` (`run.step`, `run.sleep`), recorded in the store.
- ❌ CPU-bound work inside an async job. ✅ `task::spawn_blocking` — a `timeout` can only cancel at `.await` points.
- ❌ Broadcasting an event with generic parameters. ✅ Named-field or unit structs only.
- ❌ Debouncing, `max_errors`, `queue:restart`, or `queue:pause` on the `memory` cache store. ✅ A shared store (`database`, `redis`) — that state is tracked in the default cache store.
- ❌ Expecting `debounce_for` on the `sync` connection. ✅ `sync` runs jobs immediately, so it never debounces.
- ❌ A wait token that is only a record ID (`expenses.42.decision`). ✅ Add `run.id()` or use a unique start, so an old tab can't decide a newer run.

## Queues

```rust
// src/jobs/process_podcast.rs
use laravel::container::Inject;
use laravel::queue::{Queueable, job};

use crate::models::Podcast;
use crate::services::AudioProcessor;

#[derive(Queueable)]
pub struct ProcessPodcast {
    pub podcast_id: i64,
}

#[job(queue = "podcasts", tries = 3, backoff = [10.seconds(), 1.minutes()], timeout = 2.minutes())]
impl ProcessPodcast {
    async fn handle(self, processor: Inject<AudioProcessor>) -> laravel::Result<()> {
        let podcast = Podcast::find_or_fail(self.podcast_id).await?;

        processor.process(&podcast).await?;

        Ok(())
    }

    async fn failed(self, error: &laravel::Error) -> laravel::Result<()> {
        Ok(())
    }
}

ProcessPodcast { podcast_id: 42 }.dispatch().await?;
```

A connection is a backend (database, Redis, SQS); a queue is a named list on it. Dispatching
without a queue targets the connection's `default` queue. Jobs live anywhere (conventionally
`src/jobs/`) and are discovered automatically. `handle` consumes `self`, returns `()` or
`laravel::Result<()>`, and may also take `Inject<T>`, `Section<T>`, and `&Attempt`, in any order.
Each job runs in a fresh application context — no request, no session — and context values
present at dispatch (like the active tenant) propagate into it.

| Variable | Sets | Default |
|---|---|---|
| `QUEUE_CONNECTION` | The default connection | `database` |
| `DB_QUEUE_CONNECTION`, `DB_QUEUE_TABLE`, `DB_QUEUE` | `database` connection's connection, table, queue | Default DB connection, `jobs`, `default` |
| `REDIS_QUEUE_CONNECTION`, `REDIS_QUEUE` | `redis` connection's Redis connection and queue | `default` and `default` |
| `DB_QUEUE_FAILED_CONNECTION`, `DB_QUEUE_FAILED_TABLE` | Where failed jobs live | Default DB connection, `failed_jobs` |

Drivers: `database`, `redis` (needs `redis` feature), `sqs` and `cloud` (need `sqs`), `sync`
(runs each job immediately in-process and returns its error), `discard` (drops jobs). To disable
queued work entirely, set `QUEUE_CONNECTION=discard`. `queue::tables!()` in
`create_jobs_table` creates `jobs`, `failed_jobs`, `job_batches`, and `job_batch_jobs`; set
`queue.failed = FailedJobs::Discard` to stop recording failures.

SQS notes: `SQS_REGION` sets the queue region and takes precedence over `AWS_DEFAULT_REGION`
(then the region the AWS SDK finds, e.g. `AWS_REGION`) since 0.7.0. Any queue name ending in `.fifo`
is a FIFO queue; `SQS_SUFFIX` is inserted before
`.fifo`. Use `.on_group(..)` to assign a message group (unassigned jobs share one) and
`.deduplication_id(..)` to collapse duplicates inside SQS's five-minute window — Laravel
otherwise generates a unique ID per dispatch. FIFO queues support neither per-message delays nor
workflow sleeps. Messages cap at 1 MiB; `SQS_OVERFLOW_ENABLED=true` stores oversized payloads in
the cache store (`SQS_OVERFLOW_STORE` picks it) with only the key on the wire. SQS failed jobs go
to `failed_jobs`, so the driver needs a database feature unless you discard failures. Configure
`block_for` on `RedisQueue::from_env(env).block_for(5.seconds())` so an idle worker blocks on
Redis instead of polling; it is unsupported on a Redis Cluster.

### Models in jobs

A job may store **models** as fields; Laravel serializes only the primary key and reloads the
record before `handle`. `Option<Podcast>` and `Vec<Podcast>` also store keys. Relationships are
not serialized — load them in `handle`. If the row is gone the worker deletes the job without
running it, logging at `info` and reporting the `MissingModels` outcome; a `Vec` field simply
omits the deleted records. Add `fail_when_missing_models` to fail permanently with
`MissingModels` instead — though then the `failed` hook does not run, since the models can't be
loaded. In a chain a deleted job stops the chain without calling its `catch`; in a batch the job
and its chain count as skipped.

### Job names and payload changes

The default name is the type's module path (`app::jobs::ProcessPodcast`); renaming or moving the
struct strands queued jobs. `#[job(name = "podcasts.process")]` pins it. Jobs already on the
queue keep the fields they were serialized with, so add `#[serde(default)]` for new fields and
`#[serde(alias = "...")]` for renamed ones — wrap new model fields in `Option` or `Vec`, since
models have no default.

| `#[job]` option | Description | Default |
|---|---|---|
| `queue = "podcasts"` | Default queue when `on_queue` is not given | Connection default |
| `tries = 3` | Maximum attempts, including releases | `1` |
| `backoff = 30.seconds()` | Delay before retry, or a list per retry (last repeats) | No delay |
| `timeout = 2.minutes()` | Max duration of one attempt | 60 s |
| `retry_for = 1.hours()` | Time window for retries, replacing `tries` | No limit |
| `max_errors = 3` | Failed attempts before stopping | Governed by `tries` |
| `unique`, `unique_for` | Ignore duplicate dispatches (0.4.0) | Accept duplicates |
| `debounce_for`, `max_wait` | Deduplication window | Not debounced |
| `name = "podcasts.process"` | Stable name in the payload | Type path |
| `fail_when_missing_models` | Fail instead of deleting | Deletes |

Options attach to the job type, so changing them applies to already-queued jobs after deploy. A
job that exceeds `timeout` is cancelled at its next `.await` point and fails with `JobTimedOut`.
A failing attempt that will be retried logs a warning; a permanent failure records the job,
runs `failed`, and reports to the error handler. `retry_for` fails the job as soon as the window
would close before the next attempt, keeping that attempt's error. Workers track `max_errors`
counts in the default cache store, so use a shared one.

### Dispatching

```rust
ProcessPodcast { podcast }.dispatch().on_connection("redis").on_queue("podcasts").delay(10.minutes()).await?;

ProcessPodcast { podcast }.dispatch_sync().await?;

queue::bulk(jobs).on_queue("notifications").await?;
```

Awaiting `dispatch` returns `Option<JobId>`: `Some(id)` when the job was pushed (or held for a database
transaction to commit), matching `attempt.id()` and the failed-job commands, and `None` when a
[unique job](#unique-jobs) was skipped because another dispatch already holds its lock (0.5.0). A
job that isn't unique always returns `Some`.
`delay` accepts a span, a `Timestamp`, or a `ZonedDateTime`; `sync` ignores delays. Only
`.on_connection`, `.on_queue`, and `.delay` exist on the pending dispatch (plus `.on_group` and
`.deduplication_id` for SQS FIFO) — there is no `.sync()` or `.after_commit()` modifier.
Dispatching inside `db::transaction` **already** waits for commit and is discarded on rollback;
if the push fails after commit the transaction returns that error, so retry the dispatch rather
than the transaction. `dispatch_sync` runs the job through its normal lifecycle immediately,
even inside an open transaction (so it sees uncommitted writes), and returns `handle`'s error.
`queue::bulk` takes one job, an iterator of one type, or a tuple of mixed types, returns
`Vec<Option<JobId>>` in order (0.5.0) — `None` for each unique job skipped because its lock is held —
and may leave earlier jobs queued if a later push fails. `queue::chain` returns
`Option<ChainDispatched>` (0.5.0): `None` when the first job's unique lock is held.

Unique jobs (0.4.0; dispatch results became `Option` in 0.5.0): `#[job(unique)]` makes Laravel
silently ignore duplicate dispatches while an instance is queued or running, across all connections and queues; the lock releases when the job
finishes or fails permanently. It uses atomic cache locks, so dispatchers and workers must share
one cache store (`database`/`redis`). Add `fn unique_id(&self) -> impl Display` to allow one job
per record (e.g. per product id), and use `#[job(unique_for = 1.hours())]` instead of `unique` to
cap the lock duration (covering delays and retries). Jobs in chains release the lock before
dispatching the next job (if the next lock is held the rest of the chain is skipped); batched
jobs and `dispatch_sync` bypass uniqueness. Retrying a unique job with `queue:retry` takes a fresh
lock, and leaves the failed job in place if another dispatch holds it. `queue::fake()` tracks
unique jobs without touching the real cache.

Debounced jobs: `#[job(debounce_for = 30.seconds())]` plus `fn debounce_id(&self) -> impl Display`
(omitting it makes every dispatch of that type supersede earlier ones). Each dispatch waits the
window, then the worker discards it if a newer dispatch is still pending. `max_wait` caps the
total delay. State lives in the default cache store, and `sync` does not debounce.

### Inside a job

`&Attempt` offers `number()` (1-based), `id()`, `name()`, `connection()`, `queue()`,
`release(delay)`, `delete()`, `fail(error)`, `prepend_to_chain(..)`, `append_to_chain(..)`,
`add_to_batch(..)`, and `cancel_batch()`. Release/delete/fail take effect when `handle` returns
`Ok(())`; if `handle` returns an error the attempt fails regardless — except a
`rate_limit::TooManyAttempts` error, which releases the job automatically until the limit allows
it.

`failed` receives a **fresh** instance deserialized from the stored payload, with models
reloaded, so in-memory mutations from `handle` are gone.

### Job middleware

```rust
use laravel::queue::{IntoMiddleware, Next, middleware};
use laravel::rate_limit::{self, Limit};

#[middleware]
pub async fn mail_rate_limit(next: Next) -> laravel::Result<()> {
    rate_limit::attempt("mail", Limit::per_second(14)).await??;

    next.run().await
}

#[job(retry_for = 1.hours())]
impl SendNewsletter {
    fn middleware(&self) -> impl IntoMiddleware {
        (skip_unverified_users(self.user_id), mail_rate_limit)
    }
}
```

Parameters **before** `next` are injected (including `&Attempt`); parameters **after** `next`
come from the job. Middleware runs in the listed order, outermost first, can inspect or replace
the result of `next.run()`, and can be made conditional by wrapping it in `Option` (`then_some`).
Share sets with `MiddlewareGroup::new().with(a).with(b)`. A job's `timeout` covers middleware
and `handle` together, and middleware also runs on `sync` and in test attempts.

### Chains

```rust
queue::chain((ProcessPodcast { podcast: p.clone() }, OptimizePodcast { podcast_id: p.id }))
    .on_connection("redis")
    .on_queue("podcasts")
    .catch(PodcastFailed { podcast_id: p.id })
    .await?;
```

Each job runs only after the previous succeeds; a permanent failure stops the rest. A release
pauses the chain, a delete lets it continue, and a missing-model delete ends it without calling
`catch`. Each job keeps its own retry options, and uses its own connection and queue unless
`on_connection`/`on_queue` are given (`delay` delays the first job). Build dynamically with
`then`. `catch` takes a `Queueable` struct whose `#[callback]` impl defines `async fn catch(self,
error: &laravel::Error)`; it runs inline — not as a queued job — before the failed job's `failed`
hook, is never retried, and its errors go to the error handler. Retrying the failed job resumes
the chain. Make chain jobs idempotent: if the worker dies after a job succeeds but before it
enqueues the next, the completed job is retried.

A running job can reshape its chain: `attempt.prepend_to_chain(..)` inserts jobs to run next and
`append_to_chain(..)` adds them at the end. Both take a single job, a tuple, or an iterator; added
jobs are enqueued only if the current job succeeds or deletes itself, and start a new chain if
there wasn't one.

### Batches

```rust
let batch_id = queue::batch([
    ImportCsv { import_id, rows: 1..=100 },
    ImportCsv { import_id, rows: 101..=200 },
])
.name("Import CSV")
.then(ImportFinished { import_id })
.catch(ImportFinished { import_id })
.finally(log_import(import_id))
.await?;
```

`queue::batch` takes an iterator of one type or a tuple of mixed types, dispatches every job, and
returns a `BatchId`. Jobs may finish in any order; `on_connection`/`on_queue` route them all.
Progress lives in `job_batches` and `job_batch_jobs` on the **default** database connection
whatever the queue driver. Callbacks: `then` when every job succeeds (`&Batch`), `catch` on the
first permanent failure (`&Batch`, `&laravel::Error`), `finally` once every job has finished
either way (`&Batch`); register each more than once if you like, and a `#[callback]` async
function works too (owned parameters are stored with the batch, `&Batch` is injected).

A batch may hold chains (each chain sequential, chains parallel), and a batch may be a step
inside a chain — the chain advances when every job finishes, and stops if the batch is cancelled.
`attempt.add_to_batch(jobs)` keeps the batch open until the added jobs finish;
`attempt.cancel_batch()` or `queue::cancel_batch(batch_id).await?` skips remaining jobs and
suppresses `then`. `queue::find_batch(id).await?` returns `Option<Batch>`, and `Batch` is
`Serialize` with `progress` (0–100), `total_jobs`, `pending_jobs`, `failed_jobs`, `is_finished`,
and `is_cancelled`.

By default the first permanent failure cancels the batch, runs `catch`, and skips the rest.
`.allow_failures()` keeps processing: `catch` fires on the first failure while `then` waits for
failed jobs to be retried and succeed. `queue:retry-batch <id>` retries a batch's failures (only
batches with `allow_failures`). A retried job that adds jobs or resumes a chain keeps the batch
open and runs `finally` again — write `finally` callbacks idempotently. `queue:prune-batches`
drops batches finished more than 24 hours ago (`--hours`, `--unfinished=N`, `--cancelled=N`).

### Worker

```shell
laravel queue:work redis
laravel queue:work --queue=high,default --concurrency=8 --sleep=3
laravel queue:work --max-jobs=1000 --max-time=3600 --stop-when-empty
```

| Option | Description | Default |
|---|---|---|
| `[connection]` | Connection to process | The default connection |
| `--queue=high,default` | Queues in priority order (higher drained first) | Connection default |
| `--concurrency=4` | Jobs processed concurrently | `1` |
| `--sleep=3` | Seconds between polls when idle | `3` |
| `--max-jobs=1000` | Exit after this many jobs | No limit |
| `--max-time=3600` | Exit after this many seconds | No limit |
| `--stop-when-empty` | Exit once monitored queues are empty | Off |

The worker finishes in-flight jobs before exiting. Concurrency suits I/O-bound jobs; offload CPU
work to `task::spawn_blocking`. Under systemd or Supervisor, set the stop timeout above twice the
longest job's `timeout` so a final-attempt timeout can still run `failed`. A killed worker's
in-flight jobs are reclaimed about a minute later and count as one attempt. Workers keep running
the binary they started with, so run `queue:restart` on every deploy — it signals workers to
finish current jobs and exit. Workers also run the app's [ticks](#tasks); restrict web-only ones
with `.when(|host| host.is_server())`.

`queue:pause database:emails` (or just `emails`, or `--all`) stops workers claiming new jobs;
`queue:continue` resumes. Restart and pause state travel through the default cache store, so a
shared store is required. With the `memory` store, `queue:restart` warns that other processes
won't see it; with the `discard` store, `queue:restart` fails. A worker that can't read the cache
logs a warning, keeps working, and uses the pauses it last read.

`queue:work` refuses the `sync` and `discard` drivers outright — the queue manager returns an
error naming the driver ("keeps no jobs to work"), so neither can be worked. `sync` is for tests
and local work that runs inline; `discard` exists to switch queued work off.

`sizes` reports depth: `queue::manager().sizes("database", "emails").await?` returns `None` for
drivers without depth queries, with `pending`, `delayed`, `reserved`, and `total()` (SQS counts
are approximate).

### Failed jobs

`queue:failed` lists them newest first; `queue:retry <id>` or `queue:retry all` requeues onto the
original connection and queue with a fresh attempt count; `queue:forget <id>` deletes one;
`queue:flush` clears the table and `--hours=48` only older ones; `queue:clear redis --queue=emails`
deletes pending jobs from a queue and asks for confirmation in production (`--force` skips it).
On Laravel Cloud managed queues, failures live in the dashboard instead of `failed_jobs`.

`queue::retry(id)` retries one failed job from application code (since 0.6.0): it returns `false`
when no failed job has that ID (e.g. a teammate already retried it), and returns an error leaving
the job in place when another dispatch holds a unique job's lock or the job belongs to a cancelled
batch. The `failed_jobs.job_id` column holds the ID to pass; build lists from that table with the
query builder.

### Events

Only two queue events exist, in `laravel::queue::events`: `JobProcessed` (every attempt, with
`duration` and `outcome`) and `JobFailed` (after a permanent failure and its `failed` hook, with
`error`). Both carry `event.job: JobInfo` with `id`, `name`, `connection`, `queue`, and the
1-based `attempt`. Outcomes are `Succeeded`, `Released`, `Deleted`, `Debounced`,
`MissingModels`, `Retrying`, `Failed`. Since 0.4.0 `event.error` is `Some` for `Retrying`/`Failed`
outcomes and for `Released` when a rate limit releases the job, and `None` otherwise — inspect it
with `is::<E>()` or `downcast_ref::<E>()` (common types: `JobTimedOut`, `MissingModels`,
`rate_limit::TooManyAttempts`). The `sync` connection and `dispatch_sync` dispatch no events.

### Testing queues

Tests route every job to `sync` by default, whatever connection the job, chain, batch, or queued
notification names, so dispatched jobs run immediately unless faked. `queue::fake()` records
dispatches instead (respecting transactions, round-tripping serialization, keeping models
without relationships):

```rust
let queue = queue::fake().only::<ProcessPodcast>();   // or .except::<SendInvoice>()

queue.assert_pushed::<ProcessPodcast>();
queue.assert_pushed_times::<ProcessPodcast>(1);
queue.assert_pushed_where::<ProcessPodcast>(|job| job.podcast.title == "Episode 1" && job.queue() == "default");
queue.assert_not_pushed::<T>();
queue.assert_nothing_pushed();
```

The predicate also gets `id()`, `connection()`, and `delay()` (`job.delay() == 10.minutes()`).
Chains: `assert_chained::<(A, B, C)>()` and `job.chain().get::<B>(0)`. Batches:
`assert_batched(|batch| ..)` (with `name()`, `jobs()`, `then()`, `catch()`, `finally()`,
`allows_failures()`), `assert_batch_count(n)`, `assert_nothing_batched()`. Since 0.4.0,
`assert_batched_job::<T>()`, `assert_batched_job_times::<T>(n)`, and
`assert_batched_job_where::<T>(|job| ..)` search every dispatched batch (flattening chains),
and `batched_jobs::<T>()` returns them in dispatch order.

Run one attempt with `app.job(..)`: `.attempt(n)` sets `attempt.number()`, `.in_batch()` simulates
batch membership, and outcomes assert with `assert_succeeded`, `assert_released`,
`assert_released_after(30.seconds())`, `assert_deleted`, `assert_failed`,
`assert_failed_with::<E>()`, plus `added_to_batch()` and `assert_batch_cancelled()`. Test
attempts run once, without retrying or invoking `failed`. Batch callbacks: `app.callback(cb)
.total_jobs(3).then().await?`.

## Workflows

```rust
// src/workflows/onboard_user.rs
use laravel::queue::Queueable;
use laravel::time::ToSpan;
use laravel::workflow::{Run, workflow};

#[derive(Queueable)]
pub struct OnboardUser {
    pub user_id: i64,
}

#[workflow(name = "users.onboard", queue = "workflows")]
impl OnboardUser {
    async fn handle(self, run: &Run) -> laravel::Result<()> {
        run.step("send welcome email", self.send_welcome_email()).await?;

        run.sleep(3.days()).await?;

        if run.step("count projects", self.count_projects()).await? == 0 {
            run.step("send tips", self.send_tips()).await?;
        }

        Ok(())
    }
}

OnboardUser { user_id: 7 }.start().await?;
```

Each advance is a queue job: the worker calls `handle` from the top, **replays** steps whose
results are stored, and runs the next unrecorded one. At a sleep, wait, or retry backoff the run
suspends and the next advance is scheduled — no worker idles while a run waits weeks. Workflows
need a queue connection that supports delayed jobs (`database`, `redis`, `sqs`).

Setup: `laravel::workflow::tables!()` in a migration (five tables; `DB_WORKFLOW_CONNECTION`
moves them). Stores: `database` by default, `memory` in tests (never in production — it loses
state on exit), selected with `WORKFLOW_STORE`; add more in `src/config/workflow.rs` with
`workflow.add_store("database", DatabaseStore::new().connection("workflows"))`.

The struct's fields are the input, persisted at start and re-deserialized per advance. Model
fields serialize only their keys and reload each advance, so they track the database — branch on
mutable columns only inside a recorded step. `handle` takes `self` and `&Run` plus `Inject<T>` /
`Section<T>` in any order and returns `laravel::Result<T>` where `T` is `()` or any serializable
output. In-flight runs resolve by `name`, so renaming a struct without one orphans them. A
`failed` method (with `&laravel::Error`) runs once on permanent failure and its errors are
reported; it does not run if a model row was deleted.

### Starting runs

```rust
let started = ApproveExpense { expense_id }
    .start()
    .on_connection("redis")
    .on_queue("workflows")
    .delay(1.hours())
    .unique(format!("expenses.{expense_id}"))
    .claim(format!("expenses.{expense_id}.decision"))
    .attribute("tenant", "acme")
    .purge_when_finished()
    .await?;

if let Started::Existing(run_id) = started { /* ... */ }
```

`start` persists the run, queues the first advance, and returns a `RunId` — or a `Started` when
`unique` is used: `Started::New(id)` / `Started::Existing(id)` / `Started::Pending` inside a
transaction, with `started.id()` for the ID alone. A run releases its key on completion, failure,
or cancellation. The connection and queue chosen at start apply for the run's whole life.
Starting inside `db::transaction` waits for commit and is discarded on rollback. `claim(token)`
may be chained per token the run will wait on; it fails if another active run owns the token.
`attribute(name, value)` seeds filterable metadata (short, non-sensitive), and `run.set_attribute`
updates it as the run progresses — attributes persist when an advance ends by sleeping, waiting,
completing, or failing, and replays re-apply them without extra writes. `purge_when_finished()`
wipes input, step outputs, and output on completion, failure, or cancellation, leaving ID,
status, attributes, step names and timings; `workflow:show` then prints `<data deleted>`,
`RunInfo::purged()` is `true`, `output()` is `None`, and a purged failed run cannot be retried.

### Steps

```rust
let receipt = run.step("charge card", self.charge_card()).await?;

let total = run
    .step("total the order", async {
        let order = Order::find_or_fail(self.order_id).await?;

        order.total().await
    })
    .tries(5)
    .backoff([10.seconds(), 1.minutes(), 10.minutes()])
    .timeout(30.seconds())
    .await?;
```

Pass the future **without** awaiting it; Laravel awaits it only when the step isn't recorded.
Names identify results across replays, appear in `workflow:show`, and stub steps in tests; every
name must be unique within a run, so index steps in a loop (`format!("send reminder {day}")`).
Defaults are three retries with 10 s and 1 min backoffs; panics count as failures and the run
suspends during backoff. `backoff` lists repeat their last entry. Return
`workflow::retry_after(when, error)` to override one backoff from an API hint (still counting
toward `tries`).

Steps must be idempotent: a worker crash after the external work but before recording replays the
step. `workflow::current_step()` returns the active handle — `key()` combines run ID and step name
deterministically, so pass it as an idempotency key; `attempt()` is the 1-based attempt number.

`workflow::fatal(error)` fails a step without retrying. When a step exhausts its retries or
returns `fatal`, `run.step(..).await` yields a `workflow::StepFailed` carrying the name and final
error, and every replay returns that same recorded error. Compensating logic is plain Rust — a
`run.step("cancel flight", ..)` after a failed hotel booking is retried and recorded like any
other step.

### Parallel steps

```rust
let (projects, teammates) = task::try_join!(
    run.step("count projects", self.count_projects()),
    run.step("count teammates", self.count_teammates()),
)?;
```

`task::try_join!` runs steps concurrently on the current worker and cancels the rest when one
fails permanently — there is no `run.parallel` method. To fan out across workers, `claim` the
completion token at start, dispatch a job batch whose `finally` callback calls
`workflow::resume(token, batch.failed_jobs() == 0)`, and pause with `run.wait_for::<bool>(&token)`.

### Rules for `handle`

Laravel enforces what it can and fails the run with a descriptive error:

- **All I/O inside steps.** Awaiting anything other than an operation on `&Run` fails the run and
  reports the last step it passed.
- **Branch only on inputs and recorded results.** Read clocks and randomness inside steps;
  `run.id()` and `run.started_at()` are deterministic and safe anywhere.
- **Unique step names and wait tokens per run.** Reuse fails the run, as does reading one inbox
  token through two `Inbox` handles.
- **No `task::select!` or spawned tasks around steps.** A cancelled branch restarts mid-step; to
  expire a wait, chain `.timeout(..)` on `wait_for`.

Changing a workflow with runs in flight: an added step runs once reached, a removed step's stored
result is ignored, a renamed step executes again under the new name (avoid renaming steps with
side effects), a changed output type fails naming the step unless stored JSON still deserializes
(`#[serde(default)]`, `#[serde(alias)]`), and a rewrite should introduce a new struct while
keeping the old one until existing runs finish.

### Sleeping

```rust
run.sleep(3.days()).await?;
run.sleep(1.hours()).named("trial grace period").await?;
run.sleep_until(self.trial_ends_at).await?;
```

Sequential sleeps are numbered automatically (`sleep 1`, `sleep 2` in `workflow:show`), and
`named` labels any of them. Sleeps are delayed queue jobs, so they need a connection that
supports delays — SQS FIFO doesn't, and `sync` pauses at the first sleep until a test or
`workflow:recover` advances the run.

### Waiting and resuming

```rust
let decision = run
    .wait_for::<Decision>(format!("expenses.{}.decision", self.expense_id))
    .timeout(3.days())
    .await?;

let resumed = workflow::resume(format!("expenses.{expense_id}.decision"), Decision::Approved).await?;

if resumed == Resumed::NotFound { /* already decided */ }
```

`wait_for` claims the token until the run completes, fails, or is cancelled. `workflow::resume`
returns `Resumed::Delivered` to the owning run, `Resumed::NotFound` when nothing owns the token
(storing nothing, so a duplicate click can't resume a future run), or `Resumed::Pending` inside
`db::transaction` where delivery waits for commit. `run.wait::<T>()` numbers its token
automatically as `<run-id>.<n>`; inserting a wait before an existing one changes later tokens,
and a wait inside a concurrent operation fails the run.

A token is an identifier, not a secret — guard the route with a policy or a signed URL. A
per-record token routes to whichever run is active, so an old tab could decide a newer run;
include `run.id()` in the token for tab-specific resumes. Only one active run may own a token; a
second `wait_for` on it fails naming the owner. `.timeout(span)` changes the return to
`Option<T>`, yielding `None` on expiry. `workflow::waiting_for(token)` returns `Some(RunInfo)` for
the run suspended on it — `None` for no run, or one that claimed the token but hasn't reached
`wait_for` yet.

**Early resumes.** A resume can arrive before `wait_for`; with no owner it returns `NotFound`. To
buffer them, `claim` the token at start — values sent early are queued and delivered in order.
Otherwise return a non-2xx status when you see `Resumed::NotFound` so the provider retries;
webhook URLs respond `404` automatically.

**Typed tokens.** `fn decision(expense_id: i64) -> Token<Decision> { Token::new(format!("expenses.{expense_id}.decision")) }`
shares the string and payload type at compile time, so `run.wait_for(decision(id))` needs no
turbofish and the resuming handler is type-checked. Plain strings still work anywhere a token is
accepted, and `Token<T>` serializes as its string.

**Resume and webhook URLs.** `workflow::resume_url(token, value)` returns a signed `ResumeUrl`
(`Display` + `Serialize`) for a fixed payload — chain `.expires(3.days())` and
`.respond(handler, args)`; the handler takes `workflow::Resume<T>` as its final parameter and
routes without that extractor fail to compile. `Extracting Resume<T>` verifies the signature,
resumes before your handler runs, and yields `resume.value` and `resume.outcome`; invalid or
expired signatures return `403`. `workflow::webhook_url(token)` produces a signed callback an
external service POSTs JSON to: invalid JSON gets `400` while the run keeps waiting, and the body
decodes as `T` on the next advance (a schema mismatch fails the run). By default Laravel serves
these URLs itself with `202 Accepted` (`404` when no run owns the token). Signatures prove only
that Laravel made the URL, so attach `Authenticate` for sensitive approvals — link scanners
follow links.

**Inboxes.** `run.inbox_for::<T>(token)` receives many messages; each `votes.next()` suspends
until one arrives, in arrival order. `.timeout(5.days())` on a read returns `None` and records
the timeout so replays exit the loop at the same point even if late messages arrive; a later
`next()` keeps listening. The first `next()` claims the token and the inbox then delivers
everything sent to it, including messages that arrive during a step — claim at start to keep
earlier ones. Messages replay on every advance, so a run may read one inbox at most 1,000 times.
Resume and webhook URLs work for inbox tokens, but every request appends a message, so dedupe by
sender.

### Inspecting and cancelling runs

```rust
let run = workflow::find(run_id).await?.or_abort(404)?;   // RunInfo: Serialize

workflow::cancel(run_id).reason("the customer closed their account").await?;
```

`RunInfo` offers `status()`, `steps()` (with attempt counts and timing), `output::<T>()`,
`error()`, `attributes()`, `waiting_for()`, plus `id()`, `workflow()`, `purged()`, `wake_at()`,
`created_at()`, and `finished_at()`. A wait record's `timed_out()` separates timed-out waits from
resumed ones. `workflow::cancel` stops an active run and dispatches `RunCancelled`; the running
step finishes, no further steps start, and the optional reason appears in `workflow:show`,
`RunInfo::error()`, and the event. `RunId` is a UUID that binds and decodes as a `uuid` column, so
store it on a model (`table.uuid("onboarding_run_id").nullable()`).

`workflow::runs()` (0.4.0) returns recent runs newest first as `RunSummary` (id, workflow name,
status, attributes, timestamps), default limit 50, filtered with `.workflow(..)`, `.status(..)`,
`.attribute(key, value)`, and `.limit(n)`; pass `summary.id` to `workflow::find` for steps,
output, or error. `workflow::retry(run_id).await?` requeues a failed run and reuses completed
steps' results, returning `false` if the run doesn't exist, hasn't failed, or was purged.

| Command | Description |
|---|---|
| `workflow:list` | Runs newest first; `--status=failed`, `--name=users.onboard`, `--attribute tenant=acme` |
| `workflow:show {id}` | Input, status, attributes, output or error, and each step's attempts, timing, errors |
| `workflow:retry {id}` | Resumes a failed run from the failing step, keeping earlier steps and resetting its retries |
| `workflow:cancel {id}` | Cancels active runs; `--reason="..."` records why |
| `workflow:recover` | Requeues runs whose start, sleep, timeout, or retry was due at least 15 minutes ago, and resumed runs that haven't continued |
| `workflow:prune` | Removes runs finished over 24 hours ago; `--hours=72` |

`--json` on `workflow:list` or `workflow:show` gives single-line JSON. Without IDs,
`workflow:cancel` targets unfinished runs matching `--status`, `--name`, and `--attribute`, capped
at `--limit` (default 50), and prompts unless `--force`. Schedule `workflow:recover` every five
minutes and `workflow:prune` daily: a crash between persisting a run and enqueuing its wake-up,
or a cleared queue, strands a run. Since 0.7.0 `workflow:recover` waits until a run is 15 minutes
overdue before requeueing it, so it doesn't repeat jobs still in a busy queue — run it by hand
after clearing a queue, then again after 15 minutes.

### Events and tracing

`laravel::workflow::events` provides `RunCompleted`, `RunFailed` (after the permanent failure and
its `failed` hook), and `RunCancelled` (with `reason`). Failed runs also reach the error handler,
and context values captured at start are restored before listeners run. Each advance creates a
tracing span named after the workflow (`workflow users.onboard`), each step attempt a child span
(`step charge card`) with run ID, step name, and attempt; starting or resuming continues the
caller's trace.

### Testing workflows

Tests use the `memory` store and the `sync` queue connection, so no tables and no worker are
needed. `workflow::fake()` records starts: `assert_started::<T>()`,
`assert_started_where::<T>(|run| run.user_id == 1)`, `assert_started_times::<T>(n)`,
`assert_nothing_started()`.

```rust
let run = app.workflow(OnboardUser { user_id: user.id }).await;

run.assert_sleeping();

app.travel(3.days());
run.advance().await.assert_completed();
```

`app.workflow(..)` starts and advances until completion or suspension; `app.travel` plus
`run.advance()` simulates a worker. Assertions: `assert_completed`, `assert_completed_with(v)`,
`assert_failed`, `assert_failed_with(message)`, `assert_sleeping`, `assert_waiting_for(token)`,
`assert_retrying(name)`, `assert_step_ran(name)`, `assert_step_not_ran(name)`,
`assert_step_tries(name, count)`. Stub a step with `.with_step("charge card", Receipt { .. })` —
stubs record as completed with zero attempts. `.claim(token)` tests early resumes. Deliver waits
with `run.resume(token, value)` (string or `Token<T>`), once per message for inboxes; test a
`.timeout(..)` branch by traveling past it and calling `run.advance()` without resuming.

## Tasks

```rust
use laravel::task;

let (users, orders) = task::try_join!(
    db::table("users").count(),
    db::table("orders").count(),
)?;
```

Pass futures **without** `.await` — the macro awaits them. `task::try_join!` returns outputs in
order or short-circuits on the first error; `task::join!` is for non-`Result` futures;
`task::select!` runs the winning branch and drops the rest. They are Tokio re-exports running in
the current task, so branches can borrow locals, and they interleave on one thread — blocking
code stalls them all.

| Helper | Use |
|---|---|
| `task::map(items, limit, async \|item\| ..)` | Bounded concurrency, results in input order |
| `task::timeout(dur, fut)` | Deadline; `task::TimedOut` renders as `504`, `??` unwraps both layers |
| `task::sleep(dur)` | Cancellable pause |
| `task::background(fut)` | Background work the server waits for on shutdown |
| `task::spawn(fut)` | Detached task carrying app context; dropping the handle doesn't cancel it |
| `task::spawn_blocking(f)` | CPU-bound or blocking work |
| `task::fake_sleep()` | Tests only: `sleep` returns at once and records durations; `.and_travel()` also moves the clock (0.6.0) |

`task::map` stops starting items and cancels in-flight ones on the first error. `task::background`
takes a future returning `laravel::Result<()>`, reports errors and panics, and only returns an
error when the app is already shutting down; `SERVER_SHUTDOWN_TIMEOUT` bounds the wait, console
commands also wait, and unfinished work is lost if the process dies. `task::spawn` requires owned
data (`async move`), surfaces a panic when awaited, and does not auto-report errors. A
`spawn_blocking` closure can't be cancelled mid-flight — a `timeout` only stops waiting.
`task::sleep(500.milliseconds()).await` pauses without blocking the thread, so other requests keep
running. `task::timeout` cancels the operation and yields `task::TimedOut`; match on the outer
`Result` to fall back cleanly (for example to a cached value) instead of failing the request.
Since 0.6.0 `task::fake_sleep()` (bound to a variable — dropping it restores real pauses) makes
every `task::sleep` return at once and records the durations in `sleeps.slept()`; chain
`and_travel()` to also move the clock forward by each sleep (the clock then stands still between
sleeps until `app.travel_back()`).

Use these instead of `tokio::spawn`: they propagate the context and tracing span, so `resolve`,
`config`, the HTTP client, and logging keep working.

### Ticks

```rust
Application::configure()
    .with_ticks(|ticks, _| {
        ticks
            .every(10.seconds(), flush_view_counts)
            .name("flush-view-counts")
            .when(|host| host.is_server())
            .run_on_shutdown();
    });
```

A tick runs an async callback on a repeating interval in each server process and each queue
worker; each interval starts after the previous tick finishes, so ticks never overlap. Callbacks
return `()` or `laravel::Result<()>` and may inject `Inject<T>` and `Section<T>`; errors and
panics are reported and scheduling continues. A service provider registers ticks with
`app.ticks()` in `register`.

| Method | Effect |
|---|---|
| `name("flush-view-counts")` | Names the tick for logs and tests |
| `immediately()` | Runs once at process start instead of waiting an interval |
| `jitter(2.seconds())` | Randomizes each wait so processes don't tick in lockstep |
| `run_on_shutdown()` | Runs once more during shutdown, after in-flight work finishes |
| `when(\|host\| host.is_server())` | Runs only in accepted processes, evaluated before each tick |

Ticks run in `serve` and `queue:work`; other commands, the scheduler, and tests don't.
`Host::Server` is the HTTP server, `Host::Worker { queues, .. }` a worker with its connection and
queue names, and `Host::Command` a long-running command that opted in with
`#[command("feeds:watch", long_running, with_ticks)]`. Filter on either side — `.when(|host| host.is_server())`
for web-only work, `.when(|host| host.is_worker())` for worker-only — or match the worker's queues:

```rust
ticks
    .every(10.seconds(), flush_priority_metrics)
    .when(|host| match host {
        Host::Worker { queues, .. } => queues.iter().any(|queue| queue == "high"),
        _ => false,
    });
```

`foundation::host()` returns `None` in one-off commands and tests, so
`foundation::host().is_some_and(|host| host.is_worker())` works inside a job or service. Each
process runs its ticks independently — for once-per-fleet work use the scheduler. Tests call
`app.tick("flush-view-counts").await?`, which ignores `when`.

## Events

```rust
use laravel::event::{Event, listener};

#[derive(Event)]
pub struct OrderPlaced {
    pub order_id: i64,
    pub email: String,
}

#[listener]
pub async fn send_receipt(event: Event<OrderPlaced>) -> laravel::Result<()> {
    Ok(())
}

OrderPlaced { order_id: 42, email: "t@example.com".into() }.dispatch().await?;
```

Events store owned values, so clone or copy anything listeners need. A listener takes `Event<T>`
(derefs to the event), returns `()` or `laravel::Result<()>`, and may take `Inject<T>` /
`Section<T>` in any order after it. `#[listener]` functions are discovered in the `app` crate
(any module that `src/lib.rs` declares); packages opt in with
`app.events().discover(env!("CARGO_CRATE_NAME"))` in `register`, and apps whose crate isn't
`app` call `events.discover(..)` in `with_events`. Register without the attribute with
`events.listen(..)`, which infers the event type — don't also pass a `#[listener]` function or it
runs twice.

`event::has_listeners::<OrderPlaced>()` reports whether any listener is registered (0.4.0), and
`laravel event:list` lists every listener under its event in run order, marking at-dispatch and
queued listeners (`-vv` full paths, `--event=..` filter, `--json`); a listener listed twice runs
twice.

`dispatch()` awaits listeners sequentially in registration order and returns the first failure,
skipping the rest; report instead of returning to keep a request alive. `dispatch_background()?`
runs them in a process-local task without `.await`, reports errors itself, and waits for
`SERVER_SHUTDOWN_TIMEOUT` on shutdown — but it is memory-only, unretried, and lost on a crash.
Inside a transaction listeners wait for commit (a rollback discards them) and failures come back
from `db::transaction` as `AfterCommitError` while the writes stay committed — don't retry the
transaction.

### Queued listeners

`#[listener(queued)]` pushes the event to the queue, so the event must also derive `Queueable`.
Non-queued listeners still run inline. After `Event<T>`, a queued listener may take `Inject<T>`,
`Section<T>`, and `&Attempt`; model fields reload, and a deleted row deletes the job unless the
listener sets `fail_when_missing_models`. All `#[job]` options apply, plus `connection` and
`delay`:

```rust
#[listener(queued, connection = "redis", queue = "emails", delay = 10.minutes(), tries = 3, backoff = 1.minutes())]
pub async fn send_receipt(event: Event<OrderPlaced>) -> laravel::Result<()> { Ok(()) }
```

The job is named by the listener's module path (`app::listeners::send_receipt`); set
`name = "app::listeners::send_receipt"` before renaming or moving one with jobs in flight.

A unit struct's `impl` with `#[listener(queued)]` gets optional hooks (none take `self`):
`handle` (the work), `failed` (`Event<T>`, `&laravel::Error`), `should_queue(&T) -> bool` (runs
before the push, so skipped listeners never touch the queue), `middleware(&T)`, and
`debounce_id(&T)`. Debouncing: `#[listener(queued, debounce_for = 1.minutes())]` with
`debounce_id` per user (without it every `Updated<User>` shares one key), plus `max_wait` to cap
the delay. State lives in the default cache store.

`#[listener(at_dispatch)]` runs in the transaction instead, so its writes commit or roll back with
it and a `?` error rolls back — keep those listeners fast, since row locks are held.
`#[event(at_dispatch)]` marks every listener of an event, and `events.listen_at_dispatch(..)`
does it for a manual registration.

### Testing events

`event::fake()` records dispatches without running listeners: `assert_dispatched::<T>()`,
`assert_dispatched_where::<T>(|event| ..)`, `assert_dispatched_times::<T>(n)`,
`assert_not_dispatched::<T>()`, `assert_not_dispatched_where`,
`assert_nothing_dispatched()`, and `events.dispatched::<T>()` for the raw list. Narrow it with
`.only::<T>()` / `.except::<T>()`. `app.listener(handler, event)` runs one listener in isolation
(and pushes a queued listener's job, which `sync` then executes before returning). For queued
listeners use `queue::fake()` — `event::fake()` would stop the job from ever reaching the queue —
and assert on `Queued<send_receipt>`, or run `app.job(Queued::<send_receipt>::new(event))`
directly to test one attempt.

## Broadcasting

```rust
#[derive(Event)]
#[event(broadcast(name = "order.shipped", private = "orders.{order}", public = "shipping"))]
pub struct OrderShipped {
    pub order_id: i64,
    #[event(rename = "trackingNumber")]
    pub tracking_number: String,
    #[event(skip)]
    pub warehouse: String,
    pub(crate) internal_note: String,
}
```

`BROADCAST_CONNECTION` picks `reverb`, `log` (writes name, channels, and payload; the local
default), or `discard` (also chosen when unset). Broadcasts go through the queue, so the app, a
worker, and `reverb:start` must all run locally — `BROADCAST_QUEUE_CONNECTION` and
`BROADCAST_QUEUE` pick a dedicated connection and queue.

`public`, `private`, and `presence` set visibility and may repeat; each `{field}` placeholder is
replaced from the event (private fields included), and a model field formats as its route key.
Without `name` the event broadcasts under its struct name. The payload is the `pub` fields
(which must be `Serialize`); `pub(crate)` and private fields are omitted, and
`#[event(rename = "..")]` / `#[event(skip)]` adjust individual fields. Every subscriber sees the
same payload, so include only what all of them may see.

For a custom payload, channels, name, or condition, use `#[event(broadcast)]` and implement
`Broadcast`: `broadcast_on(&self) -> Result<Vec<Channel>>` (e.g.
`Channel::private(format!("orders.{}", self.order_id))?`), optionally `broadcast_with` (must
return a JSON object), `broadcast_as` for the name, and `broadcast_when` — returning `false` skips
the broadcast but still runs listeners.

Channel authorization lives in `src/routes/channels.rs`, served at `POST /broadcasting/auth`
(`routing.channels` in `src/app.rs`): `channel.private("orders.{order}", order)` and
`channel.presence("teams.{team}", team)`, where the callback takes handler arguments
(`Authenticated<User>`, `Params`, models, `Inject<T>`) and returns `bool`, or
`Option<Member>` (`Member::new(id, json!({..}))`) for presence. Reverb never reads your database or
sessions; Echo asks your app, and Laravel signs the answer with `REVERB_APP_SECRET`.

Dispatch options on `broadcast::event(event)`: `.to_others()` (reads `X-Socket-ID` and excludes
only that tab — everyone, if the header is missing), `.except_socket("123.456")`,
`.via(name)` (a named broadcast connection), `.on_connection(name)`, `.on_queue(name)`.

One-off messages need no event struct:

```rust
broadcast::private(format!("exports.{export_id}"))
    .send("export.progress", json!({ "percent": 75 }))
    .await?;
```

`broadcast::public`, `::private`, and `::presence` take the channel name without its prefix;
`send` goes through the queue, `send_now` publishes immediately, both accept the dispatch options,
and no listeners run. A dotted name needs a leading dot when listening in Echo
(`'.export.progress'`).

Delivery is a queued job prepared before listeners run: 3 attempts with 1 s and 5 s backoff; a
Reverb `4xx` other than `408`/`409`/`429` fails without retry. Inside a transaction the broadcast
waits for commit and is discarded on rollback. `immediately` on the attribute publishes during the
dispatch and returns Reverb's error directly (still after commit, surfacing as
`AfterCommitError`); leave broadcasting queued so a Reverb outage doesn't fail requests. Channel
names allow ASCII letters, digits, `_ - = @ , . ;` and at most 200 bytes; event names at most 200
bytes with no `pusher:` prefix; more than 100 channels splits into several requests.

Testing: `broadcast::fake()` records broadcasts while listeners still run —
`assert_broadcasted::<T>()`, `assert_broadcasted_where::<T>(|event| event.channels == ["private-orders.42"] && event.payload["tracking_number"] == "TRACK-123")`,
`assert_broadcasted_times`, `assert_not_broadcasted`, `assert_nothing_broadcasted`, and
`broadcasts.broadcast_named("export.progress")` for one-off messages.

## WebSockets

Reverb is a local WebSocket server so you can develop realtime features with broadcasting and
Laravel Echo on your machine without running an external service — start it alongside the app,
dispatch an event from a handler, and watch the update arrive in the browser.

Reverb implements the **Pusher protocol** rather than a raw WebSocket wire format, so you don't
build message framing, reconnection handling, or channel routing yourself: Echo, `pusher-js`, and
any Pusher-compatible client connect without custom adapters, and moving to managed Reverb on
Laravel Cloud means changing only environment variables. Connections are organized around named
channels rather than messages passed between individual sockets, in five kinds: public (anyone
subscribes), private (`private-*`, authorized by a callback in `src/routes/channels.rs` returning
`true`/`false`), presence (`presence-*`, authorized by returning the member's details, tracking
who is subscribed), cache (`cache-*`, `private-cache-*`, `presence-cache-*`, which remember the
most recent event and replay it to new subscribers), and client events (`client-*`, sent between
browsers through Reverb without an HTTP request).

Reverb needs no access to your database or sessions: on a private or presence subscribe, Echo
asks the app at `POST /broadcasting/auth`, and Laravel signs the answer with `REVERB_APP_SECRET`
so Reverb can verify it directly. The app uses the same secret to sign the HTTP requests that
publish broadcasts. Channel authorization itself is covered under [Broadcasting](#broadcasting).

### Installation

The server is enabled by the optional `reverb` Cargo feature, off by default so applications that
don't run it don't compile its dependencies:

```toml
laravel-rust = { version = "0.5", features = ["database-postgres", "redis", "sqs", "reverb"] }
```

Enabling `reverb` registers the `reverb:start` command. The feature is needed only to run the
server locally — publishing to managed Reverb works without it.

### Configuration

Reverb reads its server address and application settings from environment variables in `.env`. For
most local setups you set only the application credentials and keep the defaults for everything
else.

#### Application credentials

Before a browser or the app can talk to Reverb, both sides need matching credentials to verify
WebSocket connections and signed broadcast requests. Set all three, or `reverb:start` exits with
an error:

```ini
REVERB_APP_ID=my-app-id
REVERB_APP_KEY=my-app-key
REVERB_APP_SECRET=my-app-secret
```

`reverb:start` reads the same three variables as the `reverb` broadcast connection, so the app and
the local server stay in sync without duplicating credentials. Keep `REVERB_APP_SECRET` on the
server; browsers need only `REVERB_APP_KEY`, which `.env` exposes to Vite as `VITE_REVERB_APP_KEY`.

#### Server address

By default Reverb listens on `0.0.0.0` and port `8080` so it accepts connections on every
interface. Set `REVERB_SERVER_HOST` and `REVERB_SERVER_PORT` to bind only to loopback or to avoid a
busy port:

```ini
REVERB_SERVER_HOST=0.0.0.0
REVERB_SERVER_PORT=8080

REVERB_HOST=localhost
REVERB_PORT=8080
```

Keep the server address distinct from `REVERB_HOST`/`REVERB_PORT`: the first pair tells
`reverb:start` which address to bind, the second tells the app and browsers where to connect —
Reverb may listen on `0.0.0.0:8080` while browsers connect to `localhost:8080`.

| Variable | Default | Purpose |
|---|---|---|
| `REVERB_SERVER_PATH` | Empty | Prefixes every Reverb route with a path, e.g. `/reverb`, when a reverse proxy forwards a subpath |
| `REVERB_MAX_REQUEST_SIZE` | `10000` | Largest HTTP API request body in bytes; larger requests get `413` |

#### TLS

Browsers block insecure `ws://` connections from pages served over HTTPS. Point
`REVERB_SERVER_TLS_CERT` at a PEM certificate and `reverb:start` serves `wss://` and `https://`
directly. The `reverb` broadcaster trusts the operating system's certificate store, so a locally
trusted authority works for both browsers and the app — `mkcert -install && mkcert localhost`
creates `localhost.pem` and `localhost-key.pem`:

```ini
REVERB_SERVER_TLS_CERT=localhost.pem
REVERB_SERVER_TLS_KEY=localhost-key.pem

REVERB_HOST=localhost
REVERB_SCHEME=https
```

With `REVERB_SCHEME=https` Echo connects over `wss://` and the app publishes over `https://`. When
the certificate is set, `reverb:start` accepts only TLS on its port and prints
`Reverb running at wss://…`. You need `REVERB_SERVER_TLS_KEY` only when the private key is in a
separate file; otherwise the key is read from the certificate file, and a certificate holding no
key makes `reverb:start` exit telling you to set `REVERB_SERVER_TLS_KEY`. Relative paths resolve
against the app's base path, and the certificate file may hold intermediate certificates after the
server's.

#### Allowed origins

Reverb accepts WebSocket connections from any origin (`*`) by default. To mirror stricter rules,
set a comma-separated list of hostnames:

```ini
REVERB_APP_ALLOWED_ORIGINS=localhost,*.myapp.test
```

Each entry is compared against the hostname of the browser's `Origin` header, so list hostnames
rather than full URLs with schemes or ports. `*` matches any sequence of characters in the
hostname: `*.myapp.test` allows `http://app.myapp.test:5173` and rejects both `https://myapp.test`
and connections without an `Origin` header.

#### Connection timeouts and limits

Reverb checks that idle connections are still alive and caps message sizes and subscriptions per
application. The defaults work for most local development:

| Variable | Default | Purpose |
|---|---|---|
| `REVERB_APP_PING_INTERVAL` | `60` | Seconds a connection may stay silent before Reverb pings it; if it stays silent that long again, Reverb closes it |
| `REVERB_APP_ACTIVITY_TIMEOUT` | `30` | Seconds browsers wait without hearing from Reverb before sending a ping |
| `REVERB_APP_MAX_MESSAGE_SIZE` | `10000` | Largest WebSocket message a browser may send, in bytes |
| `REVERB_APP_MAX_CONNECTIONS` | No limit | Maximum simultaneous open WebSocket connections for the application |
| `REVERB_APP_MAX_CHANNELS_PER_CONNECTION` | `1000` | Maximum channels one browser connection may subscribe to at once |

#### Client events

Reverb relays `client-` events sent with Echo's `whisper` directly to the other subscribers on the
channel. `REVERB_APP_ACCEPT_CLIENT_EVENTS_FROM` controls which connections may send them:

- `members` (default): only connections subscribed to the channel may send. On presence channels
  Reverb attaches the sender's presence `user_id`, so a browser cannot impersonate another member.
- `all`: any open connection may send, even if it is not subscribed to the channel.
- `none`: disables client events and replies to each one with an error.

#### Rate limiting

Reverb can cap how many messages each connection may send in a window. Off by default; turn it on
when testing how a frontend handles throttled connections:

```ini
REVERB_APP_RATE_LIMITING_ENABLED=true
REVERB_APP_RATE_LIMIT_MAX_ATTEMPTS=60
REVERB_APP_RATE_LIMIT_DECAY_SECONDS=60
REVERB_APP_RATE_LIMIT_TERMINATE=false
```

Each window starts when a connection sends its first message and lasts
`REVERB_APP_RATE_LIMIT_DECAY_SECONDS` seconds (default `60`), during which the connection may send
up to `REVERB_APP_RATE_LIMIT_MAX_ATTEMPTS` messages (default `60`). Exceeding the limit replies
with a rate-limit error and leaves the connection open; `REVERB_APP_RATE_LIMIT_TERMINATE=true`
closes it instead.

#### Serving multiple applications

Environment variables configure one application. When you develop two side by side, one local
server can serve both if you register the second in a `src/config/reverb.rs` configuration file.
Start from `Reverb::from_env(env)`, build each extra app with `App::new`, adjust the fields you
need, and push onto `reverb.apps`:

```rust
// src/config/reverb.rs
use laravel::config::reverb::{App, ClientEvents, Reverb};
use laravel::config::{self, Env};

#[config::section]
fn reverb(env: &Env) -> Reverb {
    let mut reverb = Reverb::from_env(env);

    let mut admin = App::new(
        env.require::<String>("ADMIN_REVERB_APP_ID"),
        env.require::<String>("ADMIN_REVERB_APP_KEY"),
        env.require::<String>("ADMIN_REVERB_APP_SECRET"),
    );

    admin.allowed_origins = vec!["admin.myapp.test".into()];
    admin.client_events = ClientEvents::None;

    reverb.apps.push(admin);

    reverb
}
```

Declare `mod reverb;` in `src/config/mod.rs` so the application loads the file.

### Running the server

Once the `reverb` feature is enabled and credentials are in `.env`:

```shell
laravel reverb:start
```

Reverb listens on `0.0.0.0:8080` by default and prints its WebSocket URL when it is ready. Press
`Ctrl+C` to stop it; Reverb closes open connections before exiting. For a different host or port
for one run without touching `.env`, pass `--host` or `--port`, and `--path` to override
`REVERB_SERVER_PATH`:

```shell
laravel reverb:start --host=127.0.0.1 --port=9000
laravel reverb:start --path=/reverb
```

Because Laravel delivers broadcast events through the queue by default, run the web server and a
queue worker in another terminal alongside `laravel reverb:start`; `laravel dev` starts the web
server, queue worker, and Vite together.

### Debugging

By default Reverb prints only its startup address. Pass `--debug` to watch live server activity
when troubleshooting a missed event or a failed subscription:

```shell
laravel reverb:start --debug
```

With `--debug`, Reverb prints connections opening and closing, channel subscriptions and
unsubscriptions, whispers, published events with their recipient counts, and protocol errors.

### Reverb middleware (0.4.0)

`reverb:start` runs its own HTTP server, so application middleware does not run in front of it.
Register the same `#[middleware]` functions with `with_reverb(|reverb, _| { reverb.middleware(ensure_proxied); })`
in `src/app.rs`. It runs once on every Reverb request — WebSocket upgrades (`/app/{key}`),
the publishing API (`/apps`), and `/up` — when a connection opens, not per message. It has no
session, cookies, or logged-in user (inspect `request.path()` to skip endpoints like `/up`);
returning a response before `next` sends a plain HTTP response without upgrading, and errors
(e.g. `abort(403)`) respond with that status and an empty body.

### Production

`reverb:start` is for local development: it runs in a single process, keeps all connections and
channel state in memory, and does not scale across multiple servers. In production use managed
Reverb on Laravel Cloud, which handles TLS and scaling, and point `REVERB_APP_ID`,
`REVERB_APP_KEY`, `REVERB_APP_SECRET`, `REVERB_HOST`, `REVERB_PORT`, and `REVERB_SCHEME` at the
cluster — the app publishes to it without running `reverb:start`.

## Processes

```rust
use laravel::process::{Process, process};

process::run(["node", "report.js"]).await?.ensure_successful()?;

Process::new(["bash", "import.sh"])
    .path("scripts")
    .timeout(2.minutes())
    .env("IMPORT_PATH", "storage/imports")
    .run()
    .await?
    .ensure_successful()?;
```

Commands run without a shell, so request input can't change what executes. `Process::shell(..)`
(`sh -c` / `cmd /C`) is for pipes, redirects, and globs — never interpolate untrusted input into
it. Processes run in the app's base path; `.path("frontend")` (or an absolute path) changes that.
They inherit the app's environment, including `.env`: `.env(k, v)`, `.envs([(k, v)])`, and
`.remove_env(k)` adjust it, and `.without_inheriting_env()` plus the variables the program needs
(usually `PATH`) keeps secrets like `APP_KEY` from leaking to untrusted programs. `.input(bytes)`
writes stdin and closes it; without it stdin is closed immediately so nothing hangs.

`ProcessResult` offers `command()`, `successful()`, `failed()`, `exit_code()` (`None` when
killed), `output()`, `error_output()`, `see_in_output(..)`, `see_in_error_output(..)`, and
`output_bytes()` / `error_output_bytes()` for binary output. A non-zero exit still returns
`Ok(result)`; `ensure_successful()` converts it to `ProcessFailed` (with command, exit code, and
trailing output; a `500` from a handler, `error.is::<ProcessFailed>()` to inspect). `run` itself
errors when the binary can't start (`io::ErrorKind::NotFound`) or times out (`ProcessTimedOut`,
whose `result()` holds the output captured before termination). Default timeout is 60 s;
`forever()` disables it and `idle_timeout(30.seconds())` kills a silent process (`is_idle()` on
the timeout error says which fired).

Streaming and long-running processes: `on_output(|output| ..)` receives chunks live (match on
`output.kind()`), `.quietly()` stops buffering them in the result, `start()?` returns a
`RunningProcess`, `wait()` gives the result, `chunks()` yields an async stream (callable once),
and `wait_until(|output| output.text().contains("Listening"))` returns `true` on a match or
`false` if the process exited first — keep match strings short, since chunks can split them.
`stop(10.seconds())` sends `Signal::Terminate` and force-kills after the grace period (Windows
terminates immediately) and returns a `ProcessResult`; `signal(Signal::User2)` sends any Unix
signal. Dropping a `RunningProcess` or cancelling a `run`/`wait`/`stop` future kills the child and,
on Unix, its process group. Run several with `task::try_join!` — a startup failure or timeout
terminates the others.

`process::fake()` records commands without executing them; every faked command succeeds with
empty output. `.with(pattern, result)` matches wildcards in registration order and takes a string,
`process::result()`, `process::sequence`, or a closure over `&Invocation`;
`process::result()` chains `.output`, `.error_output`, `.exit_code`, `.timed_out()`, and
`.failed_to_start(io::ErrorKind::NotFound)`. An exhausted sequence errors, streamed fakes deliver
one line at a time, and `.prevent_stray_processes()` fails anything unmatched. Assertions:
`assert_ran("bash import.sh")`, `assert_ran_times`, `assert_not_ran`, `assert_ran_in_order([..])`,
`assert_ran_where(|p| p.program() == "convert" && p.arguments() == ["my photo.png", "thumbnail.png"])`,
and `assert_nothing_ran()`. `Invocation` exposes `command`, `program`, `arguments`, `path`,
`timeout`, `env`, and `input`; command strings quote spaced arguments, so compare `program()` and
`arguments()` for exact lists.

Guides: <https://laravel.com/rust/docs/broadcasting> ·
<https://laravel.com/rust/docs/events> ·
<https://laravel.com/rust/docs/processes> ·
<https://laravel.com/rust/docs/queues> ·
<https://laravel.com/rust/docs/tasks> ·
<https://laravel.com/rust/docs/websockets> ·
<https://laravel.com/rust/docs/workflows>
