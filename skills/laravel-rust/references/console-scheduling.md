> Verified against the laravel-rust 0.3.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-14 — re-verify before relying on signatures if the project pins a different 0.3.x.

# Console commands, scheduling, strings, time, and lottery

Official guides: `console`, `scheduling`, `strings`, `time`, `lottery`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Parsing `std::env::args` yourself. ✅ `#[command("posts:publish")]` on an async fn — clap derives the flags from the signature.
- ❌ Documenting flags in a README only. ✅ Doc comments become the description and per-argument help, shown by `--help` and `list`.
- ❌ Mixing status messages into stdout. ✅ `console.info/warn/error/step/success` go to stderr; `line`/`table` go to stdout, so piped output stays clean.
- ❌ Machine-parsing human output. ✅ `--json`; an empty listing writes `[]` to stdout, otherwise the message goes to stderr.
- ❌ `schedule:run` from more than one server. ✅ `Task::on_one_runner()`.
- ❌ Expecting missed minutes to be backfilled. ✅ The scheduler does not backfill after downtime.
- ❌ A `jiff` dependency. ✅ `laravel::time` re-exports Jiff's types, traits, and modules.
- ❌ Bare integers for durations. ✅ Spans (`10.minutes()`); `ExactDuration` is what config and framework APIs store.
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

`#[arg(..)]` accepts any clap argument attribute — `long`, `short`, `default_value_t`,
`required`, `value_name`. Snake-case parameters become kebab-case flags. Injected parameters
(`&mut Console`, `Inject<T>`, `Section<T>`, `&Application`) are excluded from parsing and may
appear in any order.

Command functions are discovered automatically anywhere in the `app` crate whose module is
declared with `mod`. Command **structs** register explicitly:

```rust
Application::configure()
    .with_commands(|commands, _config| {
        commands.add::<PublishPost>();
    })
```

Registering a name that already exists replaces it, so an app can override a package command.

### Output

| Call | Stream |
|---|---|
| `console.info/warn/error/step/success(..)` | stderr, with colored markers |
| `console.line(..)`, `new_line()` | stdout |
| `console.table([headers], rows)` | stdout, wrapped to terminal width |

Prompts and progress bars are on `Console`; it also traps signals. `PromptError::Cancelled`
exits with `130`.

### Exit codes

| Outcome | Status |
|---|---|
| `()` / `Ok(())` | 0 |
| `u8` returned | that status |
| Error or panic | causes printed to stderr joined with `: `, reported, status 1 |
| Invalid arguments | 2 |
| `PromptError::Cancelled` | 130 |
| No reader (`route:list \| head`) | 141 (SIGPIPE) |

The built-in `stdout`/`stderr` log channels skip an error the console already printed, so nothing
double-prints.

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

```rust
schedule.command("emails:send Taylor --force").daily_at("08:00");
schedule.exec("backup.sh").weekly();
```

`command` splits with shell-style quoting **without** invoking a shell, so `$HOME` and `*` pass
literally; use `args([..])` for runtime values and `exec` for external programs.

| Frequency | Meaning |
|---|---|
| `cron("*/5 8-17 * * MON-FRI")` | Custom five-field expression |
| `every_minute()`, `every_five_minutes()`, `every_ten_minutes()`, `every_fifteen_minutes()`, `every_thirty_minutes()` | Sub-hourly |
| `hourly()`, `hourly_at(15)` | Hourly |
| `daily()`, `daily_at("13:00")` | Daily |
| `weekly()`, `weekly_on(Monday, "08:00")` | Weekly |
| `monthly()`, `quarterly()`, `yearly()` | Longer periods |
| `every_second()`, `every_five_seconds()`, `every_thirty_seconds()` | Sub-minute |

All frequencies evaluate in **UTC**. Constraints chain on the task: `weekdays()`, `weekends()`,
`between("08:00", "17:00")`, `when(|| ..)`, `skip(|| ..)`, `environments([..])`, `on_one_runner()`,
`without_overlapping()`, `timezone("..")`, `run_in_background()`. Hooks: `before(..)`, `after(..)`,
`on_success(..)`, `on_failure(..)`.

