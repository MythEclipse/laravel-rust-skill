> Verified against the laravel-rust 0.7.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-29 — re-verify before relying on signatures if the project pins a different 0.7.x.

# Console commands, scheduling, strings, time, and lottery

Official guides: `console`, `scheduling`, `strings`, `time`, `lottery`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Parsing `std::env::args` yourself. ✅ `#[command("posts:publish")]` on an async fn — clap derives the flags from the signature.
- ❌ Documenting flags in a README only. ✅ Doc comments become the description and per-argument help, shown by `--help` and `list`.
- ❌ Mixing status messages into stdout. ✅ `console.info/warn/error/step/success` go to stderr; `line`/`table` go to stdout, so piped output stays clean.
- ❌ Machine-parsing human output. ✅ `--json`; an empty listing writes `[]` to stdout, otherwise the message goes to stderr.
- ❌ `schedule:run` from more than one server. ✅ `.on_one_runner()` on the task.
- ❌ Expecting missed minutes to be backfilled. ✅ The scheduler does not backfill after downtime.
- ❌ `without_overlapping` on the default `memory` cache. ✅ A shared store (`database`/`redis`) — each `schedule:run` is its own process.
- ❌ `without_overlapping`/`on_one_runner` on an unnamed callback. ✅ `.name("..")` — the scheduler needs a stable lock key.
- ❌ Scheduling a long job as a closure. ✅ `schedule.job(..)` so a queue worker runs it and a deploy can't kill it.
- ❌ Scheduling a UTC hour and assuming local time. ✅ UTC everywhere; combine candidate hours with a `when` predicate that checks `in_tz`.
- ❌ A `jiff` dependency. ✅ `laravel::time` re-exports Jiff's types, traits, and modules.
- ❌ Bare integers for durations. ✅ Spans (`10.minutes()`); `ExactDuration` is what config and framework APIs store.
- ❌ `ZonedDateTime::now()` or `SystemTime::now()`. ✅ `laravel::now()`, so tests can move the clock.
- ❌ Formatting a stored `Timestamp` for a user. ✅ `in_tz` first — a `Timestamp` formats in UTC.
- ❌ Flaky tests around lottery draws. ✅ `Lottery::always_win`, `always_lose`, `fix`.
- ❌ Hand-rolled case conversion. ✅ `Str` methods on every `&str`/`String` — in the prelude.

## Commands

```rust
use laravel::console::{Console, command};
use laravel::model::update;

use crate::models::Post;

/// Publish a draft post.
#[command("posts:publish")]
pub async fn publish_post(
    /// The ID of the post to publish.
    id: i64,
    /// Publish the post again if it's already published.
    #[arg(long)]
    force: bool,
    console: &mut Console,
) -> laravel::Result<()> {
    let mut post = Post::find_or_fail(id).await?;

    if post.published_at.is_some() && !force {
        console.info(format!("Post `{id}` is already published."));

        return Ok(());
    }

    update!(post { published_at: laravel::now() }).await?;

    console.success(format!("Post `{id}` published."));

    Ok(())
}
```

```shell
laravel posts:publish 42 --force
laravel posts:publish --help
```

Run the binary with no command and it starts the HTTP server; pass a command name and it runs that
instead. In production use the built binary (`./app migrate --force`). Every command boots the
application inside an application context, so `config`, `resolve`, URL helpers, and log channels work —
but there is no incoming request, so session and request helpers are unavailable.

### Arguments and options

A plain parameter is a positional argument. `#[arg(..)]` accepts any clap argument attribute —
`long`, `short`, `default_value_t`, `required`, `value_name`, `value_enum`. Snake-case parameters
become kebab-case flags.

```rust
/// Publish draft posts.
#[command("posts:publish")]
pub async fn publish_posts(
    /// The IDs of the posts to publish.
    #[arg(required = true)]
    ids: Vec<i64>,
    /// Publish posts that are already published again.
    #[arg(short, long)]
    force: bool,
    /// Publish only the posts with at least this many votes.
    #[arg(long, value_name = "VOTES", default_value_t = 0)]
    min_votes: i64,
    console: &mut Console,
) -> laravel::Result<()> {
    // ...
    Ok(())
}
```

```shell
laravel posts:publish 3 7 12 -f --min-votes=10
```

| Type | Command-line behavior |
|---|---|
| `i64`, `String`, `PathBuf`, other parsed types | Required value |
| `Option<T>` | Optional value |
| `bool` with `#[arg(long)]` | Boolean switch (`--force`) |
| `Vec<T>` | Repeated value (`--tag rust --tag laravel`) |
| Enum deriving `clap::ValueEnum` with `#[arg(value_enum)]` | One variant, listed in `--help` |
| Struct deriving `clap::Args` with `#[command(flatten)]` | Shared group of options |

Command-level attributes follow the name — `#[command("posts:publish", visible_alias = "publish")]`.
Import `clap` from `laravel::console` rather than adding a separate dependency.

Injected parameters (`&mut Console`, `Inject<T>`, `Section<T>`, `&Application`) are excluded from
parsing and may appear in any order.

### Exit status

