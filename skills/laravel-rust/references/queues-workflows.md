> Verified against the laravel-rust 0.3.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-14 — re-verify before relying on signatures if the project pins a different 0.3.x.

# Queues, workflows, tasks, events, and broadcasting

Official guides: `queues`, `workflows`, `tasks`, `events`, `broadcasting`, `websockets`,
`processes`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Bare `database` feature → compile error. ✅ `database-sqlite` / `database-postgres` / `database-mysql`.
- ❌ `queue:work` against `sync`/`discard` connections. ✅ Workers need `database`, `redis`, `sqs`, or `cloud`.
- ❌ Assuming a release is free. ✅ A release counts as an attempt; set `tries` or `retry_for` deliberately.
- ❌ `tokio::spawn` in a handler — `config`, `resolve`, URL generation panic inside it. ✅ `task::spawn` / `task::background`, which carry the app context.
- ❌ `Process::new(["node report.js"])` — the whole command line in one argument fails to start. ✅ One argument per word; `Process::shell` only for pipes and globs.
- ❌ Non-durable side effects between workflow steps. ✅ Every durable operation is a method on `&Run` (`run.step`, `run.sleep`), recorded in the store.
- ❌ CPU-bound work inside an async job. ✅ `task::spawn_blocking` — a `timeout` can only cancel at `.await` points.
- ❌ `schedule:run` on more than one server. ✅ `Task::on_one_runner()`.
- ❌ Broadcasting an event with generic parameters. ✅ Named-field or unit structs only.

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

Jobs live anywhere (conventionally `src/jobs/`) and are discovered automatically. `handle`
consumes `self` and may also take `Inject<T>`, `Section<T>`, and `&Attempt`, in any order.
Each job runs in a fresh application context — no request, no session — and context values
present at dispatch (like the active tenant) propagate into it.

A job may store **models** as fields; Laravel serializes only the primary key and reloads the
record before `handle`. Add `fail_when_missing_models` to fail instead of deleting the job when
the row is gone.

| `#[job]` option | Description | Default |
|---|---|---|
| `queue = "podcasts"` | Default queue when `on_queue` is not given | Connection default |
| `tries = 3` | Maximum attempts, including releases | `1` |
| `backoff = 30.seconds()` | Delay before retry, or a list per retry | None |
| `timeout = 2.minutes()` | Max duration of one attempt | 60 s |
| `retry_for = 1.hours()` | Time window for retries, replacing `tries` | No limit |
| `max_errors = 3` | Failed attempts before stopping | Governed by `tries` |
| `debounce_for`, `max_wait` | Deduplication window | Not debounced |
| `name = "podcasts.process"` | Stable name in the payload | Type path |
| `fail_when_missing_models` | Fail instead of deleting | Deletes |

Dispatch modifiers: `.on_connection("redis")`, `.on_queue("high")`, `.delay(5.minutes())`,
`.after_commit()`, `.sync()`, `.dispatch_all([..])`, `.dispatch_after_response()`.

Inside a job, `&Attempt` offers `release(1.minutes())`, `delete()`, and `fail(error)`.

### Job middleware

```rust
use laravel::queue::{Next, middleware};
use laravel::rate_limit::{self, Limit};

#[middleware]
pub async fn mail_rate_limit(next: Next) -> laravel::Result<()> {
    rate_limit::attempt("mail", Limit::per_second(14)).await??;

    next.run().await
}
```

