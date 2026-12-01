> Verified against docs.rs/laravel-rust/0.1.1 on 2026-12-01 — re-verify before
> relying on signatures if the project pins a newer 0.1.x.

# Getting started

Modules: `foundation`, `config`, `prelude`, `container`, `context`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Enabling bare `database` — a compile error. ✅ Enable a driver feature: `database-sqlite`, `database-postgres`, or `database-mysql`.
- ❌ Expecting the prelude to export `Result`/`Error` — it leaves both out so they don't shadow the standard library's. ✅ Write `laravel::Result` and `laravel::Error` in full.
- ❌ Calling prelude-trait methods (`or_abort`, `snake`, `with_cookie`) without the import — they exist only while the trait is in scope. ✅ `use laravel::prelude::*;` in handler and route files; import non-prelude items from their module (e.g. `laravel::foundation::ServiceProvider`) so the module name shows at the top of the file.
- ❌ Building API clients or pools per request. ✅ `#[singleton]` on an async factory fn — the container builds once, shares it, and discovers it without registration.
- ❌ `tokio::spawn` for background work — the task gets no context, so helpers such as `config()` panic inside it. ✅ `laravel::task::spawn`, or wrap the future in `Context::scope`.
- ❌ Assuming an unparseable env var degrades silently. ✅ The field keeps its default, the application refuses to start, and the startup error lists every invalid variable at once — fix all in one pass.
- ❌ Stringly-typed settings lookup scattered through handlers. ✅ Typed `Config` sections: a misspelled setting doesn't compile.

## API surface

`foundation` — structs `Application`, `ApplicationBuilder`, `Providers`, `LogGuard`, `LogLayers`, `Inspiring`; enums `StartupError`, `LoggingError`; trait `ServiceProvider`; `fn host() -> Option<Host>`. Entry points: `Application::configure()` returns an `ApplicationBuilder` that collects providers, routes, middleware; `.run()` serves the application or runs a console command; `.create()` builds the application for tests.

`config` — `Config`, `config()`, `Config::section`, derive `Section`, attribute macro `#[config::section]`, `Env`. Each section's `from_env` constructor starts from the section's `Default` and overrides fields whose env vars are set. Application-specific sections are types deriving `Section`, read via `Config::section` or taken as a `Section<T>` handler argument (e.g. `config: Section<StripeConfig>`).

`prelude` — exports `Application` and the `DatabaseRules` trait; its traits add methods to existing types: `context` on results, `or_abort` on options, `snake` on strings, `is_past` on dates, `with_cookie` on responses. Tests import `laravel::testing::prelude` instead, which adds the test clients' traits.

`container` — `#[singleton]` / `#[bind]` on an async fn (becomes the service's factory) or on a struct (built from its `#[inject]` fields); the application discovers both without registration. `Registrar` exposes `instance`, `singleton`, `bind` for providers and `with_services` callbacks. Consume with an `Inject<T>` handler argument, `resolve()`, or the `Container` factories and boot hooks receive. A resolution fails when the service isn't registered, depends on itself, or its factory fails; after a failure the next resolution builds the service again. A factory that spawns a task resolving its own service before returning fails like a self-dependency.

`context` — `Context`, set up per request/command. Helpers `config()`, `resolve()`, `url::route` read it. `add` (and siblings) attach values every log line in the context carries; `once()` / `once_for` memoize for the context's lifetime; `Context::scope` wraps raw futures.

## Worked example

Application skeleton from the crate root — home page plus form handler:

```no_run
use std::process::ExitCode;

use laravel::prelude::*;

async fn home() -> &'static str {
    "Welcome to Laravel for Rust"
}

#[laravel::input]
struct Profile {
    name: Option<String>,
}

async fn store(request: Request) -> laravel::Result<Redirect> {
    let name = request.parse::<Profile>()?.name.or_abort(422)?;
    // ...
    Ok(Redirect::route(home, ()))
}

fn web(route: &mut Router) {
    route.get("/", home);
    route.post("/users", store);
}

fn main() -> ExitCode {
    Application::configure()
        .with_routing(|routing, _| {
            routing.web(web);
        })
        .run()
}
```

https://docs.rs/laravel-rust/0.1.1/laravel/

Override a section's fields with a config file — a `#[config::section]` fn:

```rust
use laravel::config::session::{Driver, Session};
use laravel::config::{self, Env};

#[config::section]
fn session(env: &Env) -> Session {
    Session {
        driver: env.get("SESSION_DRIVER").unwrap_or(Driver::File),
        ..Session::from_env(env)
    }
}
```

https://docs.rs/laravel-rust/0.1.1/laravel/config/index.html

## Configuration

Feature flags (crate root):

| Feature | Enables |
| --- | --- |
| `inertia` (default) | Inertia pages, in `laravel::inertia` |
| `minijinja` (default) | `.html` views in Jinja's syntax, rendered by MiniJinja |
| `database-sqlite`, `database-postgres`, `database-mysql` | Database connections for each driver, in `laravel::db`, and models in `laravel::model` |
| `redis` | Redis connections, in `laravel::redis`, and the `redis` cache store, session driver, and queue driver |
| `s3` | S3-compatible file storage |
| `sqs` | The `sqs` and `cloud` queue drivers |
| `ses` | The `ses` mail transport |
| `opentelemetry` | Trace export over OTLP, configured by the `OTEL_*` variables |
| `reverb` | The `reverb:start` command, which runs a Reverb server for local development |
| `search` | Full-text search over models, in `laravel::search`. It needs a database driver feature too |

https://docs.rs/laravel-rust/0.1.1/laravel/

Env config: sections read vars via `from_env(env)` and `env.get("SESSION_DRIVER")` (see config example above). Required values declare `#[env("STRIPE_KEY", required)]` on `Section` fields. No other env vars are documented on these pages.

https://docs.rs/laravel-rust/0.1.1/laravel/container/index.html