| Return | Status |
|---|---|
| `()` / `Ok(())` | 0 |
| `u8` / `laravel::Result<u8>` | That status |
| `Err` or panic | 1 — message and causes printed to stderr joined with `: `, then reported |
| Invalid arguments | 2 |
| `PromptError::Cancelled` | 130 |
| Nothing reads the output (`route:list \| head`) | 141 (SIGPIPE) |

Returning `u8` is how a command reports a soft failure without an error; the built-in `stdout`/`stderr`
log channels skip an error the console already printed, so nothing double-prints.

### Command structs

Derive `clap::Parser` for the input and put `#[laravel::console::command]` on the `impl` block holding
`handle`, which accepts the same injected parameters as a function:

```rust
#[derive(clap::Parser)]
#[command(name = "posts:publish")]
pub struct PublishPost {
    /// The ID of the post to publish.
    id: i64,
}

#[laravel::console::command]
impl PublishPost {
    async fn handle(self, console: &mut Console) -> laravel::Result<()> {
        // ...
        Ok(())
    }
}
```

Command **functions** are discovered automatically anywhere in the `app` crate whose module is
declared with `mod`. Command **structs** register explicitly:

```rust
Application::configure()
    .with_commands(|commands, _config| {
        commands.add::<PublishPost>();
    })
```

Registering a name that already exists replaces it, so an app can override a package command.

### Isolatable commands (0.4.0)

Add `isolatable` to `#[command("posts:publish", isolatable)]` (or on a command struct's `impl`
block) to opt in to a lock: the command gains an `--isolated` option, and `--isolated` acquires
an atomic lock on the default cache store. If another instance holds it, Laravel prints
`The [posts:publish] command is already running.` and skips the handler. Without the flag it
runs normally. Use `isolated` instead to always take the lock. Use a shared cache store
(`database`/`redis`) to coordinate across processes — `memory` only covers one process. The
lock is released when the command finishes; if the process is killed it expires after one hour.

- Exit code when skipped is `0` by default; pass `--isolated=12` (0–255) to change it.
- Command structs can scope the lock with `fn isolatable_id(&self) -> impl Display` (e.g. a team
  id) and change the fallback expiry with `fn isolated_for(&self) -> Span` (named
  `isolation_lock_expires_at` before 0.6.0 — the old name is ignored, leaving the one-hour default).
  On a command function, pass the duration in the attribute instead:
  `#[command("feeds:sync", isolated, isolated_for = 10.minutes())]`.

### Output streams

| Call | Stream |
|---|---|
| `console.info/warn/error/step/success(..)` | stderr, with colored markers |
| `console.note(title, body)` | stderr, as a titled block |
| `console.line(..)`, `console.new_line()` | stdout |
| `console.table(["Name", "Email"], rows)` | stdout, wrapped to terminal width |

`table` takes a header array and rows of matching length.

### Styled text

`markup` accepts `fg`, `bg`, and `options` tags separated by semicolons, closed with `</>`. Colors are
ANSI names (`red`), Tailwind CSS colors (`emerald-400`), or hex (`#ff8800`):

```rust
use laravel::console::escape_markup;

console.markup("<fg=black;bg=cyan> Notice </> <fg=emerald-400;options=bold>Ready</>");

console.markup(format!("<fg=sky-400>Hello, {}.</>", escape_markup(&name)));
```

Always wrap user-supplied text in `escape_markup`, or its `<` characters are parsed as tags.

### Quiet and verbose

Every command supports `--quiet` (`-q`) and `--verbose` (`-v`), repeatable to `-vvv`:

| Flag | Output shown |
|---|---|
| `-q`, `--quiet` | `console.error` and command failures only |
| None | Standard messages, output, and progress |
| `-v` | Adds `verbose` lines |
| `-vv` | Adds `very_verbose` lines |
| `-vvv` | Adds `debug` lines |

Guard expensive diagnostics with `console.is_verbose()`, or `is_very_verbose`, `is_debug`, `is_quiet`.

### Prompting for input

`ask` for text, `password` for hidden input, `confirm` for yes/no:

```rust
let name = console.ask("What is the user's name?").required(true).await?;
let password = console.password("Choose a password").required(true).await?;

if !console.confirm("Create the user?").default(true).await? {
    return Ok(());
}
```

`ask` and `password` return `String`, `confirm` returns `bool`. `default` is accepted by pressing Enter.
Ctrl+C during a prompt yields `PromptError::Cancelled`; propagating it with `?` exits with status `130`
without reporting an error.

For destructive commands that pause in production, call `console.confirm_to_proceed(force)` with
the command's `--force` flag: when `APP_ENV` is `production` and `force` is false it warns and
asks for confirmation (default no), printing `"Command cancelled."` and returning `false` on
decline:

```rust
if !console.confirm_to_proceed(force).await? {
    return Ok(1);
}
```

`.required(true)` rejects empty answers. For other rules, attach a synchronous `validate` closure that
returns an error message; in an interactive terminal it re-prompts until valid. Load any data the
closure needs before showing the prompt. `placeholder` renders dimmed hint text without setting a
default:

```rust
let email = console
    .ask("What is their email address?")
    .placeholder("you@example.com")
    .required(true)
    .validate(|email: &String| {
        if email.contains('@') { Ok(()) } else { Err("Enter an email address.") }
    })
    .await?;
```

### Menus