```cron
* * * * * cd /path/to/your-app && ./your-app schedule:run >> /dev/null 2>&1
```

Due tasks run concurrently and `schedule:run` waits for all of them; a failing task is reported
and the rest still run. Locally use `laravel schedule:work`. `schedule:list` shows each task with
its cron expression and next run in UTC (`-v` for full commands, `--json` for machines).

## Strings

```rust
use laravel::prelude::*;

let slug = "My First Post".slug();                                    // my-first-post
let label = "first_name".headline();                                  // First Name
let table = "BlogPost".snake().plural();                              // blog_posts
let preview = "Thanks for the detailed write-up on queues".limit(20); // Thanks for the detai...
```

| Category | Methods |
|---|---|
| Case | `snake`, `kebab`, `studly`, `camel`, `title`, `headline`, `upper_first`, `lower_first`, `split_upper`, `slug`, `slug_with(sep)`, `ascii` |
| Plurals | `plural`, `singular` (English rules; in `BlogPost` only the last word changes) |
| Substrings | `after`, `after_last`, `before`, `before_last`, `between`, `between_first`, `chop_start`, `chop_end`, `take`, `take_last` |
| Replacing | `start`, `finish`, `replace`, `replace_first`, `replace_last` |
| Shortening | `limit`, `words`, `wrap` |
| Padding / masking | `pad_left`, `pad_right`, `pad_both`, `mask` |
| Matching | `contains`, `contains_all`, `starts_with`, `ends_with`, `is_match`, `is_ascii` |

`"Café".slug()` keeps the accent (`café`) — call `ascii` first to drop it. All lengths and
positions count Unicode characters, not bytes.

Random values: `laravel::str::random(40)`, plus helpers for passwords, UUIDs, and ULIDs.
`laravel::str::ulid()` produces a lowercase ULID (in 0.3.0 `Ulid` is its own lowercase type —
`Ulid::new()` was replaced by `laravel::str::ulid()`).

## Time

`laravel::time` re-exports Jiff.

| Type | Use |
|---|---|
| `ZonedDateTime` | A moment with a timezone, for formatting and calendar math (`laravel::now()` returns one) |
| `Timestamp` | A timezone-independent instant, for storage and comparison |
| `civil::Date` | A calendar date without a time, like a birthday |

`Dates` adds `is_past`, `is_future`, `is_today`, `plus`, `minus`, `diff_in_days`, `format`,
`start_of_day`, `end_of_day` to all three, and is in the prelude.

```rust
use laravel::time::{Dates, ToSpan};

let expires_at = laravel::now().plus(7.days());
let shown = expires_at.format("%B %-d, %Y");

assert!(expires_at.is_future());
```

Durations are spans: `10.minutes()`, `2.hours()`, `3.days()`. `ExactDuration` is what config and
framework APIs store — compare it against a span (`lifetime > 1.hour()`) and it dereferences to
`std::time::Duration`. Assign one with `.into()`:

```rust
config.session.lifetime = 2.hours().into();
```

Parsing: `"2026-10-05T19:30:00Z".parse::<Timestamp>()?`,
`"2026-10-05T14:30:00-05:00[America/Chicago]".parse::<ZonedDateTime>()?`,
`"2026-10-05".parse::<civil::Date>()?`.

## Lottery

```rust
use laravel::lottery::Lottery;

if Lottery::odds(1, 100).draw() {
    // one draw in a hundred
}
```

Every `draw` is a new draw. For one result per user that sticks, draw inside a
[feature flag](feature-flags.md) instead — Laravel stores the outcome. Tests pin the result with
`Lottery::always_win()`, `Lottery::always_lose()`, or `Lottery::fix(n)`.

Guides: <https://laravel.com/rust/docs/console> ·
<https://laravel.com/rust/docs/scheduling> ·
<https://laravel.com/rust/docs/strings> ·
<https://laravel.com/rust/docs/time> ·
<https://laravel.com/rust/docs/lottery>
