> Verified against docs.rs/laravel-rust/0.1.1 on 2026-12-01 — re-verify before
> relying on signatures if the project pins a newer 0.1.x.

# Console & small utilities

Modules: `laravel::console`, `laravel::lottery`, `laravel::str`, `laravel::time`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Ad-hoc exit-status handling. ✅ Documented exits: `()`/`Ok(())` → 0, `u8` → that status, error/panic → causes printed to stderr joined with `: `, reported through the app error handler, status 1; invalid arguments → 2; `PromptError::Cancelled` → 130; no reader (`route:list | head`) → 141 (SIGPIPE).
- ❌ Machine-parsing human output. ✅ `--json`: an empty listing writes `[]` to stdout; without it, an empty listing writes a message to stderr and nothing to stdout.
- ❌ Flaky tests around lottery draws. ✅ `Lottery::always_win`, `Lottery::always_lose`, `Lottery::fix` decide results in the application's tests.
- ❌ Own case-conversion utilities. ✅ `Str` adds helpers as methods on every string (`"userName".snake()`); it is in the prelude and works on `String`s through `&str`.
- ❌ Adding a `jiff` dependency for dates. ✅ `laravel::time` re-exports Jiff's types, traits, and modules.
- ❌ Hand-rolled expiry math with bare integers. ✅ `laravel::now()`, `Dates` checks/arithmetic/formatting; `ExactDuration` and `Moment` are what framework APIs take and report.
- ❌ Assume console errors double-print. ✅ The built-in `stdout`/`stderr` log channels skip an error the console already printed.

## API surface

### console
- `#[laravel::console::command]` turns an async fn or a clap struct into a `Command`; handler: `async fn handle(self, console: &mut Console, Inject<..>) -> laravel::Result<()>`.
- Register via `.with_commands(|commands, _| { commands.add::<Greet>(); })` on the application builder.
- `Console` writes output, prompts for input, shows progress, traps signals; clap re-exported as `laravel::console::clap`.

### lottery
- `Lottery::odds(1, 100).draw()`; test controls `Lottery::always_win`, `Lottery::always_lose`, `Lottery::fix`.

### str
- `Str` methods: `snake`, `studly`, `slug`, `kebab`, `plural`; `Str::kebab(..)` as a function form.
- Module functions: `str::random(40)` plus random passwords, UUIDs, ULIDs.

### time
- Re-exports Jiff's types, traits, and modules; `laravel::now()` returns the current time.
- `Dates`: everyday checks, arithmetic, formatting (`.plus(7.days())`, `.is_future()`, `.format("%B %-d, %Y")`); `ToSpan` (`7.days()`); `ExactDuration` and `Moment` are the lengths and points framework APIs take and report.

## Worked example

```rust
use laravel::console::{Console, clap};
use laravel::container::Inject;

struct Greetings {
    salutation: &'static str,
}

/// Greet someone by name.
#[derive(clap::Parser)]
#[command(name = "greet")]
struct Greet {
    /// The person to greet.
    name: String,
}

#[laravel::console::command]
impl Greet {
    async fn handle(self, console: &mut Console, greetings: Inject<Greetings>) -> laravel::Result<()> {
        console.info(format!("{}, {}!", greetings.salutation, self.name));

        Ok(())
    }
}
```
https://docs.rs/laravel-rust/0.1.1/laravel/console/index.html

```rust
use laravel::lottery::Lottery;

if Lottery::odds(1, 100).draw() {
    // One draw in a hundred gets here...
}
```
https://docs.rs/laravel-rust/0.1.1/laravel/lottery/index.html

```rust
use laravel::str::Str;

assert_eq!("userName".snake(), "user_name");
assert_eq!("user_name".studly(), "UserName");
assert_eq!("Hello World!".slug(), "hello-world");
assert_eq!(Str::kebab("userName"), "user-name");
assert_eq!("photo".plural(), "photos");

let token = laravel::str::random(40);
```
https://docs.rs/laravel-rust/0.1.1/laravel/str/index.html

```no_run
use laravel::time::{Dates, ToSpan};

# fn example() {
let expires_at = laravel::now().plus(7.days());

let shown = expires_at.format("%B %-d, %Y");

assert!(expires_at.is_future());
# }
```
https://docs.rs/laravel-rust/0.1.1/laravel/time/index.html

## Configuration

No feature flags or env vars are documented on the console, lottery, str, or time module pages.