`choice` is single-select, `multiselect` toggles with the space bar; with string options they return
`String` and `Vec<String>`. Defaults match an option's value, not its index. `.searchable()` filters by
typing, and `.required(true)` on `multiselect` demands at least one selection.

`Choice::new(value, label)` decouples the label from the returned value, keeps the value's Rust type,
and adds a `.hint(..)`. Defaults, validators, and scripted test answers all operate on the underlying
values, not the labels.

### Searching (0.4.0)

For large tables, don't load options into a `searchable` menu — use `console.search(title, closure)`
which queries as the user types. The closure receives the current query (starting with `""`) and
returns `Choice` items:

```rust
use laravel::console::Choice;

let user_id = console
    .search("Which user?", |query: String| async move {
        let users = User::query()
            .filter(User::name.contains(&query))
            .limit(10)
            .get()
            .await?;

        Ok(users.into_iter().map(|user| Choice::new(user.id, user.name)))
    })
    .placeholder("Search by name")
    .await?;
```

Chain `.validate(..)` to check the chosen value. A closure error surfaces as `PromptError::Search`.
Search prompts have no default, so they fail with `PromptError::NonInteractive` when unattended —
accept the value as a command argument and only prompt when it's omitted. Tests script them with
`.expects_search("Which user?", "tay", 1)`.

### Autocomplete and multiline

`ask` suggests completions from a static list or a closure receiving the current input:

```rust
let language = console.ask("Which language?").autocomplete(["Rust", "Go", "TypeScript"]).await?;

let email = console
    .ask("Which user?")
    .autocomplete(move |input: &str| {
        emails.iter().filter(|email| email.starts_with(input)).cloned().collect()
    })
    .await?;
```

Suggestions don't restrict input, so add `.validate(..)` when the answer must match. Keep the closure
fast — it runs on every keystroke. `.multiline()` inserts a newline on Enter, previews with Escape, and
submits with Enter.

### Running unattended

`--no-interaction` (`-n`) answers every prompt with its default; Laravel also enters non-interactive
mode when stdin isn't a terminal. Every prompt that runs in non-interactive mode, confirmations
included, must define `.default(..)` or the command fails with `PromptError::NonInteractive`
(`search` prompts cannot have one — guard them behind a command-line argument). `--quiet` doesn't disable prompts, so pass both
for fully unattended runs:

```shell
laravel user:create --quiet --no-interaction
```

### Progress

Use a bar when the total is known, a spinner when it isn't:

```rust
let mut progress = console.progress(drafts.len() as u64, "Deleting drafts...")?;

for draft in drafts {
    draft.delete().await?;
    progress.advance(1);
}

progress.finish("Drafts deleted.")?;
```

`message` updates the label and `hint` adds dimmed text underneath. End with `finish`, `cancel`, or
`fail` — these only update the display; the exit status comes from the command's return. A progress
display holds a mutable borrow of `Console` until finished, so finish prompts first.

`progress_each` iterates a known-length collection (`Vec`, array, range), runs an async closure per
item, advances automatically, and returns the outputs in order; the first error stops it immediately.
`spin(label, async || ..)` shows a spinner while a closure runs and returns its output, marking itself
failed if the closure errors. `progress_group` renders several bars and spinners under one heading.

### Signals

By default a command dies immediately on Ctrl+C or `SIGTERM`. To finish the current unit of work, trap
and check a checkpoint:

```rust
let shutdown = console.trap_shutdown()?;

let mut pages = Post::query().filter(Post::published_at.is_null()).chunk_by_id(100);

while let Some(drafts) = pages.try_next().await? {
    for draft in drafts {
        draft.delete().await?;
    }

    if shutdown.is_requested() {
        console.info("Stopped. Run the command again to delete the rest.");

        return Ok(130);
    }
}
```

`trap_shutdown` traps `Signal::Interrupt` everywhere and `Signal::Terminate` on Unix. Trapping neither
exits the command nor changes its status — return `Ok(130)` yourself to follow the shell convention.
The returned `Shutdown` is `Clone` and offers `wait`, so you can race work against it with `task::select!`.
For other signals, `console.trap(Signal::Hangup, move |_| ..)` registers a brief callback that runs on
the command's task; do cleanup in the main loop. On Unix you may trap `Terminate`, `Hangup`, `Quit`,
`User1`, and `User2` as well.

### Long-running commands

`serve`, `queue:work`, and custom pollers run until stopped, and by default each is wrapped in a
`command` span for its whole lifetime — on a command that never exits that span never closes. Add
`long_running` so it runs without an enclosing span:

```rust
#[command("feeds:watch", long_running)]
pub async fn watch_feeds() -> laravel::Result<()> {
    loop {
        feeds::refresh().await?;
        task::sleep(5.minutes()).await;
    }
}
```

For a struct, write `#[laravel::console::command(long_running)]` on the `impl` block. Add `with_ticks`
when the command keeps in-memory state needing periodic upkeep; inside those ticks the process host is
`Host::Command("feeds:watch")`, and a tick marked `run_on_shutdown` runs once more when the command exits.

### Background work

Commands and scheduled callbacks can start background work with `task::background` or
`event::dispatch_background`. Laravel waits for in-flight work before exiting — up to
`SERVER_SHUTDOWN_TIMEOUT` (20 seconds by default), cut short by Ctrl+C or `SIGTERM`. Background task
failures go to the error handler without changing the command's exit status.