Assign with `#[job(middleware = [mail_rate_limit])]`. Parameters **before** `next` are injected;
parameters **after** `next` come from the job (declare them in the attribute's arguments).

### Chains and batches

`.chain([JobB, JobC])` runs jobs in order, stopping on the first failure.
`Batch::new([..]).then(..).catch(..).finally(..).dispatch()` tracks a group; batches need their
tables (`laravel::queue::tables!()`).

### Worker

```shell
laravel queue:work --queue=high,default
laravel queue:work --stop-when-empty
laravel queue:retry <id>
laravel queue:restart
laravel queue:pause --all        # or a queue name
laravel queue:continue
laravel queue:clear --force      # required in production
```

Restarts, pauses, and `schedule:interrupt` travel through the default cache store — `memory`
warns and `discard` fails.

Configuration: `QUEUE_CONNECTION` (`database` default), plus `REDIS_*`, `AWS_*` for SQS, and
`LARAVEL_CLOUD_*` for the `cloud` driver. `config.queue` names connections; drivers are
`database`, `redis`, `sqs`, `cloud`, `sync`, `discard`, plus anything an app registers via
`Drivers::extend`.

Events: `JobQueueing`, `JobQueued`, `JobProcessing`, `JobProcessed`, `JobAttempted`,
`JobReleased`, `JobFailed`, `JobTimedOut`, `JobRetrying` — `event.error` is present on
`Retrying`, `Failed`, and `Released`.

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

#[workflow]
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
suspends and the next advance is scheduled. No extra infrastructure — it runs on your workers.

Rules for `handle`: it must be deterministic given the stored step results, so no random values,
no clock reads outside steps, and no side effects outside `run.step`. Steps must be idempotent
by design (they run once, but the enclosing job may retry before the result is recorded).

`run.step("label", fut)` — a recorded step with retries/timeouts.
`run.parallel([..])` — concurrent steps.
`run.sleep(3.days())` — durable suspension.
`run.wait(..)` / `run.wait_for("token")` — suspend until an external event resumes the run; resume
by token or URL, with `resume_url(..)`, typed tokens, and inboxes.
`Run` inspection and `workflow:cancel`, `workflow:list`, `workflow:show` from the console.

Setup: `laravel::workflow::tables!()` in a migration, and a store — `database` by default.

## Tasks

```rust
use laravel::task;

let (users, orders) = task::try_join!(
    db::table("users").count(),
    db::table("orders").count(),
)?;
```

Pass futures **without** `.await` — the macro awaits them. `task::join!` when the futures aren't
`Result`s, `task::select!` to take the first finisher and drop the rest, `task::timeout(dur, fut)`.

| Helper | Use |
|---|---|
| `task::spawn(fut)` | Detached task carrying app context |
| `task::background(fut)` | Background work the server waits for on shutdown |
| `task::spawn_blocking(f)` | CPU-bound or blocking work |
| `task::Ticks` | Repeating work while the server or worker runs |
| `task::sleep(dur)` | Cancellable sleep |

Use these instead of `tokio::spawn`: they propagate the context and tracing span, so `resolve`,
`config`, the HTTP client, and logging keep working.

## Events

```rust
use laravel::event::{Event, listener};

#[derive(Event)]
pub struct OrderPlaced {
    pub id: i64,
}

#[listener]
async fn send_receipt(event: Event<OrderPlaced>) -> laravel::Result<()> {
    Ok(())
}

OrderPlaced { id: 42 }.dispatch().await?;
```

`#[listener]` functions are discovered in the `app` crate; others register through
`ApplicationBuilder::with_events`. `dispatch()` awaits listeners in registration order and returns
the first failure; inside a transaction they wait for commit unless marked
`#[event(at_dispatch)]` or registered with `Dispatcher::listen_at_dispatch`. `dispatch_background`
reports errors instead of returning them. Queued listeners (`#[listener(queued)]`) serialize the
event and run on a worker.

## Broadcasting

```rust
#[derive(Event)]
#[event(broadcast(private = "orders.{order_id}"))]
pub struct OrderShipped {
    pub order_id: i64,
    pub tracking_number: String,
}
```

Publishes the `pub` fields to the channel. For a custom payload or channel, use
`#[event(broadcast)]` + `impl Broadcast`. `public`/`private`/`presence` also send non-event
messages; `PendingBroadcast::to_others` excludes the sender; `Channels` authorizes subscriptions;
`fake()` records broadcasts in tests.

Delivery is a queued job (unless `immediately`), prepared before listeners run: 3 attempts with
1 s / 5 s backoff. A Reverb `4xx` other than `408`/`409`/`429` fails without retry. Channel names
allow ASCII letters, digits, `_ - = @ , . ;` and at most 200 bytes; event names at most 200 bytes
with no `pusher:` prefix; more than 100 channels splits into several requests.

Run Reverb locally with `laravel reverb:start` (needs the `reverb` feature).

## Processes

```rust
use laravel::process::{Process, process};

process::run(["node", "report.js"]).await?.ensure_successful()?;

Process::new(["bash", "import.sh"])
    .timeout(2.minutes())
    .env("IMPORT_PATH", "storage/imports")
    .run()
    .await?
    .ensure_successful()?;
```

Commands run without a shell, so request input can't change what executes. `Process::start`
returns a `RunningProcess` with `on_output`, `chunks`, `wait_until`, and `stop`. Default timeout is
60 s; `0` or less disables it. On Unix the process leads its own process group, so `stop` kills
its children. `fake()` stubs processes in tests.

Guides: <https://laravel.com/rust/docs/queues> ·
<https://laravel.com/rust/docs/workflows> ·
<https://laravel.com/rust/docs/tasks> ·
<https://laravel.com/rust/docs/events> ·
<https://laravel.com/rust/docs/broadcasting> ·
<https://laravel.com/rust/docs/processes>
