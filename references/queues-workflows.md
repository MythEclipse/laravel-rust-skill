> Verified against docs.rs/laravel-rust/0.1.1 on 2026-12-01 — re-verify before
> relying on signatures if the project pins a newer 0.1.x.

# Queues & Workflows

Covers `laravel::queue`, `laravel::workflow`, `laravel::schedule`, `laravel::event`,
`laravel::broadcast`, `laravel::task`, `laravel::process`. Sub-crate
`laravel-rust-queue` (https://docs.rs/laravel-rust-queue/0.1.1/laravel_rust_queue/)
is internal: re-exported wholesale by `laravel-rust`, lib named `laravel`, so paths
read `laravel::…`. No separate API to pin.

## Patterns ✅ / Anti-Patterns ❌

- ❌ bare `database` feature → compile error. ✅ `database-sqlite` / `database-postgres` / `database-mysql`.
- ❌ `queue:work` on `sync`/`discard` connections fails. ✅ Workers run `database`/`redis`/`sqs`/`cloud` connections.
- ❌ `queue:restart`/`queue:pause` with `memory` cache store warns other processes won't see it; `discard` store fails. ✅ Shared cache store.
- ❌ Assuming a release keeps the run: a release uses up a run like a failed run. ✅ Set `retry_for` (deadline) or `tries` (count) deliberately.
- ❌ `tokio::spawn` in a handler: `resolve`, `config`, `once` panic inside it. ✅ `task::spawn` carries app context and tracing span.
- ❌ `Process::new(["node report.js"])` — whole command line in one arg fails to start. ✅ Split args: `["node", "report.js"]`.
- ❌ Shell for user input: commands pass without a shell. ✅ Default; `Process::shell` only for pipes/globs.
- ❌ Non-durable side effects between workflow steps. ✅ Every durable op is a method on `&Run` (`run.step`, `run.sleep`), recorded in the store.
- ❌ `schedule:run` twice in one minute → tasks twice unless `Task::on_one_runner`.
- ❌ Broadcast events with generic parameters. ✅ Named-field structs or unit structs, no generics.

## API surface

### queue
- `#[derive(laravel::queue::Queueable)]` struct + `#[job(...)]` impl: `queue`, `tries`, `backoff = [..]`, `timeout`; `handle(self, Inject<..>) -> laravel::Result<()>`; `.dispatch().await?`.
- Failure controls: `retry_for`, `max_errors`, `Attempt::fail`, `failed` hook; worker dispatches `events::JobFailed`; `queue:retry` keeps ID + tries, fresh `retry_for`.
- Commands: `queue:work` (`--stop-when-empty`), `queue:retry`, `queue:restart`, `queue:pause`/`queue:continue` (`--all` or by name). Drivers extensible via `Drivers::extend`.

### workflow
- `#[derive(Queueable)]` + `#[workflow]`; `handle(self, run: &Run)`; `run.step("label", fut).await?`, `run.sleep(3.days()).await?`; `.start().await?` → run id. Each advance is a queue job; results in `store::Store`.

### schedule
- Define in `#[schedule::tasks]`, `ApplicationBuilder::with_schedule`, or `Registrar::schedule`. `Task` builders: frequency, constraints, `Task::blocking`, `Task::on_one_runner`, output, hooks.
- Commands: `schedule:run` (cron, every minute), `schedule:work` (local), `schedule:interrupt`, `schedule:list --json` (fields: `expression`, `command`, `description`, `next_due_date`, `next_due_date_human`, `timezone`, `has_mutex`, `repeat_seconds`, `environments`, `on_one_server`).

### event
- `#[derive(Event)]`; `#[listener]` fns auto-discovered in the `app` crate; others via `ApplicationBuilder::with_events`. `Dispatcher`, `Dispatcher::listen_at_dispatch`, `#[event(at_dispatch)]`.
- `dispatch()` awaits listeners in registration order, returns first failure; in a transaction listeners wait for commit unless `at_dispatch`. `dispatch_background` reports errors instead of returning them.

### broadcast
- `#[event(broadcast(private = "orders.{order_id}"))]` publishes `pub` fields; `#[event(broadcast)]` + `impl Broadcast` for custom payload/channels. `public`/`private`/`presence` publish non-event messages; `PendingBroadcast::to_others`; `Channels` authorizes; `fake()` records in tests.
- Delivery: queued job (unless `immediately`), prepared before listeners run; 3 attempts, 1 s/5 s backoffs; Reverb `4xx` other than `408`/`409`/`429` fails without retry. Channel names: ASCII letters, digits, `_ - = @ , . ;`, ≤200 bytes; event names ≤200 bytes, no `pusher:` prefix; >100 channels → several requests.

### task
- `join!`, `try_join!`, `select!`, `timeout`, `sleep` (calling task); `spawn`, `spawn_blocking`, `background` (shutdown waits), `Ticks` (repeats while server/worker runs).

### process
- `process::run([...]).await?` → `ProcessResult` (`.ensure_successful()?`); `Process::new([...]).timeout(..).env(k,v).shell(..).run()`; `Process::start` → `RunningProcess` (`on_output`, `chunks`, `wait_until`, `stop`), `fake()` for tests. Default timeout 60 s; ≤0 = none; Unix: process leads its own process group.

## Worked example

```no_run
use laravel::container::Inject;
use laravel::queue::job;
# pub struct AudioProcessor;
# impl AudioProcessor { async fn process(&self, id: i64) -> laravel::Result<()> { Ok(()) } }

#[derive(laravel::queue::Queueable)]
pub struct ProcessPodcast {
    pub podcast_id: i64,
}

#[job(
    queue = "podcasts",
    tries = 3,
    backoff = [10.seconds(), 1.minutes()],
    timeout = 2.minutes(),
)]
impl ProcessPodcast {
    async fn handle(self, audio: Inject<AudioProcessor>) -> laravel::Result<()> {
        audio.process(self.podcast_id).await
    }
}

# async fn example() -> laravel::Result<()> {
ProcessPodcast { podcast_id: 42 }.dispatch().await?;
# Ok(()) }
```
https://docs.rs/laravel-rust/0.1.1/laravel/queue/index.html

```no_run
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

        run.step("send tips", self.send_tips()).await
    }
}
```
https://docs.rs/laravel-rust/0.1.1/laravel/workflow/index.html

```
use laravel::Application;

Application::configure().with_schedule(|schedule, _| {
    schedule.call(|| async {}).name("prune").daily_at("02:00");
    schedule.command("inspire").hourly();
});
```
https://docs.rs/laravel-rust/0.1.1/laravel/schedule/index.html

```rust
#[derive(Event)]
struct OrderPlaced {
    id: u64,
}

async fn send_receipt(event: Event<OrderPlaced>) {
    assert_eq!(event.id, 42);
}
```
https://docs.rs/laravel-rust/0.1.1/laravel/event/index.html

```no_run
use laravel::event::Event;

#[derive(Event)]
#[event(broadcast(private = "orders.{order_id}"))]
pub struct OrderShipped {
    pub order_id: i64,
    pub tracking_number: String,
}
```
https://docs.rs/laravel-rust/0.1.1/laravel/broadcast/index.html

```rust
let (profile, orders) = task::try_join!(profile(user_id), orders(user_id))?;
```
https://docs.rs/laravel-rust/0.1.1/laravel/task/index.html

```rust
Process::new(["bash", "import.sh"])
    .timeout(2.minutes())
    .env("IMPORT_PATH", "storage/imports")
    .run()
    .await?
    .ensure_successful()?;
```
https://docs.rs/laravel-rust/0.1.1/laravel/process/index.html

## Configuration

- `config.queue` names connections; drivers: `database`, `redis`, `sqs`, `cloud`, `sync`, `discard`, or app/package-registered (`Drivers::extend`).
- Features: `redis` → redis queue driver; `sqs` → `sqs` + `cloud` queue drivers; `reverb` → `reverb:start` command.
- Restarts, pauses, and `schedule:interrupt` travel through the default cache store (`memory` warns, `discard` fails).
- Broadcast credentials come from the worker's configuration; no env var names documented on these pages.