### Testing commands

`app.command` takes the string after `laravel` and splits it with shell-style quoting without invoking
a shell; `app.command_args(["posts:publish", "42", "--force"])` passes exact argument strings:

```rust
app.command(&format!("posts:publish {}", post.id))
    .await
    .assert_successful()
    .assert_error_output_contains("published.");
```

`line`/`table` output is asserted with `assert_output_contains`; status messages, notes, and progress
with `assert_error_output_contains`. Also `assert_output_missing`, `assert_error_output_missing`,
`assert_no_output`, `assert_exit_code`, and `assert_failed`.

Script every prompt in the order asked, before awaiting:

```rust
app.command("user:create")
    .expects_question("What is the user's name?", "Taylor")
    .expects_question("What is their email address?", "taylor@laravel.com")
    .expects_password("Choose a password", "secret-password")
    .expects_confirmation("Create the user?", true)
    .await
    .assert_successful();
```

`expects_choice` and `expects_multiselect` cover menus, taking the underlying choice values;
`expects_search("Which user?", "tay", 1)` scripts a search prompt (Laravel runs the closure with
that query and fails if the selected value isn't among the results). Once you
script any answer you must script every prompt: the test fails on an unused expectation, an unexpected
prompt, or an answer rejected by validation. Without scripted answers each prompt uses its default.
`sends_signal(Signal::Interrupt)` simulates a signal. Tests don't wait for background work, and
commands run their real side effects — `key:generate` without `--show` rewrites `.env`, and `serve`
can't run in a test.

## Scheduling

```rust
use laravel::db;
use laravel::schedule::{self, Schedule};

#[schedule::tasks]
fn schedule(schedule: &mut Schedule) {
    schedule.call(prune_recent_users).daily();
}

async fn prune_recent_users() -> laravel::Result<()> {
    db::table("recent_users").delete().await?;

    Ok(())
}
```

`#[schedule::tasks]` in `src/console/mod.rs` is discovered automatically. Callbacks may be async
fns or closures returning `()` or `laravel::Result<()>`, and may take `Inject<T>` and `Section<T>`
— resolved fresh on each run in a new application context. The definition itself may take
`&Config` as a second parameter when the schedule depends on configuration.

### Commands, programs, and jobs

```rust
schedule.command("emails:send Taylor --force").daily_at("08:00");

schedule.command("backup:run --disk").args([&config.filesystems.default]).daily();

schedule.exec("node").args(["scripts/report.js"]).hourly();

schedule.shell("node scripts/report.js | gzip > storage/report.gz").daily();
```

`command` splits with shell-style quoting **without** invoking a shell, so `$HOME` and `*` pass
literally; use `args([..])` for runtime values so spaces, quotes, and `$` need no escaping. `exec` runs
external executables. `shell` is the only form that interprets pipes and redirects — never pass it user
input. All scheduled processes run with the application's base path as their working directory.

A callback runs inside the `schedule:run` process, so a deploy or crash can interrupt it. For anything
taking more than a few seconds, schedule a queued job with `job`; `on_connection` and `on_queue`
override its defaults:

```rust
schedule
    .job(SendWeeklyDigest)
    .on_connection("redis")
    .on_queue("emails")
    .weekly_on(Weekday::Monday, "08:00");
```

### Frequencies

Tasks run every minute by default, and all frequencies evaluate in **UTC**.

| Method | Schedule |
|---|---|
| `cron("*/5 8-17 * * MON-FRI")` | Custom five-field expression |
| `every_second()`, `every_five_seconds()`, `every_thirty_seconds()`, and others | Sub-minute |
| `every_minute()` | Every minute |
| `every_two_minutes()`, `every_five_minutes()`, `every_fifteen_minutes()`, and others | Every few minutes |
| `hourly()`, `hourly_at(17)` | Minute zero, or the given minute |
| `every_two_hours()`, `every_six_hours()`, and others | Every few hours from midnight |
| `daily()`, `daily_at("13:00")` | Midnight, or the given time |
| `twice_daily(1, 13)`, `twice_daily_at(1, 13, 15)` | Two hours a day, minute zero or the given minute |
| `weekly()`, `weekly_on(Weekday::Monday, "08:00")` | Sunday midnight, or the given weekday and time |
| `monthly()`, `monthly_on(4, "15:00")` | First day midnight, or the given day and time |
| `days_of_month([1, 10, 20])` | Given days, at midnight |
| `twice_monthly(1, 16, "13:00")` | Two days, at the given time |
| `last_day_of_month("15:00")` | Last day, at the given time |
| `quarterly()`, `quarterly_on(4, "14:00")` | Jan/Apr/Jul/Oct first day midnight, or the given day and time |
| `yearly()`, `yearly_on(6, 1, "17:00")` | January 1st midnight, or the given month, day, and time |

Narrow to days with `weekdays`, `weekends`, `mondays` … `sundays`, `days([Weekday::Sunday, Weekday::Wednesday])`,
and set a time with `at("13:00")`:

```rust
schedule.command("reports:generate").weekly().mondays().at("13:00");
```

### Constraints

`between("08:00", "17:00")` and `unless_between(..)` take inclusive endpoints and may span midnight
(`23:00` to `04:00`). `environments([..])` matches `APP_ENV`. `when(|| ..)` runs the task only when the
predicate is true and `skip(|| ..)` suppresses it when true; predicates return `bool` or
`laravel::Result<bool>` and may take `Inject<T>`/`Section<T>`. Multiple `when` predicates must all pass.

### Timezones

Every time is UTC, so a task that must follow a local zone across daylight saving needs both candidate
UTC hours plus a predicate that checks the local hour:

```rust
schedule
    .command("reports:send")
    .twice_daily(13, 14)
    .when(async || -> laravel::Result<bool> {
        Ok(laravel::now().in_tz("America/Chicago")?.hour() == 8)
    });
```

### Preventing overlap

By default a task runs even if its previous instance is still going. `without_overlapping` skips the run
while an earlier one holds a cache lock:

```rust
schedule.command("emails:send").every_minute().without_overlapping();
```

Each `schedule:run` is a separate process, so the store must be shared — `database` or `redis`, not the
process-local `memory` default. `schedule.use_cache("database")` selects a shared store for all tasks;
the `database` store needs its lock table. Locks expire after 24 hours so a crash can't block a task
forever; `without_overlapping_for(10.minutes())` sets a shorter one. Callbacks using
`without_overlapping` must call `.name(..)` so the lock key is stable. `schedule:clear-cache` clears all
overlap locks — crash recovery only, since it also releases locks held by running tasks.

### One runner

```rust
schedule.command("reports:generate").fridays().at("17:00").on_one_runner();
```

The first server to reach the task takes a cache lock for that minute and the rest skip it, so all
servers must share the store. It deduplicates within one minute only, so pair it with
`without_overlapping` for tasks that may run longer. Servers identify a task by name, schedule, and
command, so callbacks using `on_one_runner` need an explicit `name` — Rust function type names vary
across builds. Registering the same callback several times with different arguments needs a unique name
each:

```rust
for account in [42, 84] {
    schedule
        .call(move || async move { tracing::info!(account, "Checking account") })
        .name(format!("check-account-{account}"))
        .hourly()
        .on_one_runner();
}
```

### Order and sub-minute tasks

Due tasks start in definition order and run concurrently, so they may finish in any order. Marking a
task `blocking` makes the next one wait for it while earlier ones still run concurrently:

```rust
schedule.command("reports:generate").hourly();
schedule.command("accounts:reconcile").hourly().blocking();
schedule.command("statements:send").hourly();
```

`every_second()` and friends work because `schedule:run` stays active for the rest of the minute and
repeats the task on schedule. Minute-level constraints still apply, so `every_ten_seconds().weekdays()`
runs only on weekdays. A tick is skipped if the previous iteration is still running. Keep sub-minute
tasks light by dispatching jobs, and add `on_one_runner` across servers.

A `schedule:run` that started before a deploy keeps repeating the old build until the minute ends. Run
`./your-app schedule:interrupt` after the new build is in place: every in-progress run notices within a
second, starts no more repeats, waits for running tasks, and exits. The signal travels through the same
cache store, so that store must be shared.

### Running and listing

```cron
* * * * * cd /path/to/your-app && ./your-app schedule:run >> /dev/null 2>&1
```

Due tasks run concurrently and `schedule:run` waits for all of them; a failing task is reported to the
error handler and the rest still run. Locally use `laravel schedule:work`, which invokes `schedule:run`
at the start of every minute. `schedule:list` shows each task with its cron expression and next run in
UTC (`-v` for full commands, `--json` for machines).

### Task output

The scheduler discards console output from scheduled commands and external processes. Capture it with
`send_output_to` (overwrite) or `append_output_to` (append) — create the target directory first:

```rust
schedule.command("emails:send").daily().send_output_to("storage/logs/emails.log");
schedule.command("emails:send").daily().append_output_to("storage/logs/emails.log");
```

Log messages and reported errors still reach your log channels without either. Closures have no process
output to capture, so log from inside them.

### Hooks

`before`, `after`, `on_success`, and `on_failure`. A task fails if it returns an error, panics, or exits
nonzero; a failing `before` hook prevents the task from running. Post-run hooks receive an
`Event<TaskResult>` with `error`, `exit_code`, `duration`, and `output`:

```rust
schedule
    .command("emails:send")
    .daily()
    .before(async || tracing::info!("Sending emails"))
    .on_success(async |result: Event<TaskResult>| {
        tracing::info!(duration = %result.duration, "Sent emails");
    })
    .on_failure(async |result: Event<TaskResult>| {
        tracing::error!(error = ?result.error, "Couldn't send emails");
    });
```

When output was captured, `result.output` is a `TaskOutput` with `text()` and `bytes()` to read it into
memory, `stream()` to stream chunks to file storage without buffering, and `path()` to hand the path to
an email attachment. `result.succeeded()` inside an `after` hook reports a clean finish. Hooks may take
`Inject<T>` and `Section<T>`.

### Events

`laravel::schedule::events` dispatches lifecycle events; listening for `ScheduledTaskFailed`
centralizes alerting.

| Event | Dispatched when |
|---|---|
| `ScheduledTaskStarting` | A task starts |
| `ScheduledTaskFinished` | A task and its hooks finish, regardless of outcome |
| `ScheduledTaskSkipped` | A due task is skipped by a `when`/`skip` predicate, another runner, or an overlap lock |
| `ScheduledTaskFailed` | A task, predicate, lock, or hook fails |

```rust
#[listener]
pub async fn log_failed_task(event: Event<ScheduledTaskFailed>) {
    tracing::error!(
        task = %event.result.task.name,
        error = ?event.result.error,
        "Scheduled task failed",
    );
}
```

### Packages and testing

A package registers tasks in its service provider's `register` with
`app.schedule().command("reports:generate").daily_at("06:00")`, alongside
`app.commands().add::<GenerateReport>()`.

The scheduler only decides *when* to run, so tests exercise the task itself. An inline closure in
`schedule` can't be called from a test — move the work into a `pub async fn` in `src/console/mod.rs`,
declare `pub mod console;` in `src/lib.rs`, and call it directly inside `#[laravel::test]`. For a
scheduled command use `app.command("emails:send Taylor --force").await.assert_successful()`; for a
scheduled job use `app.job(SendWeeklyDigest).await.assert_succeeded()`. Travel to the relevant date when
the work depends on it, and use `schedule:list` to check when each task next runs.

## Strings

```rust
use laravel::prelude::*;

let slug = "My First Post".slug();                                    // my-first-post
let label = "first_name".headline();                                  // First Name
let table = "BlogPost".snake().plural();                              // blog_posts
let preview = "Thanks for the detailed write-up on queues".limit(20); // Thanks for the detai...
```

In a file without the prelude, `use laravel::str::Str`. All lengths, positions, and widths count Unicode
characters, not bytes, so `"这是一段中文".take(2)` is `"这是"`. Methods that slice return a borrowed
`&str`; methods that transform return a new `String`.

| Case | Result |
|---|---|
| `"LaravelRustFramework".snake()` | `laravel_rust_framework` |
| `"LaravelRustFramework".kebab()` | `laravel-rust-framework` |
| `"laravel_rust_framework".studly()` | `LaravelRustFramework` |
| `"laravel_rust_framework".camel()` | `laravelRustFramework` |
| `"a nice title uses the correct case".title()` | `A Nice Title Uses The Correct Case` |
| `"EmailNotificationSent".headline()` | `Email Notification Sent` |
| `"taylor otwell".upper_first()` | `Taylor otwell` |
| `"Taylor".lower_first()` | `taylor` |
| `"laravelRust".split_upper()` | `["laravel", "Rust"]` |
| `"Hello World!".slug()` | `hello-world` |
| `"Hello World!".slug_with("_")` | `hello_world` |
| `"Ünïcödé".ascii()` | `Unicode` |

`"Café".slug()` keeps the accent (`café`) — call `ascii` first to drop it.

| Plurals | Result |
|---|---|
| `"photo".plural()` | `photos` |
| `"category".plural()` | `categories` |
| `"child".plural()` | `children` |
| `"BlogPost".plural()` | `BlogPosts` |
| `"blog_posts".singular()` | `blog_post` |
| `"people".singular()` | `person` |

Both use English rules; in `BlogPost` only the last word changes and keeps its case. Since 0.6.0
they follow Laravel's newer inflection rules, so a few words differ from earlier versions:
`"feedback".plural()` is `feedback`, `"medium".plural()` is `media`, and `"camera_lens".plural()`
is `camera_lenses` — the same rules drive default model table names and resource route parameters.

| Substrings | Result |
|---|---|
| `"app/Http/Kernel".after("/")` | `Http/Kernel` |
| `"app/Http/Kernel".after_last("/")` | `Kernel` |
| `"app/Http/Kernel".before("/")` | `app` |
| `"app/Http/Kernel".before_last("/")` | `app/Http` |
| `"[a] and [b]".between("[", "]")` | `a] and [b` |
| `"[a] and [b]".between_first("[", "]")` | `a` |
| `"https://laravel.com".chop_start("https://")` | `laravel.com` |
| `"Photograph.rs".chop_end(".rs")` | `Photograph` |
| `"Build something amazing!".take(5)` | `Build` |

When the search string is absent these return the whole string.

| Replacing | Result |
|---|---|
| `"this/string".start("/")` | `/this/string` |
| `"this/string".finish("/")` | `this/string/` |
| `"the fox the dog".replace_last("the", "a")` | `the fox a dog` |
| `"Hello World".replace_start("Hello", "Laravel")` | `Laravel World` |
| `"Hello World".replace_end("World", "Laravel")` | `Hello Laravel` |
| `"Tacos are great!".swap(&[("Tacos", "Burritos"), ("great", "fantastic")])` | `Burritos are fantastic!` |

`start`/`finish` add the prefix or suffix only when absent; `replace_start`/`replace_end` change text
only when the string starts or ends with the search. To replace every match use the standard library's
`replace`, or `replacen(search, replace, 1)` for the first.

| Shortening | Result |
|---|---|
| `"The quick brown fox".limit(9)` | `The quick...` |
| `"The quick brown fox".limit_with(9, " →")` | `The quick →` |
| `"Perfectly balanced, as all things should be.".words(3)` | `Perfectly balanced, as...` |
| `"Perfectly balanced, as all things should be.".words_with(3, " >>>")` | `Perfectly balanced, as >>>` |
| `"This is my name".excerpt("my", 3)` | `Some("...is my na...")` |
| `"The quick brown fox".word_wrap(10)` | `The quick\nbrown fox` |
| `"Hello   world".word_count()` | `2` |

`limit` and `words` add the ending only when they cut, and the ending doesn't count toward the limit.
`excerpt` returns up to `radius` characters on each side, or `None` when the phrase is absent.

| Padding and masking | Result |
|---|---|
| `"42".pad_start(5, '0')` | `00042` |
| `"James".pad_end(10, '-')` | `James-----` |
| `"James".pad_both(10, '_')` | `__James___` |
| `"taylor@example.com".mask('*', 3..)` | `tay***************` |
| `"4242424242424242".mask('*', ..12)` | `************4242` |
| `"  laravel    framework  ".squish()` | `laravel framework` |
| `"/docs//strings///methods".deduplicate('/')` | `/docs/strings/methods` |
| `"(555) 123-4567".digits()` | `5551234567` |

`mask` takes a range of character positions from the start; mask `..12` to show the last four digits of
a card. Padding returns the string unchanged when it is already as wide as the requested width.

`resembles` matches a pattern where `*` matches any characters including none; it is case-sensitive and
must cover the whole string, which suits path patterns:

```rust
"posts/1/edit".resembles("posts/*");   // true
"posts/1/edit".resembles("*/edit");    // true
"posts".resembles("posts/*");          // false
```

For a plain substring, prefix, or suffix use the standard library's `contains`, `starts_with`, and
`ends_with`; for complex patterns use the `regex` crate.

### Random strings and identifiers

```rust
use laravel::str::{self, Ulid, Uuid};

let token: String = str::random(40);         // 40 letters and digits
let password: String = str::password(16);    // letters, digits, and symbols
let id: Uuid = str::uuid();                  // a version 4 UUID
let ordered: Uuid = str::uuid7();            // a version 7 UUID, which sorts by time
let ulid: Ulid = str::ulid();                // a ULID, such as 01K7XRWX0E4CMFRGZ8F5T0XFJN
```

These draw from the OS's cryptographically secure generator. `uuid7` and `ulid` embed a creation
timestamp, so they sort chronologically and append cleanly to B-tree indexes — a better primary key
than a random `uuid`. `random` and `password` return `String`; `uuid`, `uuid7`, and `ulid` return typed
`Uuid` and `Ulid` values (call `.to_string()` for a string). Both work directly in models, queries, and
route parameters, and a model with a `Uuid`/`Ulid` primary key generates one on creation — call `uuid7`
or `ulid` directly only for identifiers outside a model key.

## Time

`laravel::time` re-exports Jiff.

| Type | Use |
|---|---|
| `ZonedDateTime` | A moment with a timezone, for formatting and calendar math (`laravel::now()` returns one) |
| `Timestamp` | A timezone-independent instant, for storage and comparison |
| `civil::Date` | A calendar date without a time, like a birthday |

The `Dates` trait adds `is_past`, `is_future`, `is_today`, `plus`, `minus`, `diff_in_days`, `format`,
`start_of_day`, `end_of_day` to all three, and is in the prelude.

```rust
let now = laravel::now();

now.year();     // 2026
now.date();     // 2026-10-05
now.weekday();  // Monday
```

Always read the clock with `laravel::now()`, never Jiff's `ZonedDateTime::now()` or `SystemTime::now()`,
so tests can move it. `laravel::time::today()` gives today's `civil::Date` in UTC.

### Timezones

There is no application-wide timezone: the clock, test time travel, and scheduled tasks all use UTC.
Calculate and store in UTC, and convert with `in_tz` only to show a user their local time:

```rust
let chicago = laravel::now().in_tz("America/Chicago")?;
```

Jiff bundles the IANA database, so zone names work on a server without one installed.

### Formatting

```rust
use laravel::time::Dates;

now.format("%B %-d, %Y");     // October 5, 2026
now.format("%b %-d, %H:%M");  // Oct 5, 14:30
now.format("%A, %-I:%M %p");  // Monday, 2:30 PM
now.format("%Y-%m-%d");       // 2026-10-05
```

`format` panics on an invalid directive, so cover the formats you write with a test. A `Timestamp`
formats in UTC — convert with `in_tz` first.

### Arithmetic

`plus` and `minus` return a new date and leave the original untouched; `ToSpan` (also in the prelude)
builds spans from integers:

```rust
now.plus(1.week());
now.minus(3.days());
now.plus(2.hours().minutes(30));
now.plus(1.month());   // A month after January 31 is February 28
```

Days, weeks, and months follow the date's timezone, so adding a day across a daylight saving change
preserves the time of day. For spans from user input use Jiff's `checked_add`/`checked_sub`, which error
rather than panic outside the years -9999 to 9999.

Period boundaries are Jiff methods returning a `Result`:

```rust
use laravel::time::Unit;

now.start_of_day()?;
now.end_of_day()?;
now.first_of_month()?;
now.last_of_month()?;
now.round(Unit::Minute)?;
```

### Comparing

`is_past` and `is_future` compare with `laravel::now()`:

```rust
if user.created_at.plus(30.days()).is_past() {
    return Ok(Redirect::to("/billing").into_response());
}
```

The other checks are `is_today`, `is_tomorrow`, `is_yesterday`, `is_weekend`, and `is_weekday`. They
use a `ZonedDateTime`'s own timezone and UTC for a `Timestamp` — just after midnight UTC it is still
yesterday in Chicago, so convert first:

```rust
user.created_at.in_tz("America/Chicago")?.is_today();
```

Compare two dates with `<` and `==`, or with `is_same_day` and `is_between` (inclusive of both
endpoints):

```rust
if invoice.paid_at < invoice.due_at { /* ... */ }

if event.starts_at.is_same_day(&event.ends_at) { /* single-day event */ }

if laravel::now().is_between(&starts_at, &ends_at) { /* promotion active */ }
```

### Time between dates

`diff_in_days` counts whole days and is negative when the other date is earlier; `diff_in_hours`,
`diff_in_minutes`, and `diff_in_seconds` count the other units:

```rust
let days_left = laravel::now().timestamp().diff_in_days(&trial_ends_at);
```

For a span across several units use Jiff's `until` and `since`, passing a `(Unit, &date)` tuple to set
the largest unit:

```rust
let elapsed = finished_at.since(&started_at)?;
elapsed.get_hours();    // 2
elapsed.get_minutes();  // 30

let remaining = laravel::now().until((Unit::Day, &deadline))?;
remaining.get_days();   // 4
remaining.get_hours();  // 6
```

`for_humans` renders a relative string, and `compact_for_humans` abbreviates the unit while keeping
`ago`/`in`:

```rust
user.created_at.for_humans();                 // 3 minutes ago
user.created_at.plus(30.days()).for_humans(); // in 4 weeks
laravel::time::today().for_humans();          // today

user.created_at.compact_for_humans();         // 3m ago
```

### Durations

Any API taking a duration takes a span (`10.minutes()`), and some accept an explicit target date such as
`laravel::now().end_of_day()?`. `ExactDuration` is what config and framework APIs store — compare it
against a span (`lifetime > 1.hour()`) and it dereferences to `std::time::Duration`. Assign one with
`.into()`:

```rust
config.session.lifetime = 2.hours().into();
```

### Parsing and storing

```rust
use laravel::time::{Timestamp, ZonedDateTime, civil};

let timestamp: Timestamp = "2026-10-05T19:30:00Z".parse()?;
let zoned: ZonedDateTime = "2026-10-05T14:30:00-05:00[America/Chicago]".parse()?;
let date: civil::Date = "2026-10-05".parse()?;

let meeting = civil::date(2026, 10, 5).at(14, 30, 0, 0).in_tz("America/Chicago")?;
```

Request input deserializes directly into these types; a `civil::Date` field validates calendar dates and
a `Timestamp` field validates timestamps with a UTC offset. For a custom format, validate a `String` with
`date_format` and parse it with `civil::Date::strptime("%d/%m/%Y", &input)?`.

Store instants as `Timestamp` and convert to `ZonedDateTime` only for display. `Timestamp` maps to the
columns from `timestamps()` and `soft_deletes()`, `civil::Date` to `date` columns. Timestamps store with
microsecond precision (6 fractional digits) by default and are truncated to it before writing;
`DB_TIME_PRECISION` changes that. A `Timestamp` serializes as RFC 3339 text
(`"2026-10-05T19:30:00Z"`), so it round-trips through JSON and Inertia props.

### Testing time

Move the clock with `app.travel(..)` instead of waiting:

```rust
app.travel(31.days());

app.get("/dashboard").acting_as(&user).await.assert_redirect_to("/billing");
```

## Lottery

```rust
use laravel::lottery::Lottery;

if Lottery::odds(1, 100).draw() {
    // one draw in a hundred
}
```

`Lottery::odds(wins, out_of)` defines the odds and `draw()` returns `true` when the draw wins. Draw
anywhere — a handler or middleware:

```rust
pub async fn show(user: User) -> Page {
    let survey = Lottery::odds(1, 20).draw();

    inertia::render("Dashboard", props! { user, survey })
}
```

Every `draw` is a new draw, so the same user sees the survey on some visits and not others. For one
result per user that sticks, draw inside a [feature flag](feature-flags.md) instead — Laravel stores the
outcome. Laravel itself uses a lottery to prune expired sessions on 2 of every 100 requests.

Tests pin every draw in the test's application, including session cleanup and feature-flag draws:

```rust
Lottery::always_win();                  // every draw wins, whatever its odds
Lottery::always_lose();                 // every draw loses
Lottery::fix([true, false]);            // next wins, then loses, then random again
Lottery::determine_results_normally();  // draws are random again
```

```rust
Lottery::always_win();

app.get("/dashboard")
    .acting_as(&user)
    .await
    .assert_inertia()
    .equals("survey", true);
```

Each test runs with an isolated application, so `always_win` in one test never affects parallel tests.
`Lottery::fix` supplies results in the order draws occur across the application — but session middleware
draws for cleanup before your handler and `ShareFeatures` may draw too, so pin a handler's draw with
`always_win`/`always_lose`, or use `feature::fake` for a specific flag.

Guides: <https://laravel.com/rust/docs/console> ·
<https://laravel.com/rust/docs/scheduling> ·
<https://laravel.com/rust/docs/strings> ·
<https://laravel.com/rust/docs/time> ·
<https://laravel.com/rust/docs/lottery>
