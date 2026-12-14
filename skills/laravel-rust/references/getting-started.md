> Verified against the laravel-rust 0.3.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-14 — re-verify before relying on signatures if the project pins a different 0.3.x.

# Getting started

Official guides: `installation`, `upgrading`, `development`, `configuration`, `structure`,
`lifecycle`, `prelude`, `documentation`, `deployment`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Enabling bare `database` — a compile error. ✅ Enable a driver feature: `database-sqlite`, `database-postgres`, or `database-mysql`.
- ❌ Expecting the prelude to export `Result`/`Error` — it leaves both out so they don't shadow the standard library's. ✅ Write `laravel::Result` and `laravel::Error` in full.
- ❌ Calling prelude-trait methods (`or_abort`, `snake`, `with_cookie`, `route!`) without the import — they exist only while the trait is in scope. ✅ `use laravel::prelude::*;` in handler and route files; import non-prelude items from their module (e.g. `laravel::foundation::ServiceProvider`) so the module name shows at the top of the file.
- ❌ Renaming the `[lib]` to match your project. ✅ The library is **always** `app`; change only `[package] name`.
- ❌ Assuming all config is env-only. ✅ Settings come from `.env` **and** typed `src/config/*.rs` sections.
- ❌ Building API clients or pools per request. ✅ `#[singleton]` on an async factory fn — the container builds once and shares it, discovering it without registration.
- ❌ `tokio::spawn` for background work — the task gets no context, so helpers such as `config()` panic inside it. ✅ `laravel::task::spawn`, or wrap the future in `Context::scope`.
- ❌ Assuming an unparseable env var degrades silently. ✅ The application refuses to start and lists every invalid variable at once — fix all in one pass.
- ❌ Stringly-typed settings lookup scattered through handlers. ✅ Typed `Config` sections: a misspelled setting doesn't compile.

## Install and create

Requires Rust 1.99+ (via [rustup](https://rustup.rs)), Node.js LTS, and Git.

```shell
curl -fsSL https://laravel.com/install.sh | sh   # macOS / Linux; installs `laravel` into ~/.laravel/bin
laravel new example-app                          # choose Rust, or pass --rust
cd example-app
laravel dev                                      # app + queue worker + Vite Plus
```

Windows PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -c "irm https://laravel.com/install.ps1 | iex"
```

`laravel --version` must start with `Laravel CLI`. If it doesn't, Laravel Herd or the
Composer installer is shadowing it — check `which -a laravel` (`Get-Command laravel -All`
on Windows) and move `~/.laravel/bin` above the other entries.

New apps default to PostgreSQL:

```ini
DB_CONNECTION=postgres
DATABASE_URL=postgres://postgres@127.0.0.1/laravel
```

For SQLite, swap the Cargo feature to `database-sqlite` and point `.env` at a file:

```ini
DB_CONNECTION=sqlite
DATABASE_URL=sqlite://storage/app/database.sqlite?mode=rwc
```

Then `laravel migrate` (it offers to create a missing database).

## Application lifecycle

`src/main.rs` is just:

```rust
fn main() -> std::process::ExitCode {
    app::configure().run()
}
```

`src/app.rs` holds `configure()`, which calls `Application::configure()` and chains the
builders. Startup order is: **configuration** → **providers register** → **your application
registers** → **Laravel checks the result**, then boot. The default listen address is
`127.0.0.1:8000`; health checks answer at `/up`.

```rust
// src/app.rs
use laravel::prelude::*;

pub fn configure() -> ApplicationBuilder {
    Application::configure()
        .with_routing(|routing, _| {
            routing
                .web(routes::web::routes)
                .api(routes::api::routes);
        })
}
```

`laravel route:list` compiles the app and runs with the same configuration and services as
the server, so a route that fails to build fails there too.

## Directory structure

| Path | Holds |
|---|---|
| `src/app.rs` | `configure()` — routing, middleware, providers, services |
| `src/routes/{web,api}.rs` | Route files, registered with `.web(..)` / `.api(..)` |
| `src/http/handlers/` | Handler modules (`posts.rs`, `photos/comments.rs`) |
| `src/http/middleware/` | Your own `#[middleware]` functions |
| `src/models/` | `#[model]` structs, policies, factories |
| `src/config/{database,cors,services}.rs` | Typed `#[config::section]` files |
| `src/console/mod.rs` | Commands and the schedule |
| `src/testing.rs` | `app::testing::create` for tests |
| `database/migrations/`, `database/seeders/` | Migrations and seeders |
| `resources/js/{app.tsx,pages/}` | Inertia entry and page components |
| `resources/views/app.html` | Root view |
| `resources/css/app.css`, `resources/images/` | Styles and images |
| `public/`, `storage/`, `bootstrap/ssr/` | Served files, writable storage, SSR bundle |
| `tests/` | Integration tests |

`src/config/` holds only three files in a fresh app: `database.rs`, `cors.rs`, `services.rs`.
Adding a new one requires a `mod` line in `src/config/mod.rs`.

## The prelude

```rust
use laravel::prelude::*;
```

Brings in `Request`, `Response`, `Redirect`, `Json`, `Query`, `StatusCode`, `Router`,
`Params`, `Session`, `Inject`, `Application`, `Valid`, `Authenticated`, the `route!` and
`redirect!` macros, `view` and `data!`, and the `Enum`/`Newtype` derives. It also adds
methods: `context`/`with_context`, `or_abort`, `can`/`authorize`, `features`,
`Rule::unique`/`Rule::exists`, string helpers (`snake`), date helpers (`is_past`), spans
(`5.minutes()`), `with_cookie`/`without_cookie`, and `load`/`with` for eager loading.

Tests import `laravel::testing::prelude::*` instead, which adds the request methods,
`command`, database assertions, and `json!`.

## Configuration files

A config file is a function marked `#[config::section]` that receives the environment and
returns one of the framework's sections:

```rust
// src/config/database.rs
use laravel::config::database::{ConnectionConfig, Database};
use laravel::config::{self, Env};

#[config::section]
fn database(env: &Env) -> Database {
    let mut database = Database::from_env(env);

    database.add_connection(
        "reporting",
        ConnectionConfig::new(env.get("REPORTING_DATABASE_URL").unwrap_or_default()),
    );

    database
}
```

Reading variables: `env.get("SESSION_LIFETIME").unwrap_or(120)` returns an `Option<T>`;
`env.require("STRIPE_KEY")` refuses to start when the variable is missing. Every problem is
listed at once:

```text
the environment is invalid:
  - `APP_DEBUG` is set to `maybe`, which is invalid: provided string was not `true` or `false`
  - `STRIPE_KEY` is required, but isn't set
```

Read config anywhere with `laravel::config()`, or take a section as a handler argument:

```rust
let config = laravel::config();
format!("Welcome to {}", config.app.name)
```

## Your own config sections

```rust
// src/config/services.rs
use laravel::config::Section;
use laravel::time::ExactDuration;

#[derive(Clone, Section)]
pub struct Stripe {
    /// Stripe's secret key.
    #[env("STRIPE_KEY", required)]
    pub key: String,

    /// The account to send payouts to, if any.
    #[env("STRIPE_ACCOUNT")]
    pub account: Option<String>,

    /// How long to wait for Stripe before giving up.
    #[env("STRIPE_TIMEOUT", seconds, default = 10)]
    pub timeout: ExactDuration,
}
```

No registration needed. `STRIPE_TIMEOUT=30` means 30 seconds; without the variable the
timeout is 10 seconds. Read it as `Section<Stripe>` in a handler or
`laravel::config().section::<Stripe>()` elsewhere.

## Feature flags

| Feature | Enables |
| --- | --- |
| `inertia` (default) | Inertia pages, in `laravel::inertia` |
| `minijinja` (default) | `.html` views in Jinja's syntax, rendered by MiniJinja |
| `database` | Enables the database layer; **needs a driver feature below** |
| `database-sqlite`, `database-postgres`, `database-mysql` | Connections for each driver, plus models (MySQL feature also covers MariaDB) |
| `redis` | Redis connections, plus the `redis` cache store, session driver, and queue driver |
| `s3` | S3-compatible file storage |
| `sqs` | The `sqs` and `cloud` queue drivers |
| `ses` | The `ses` mail transport |
| `opentelemetry` | Trace export over OTLP, configured by the `OTEL_*` variables |
| `reverb` | The `reverb:start` command for local WebSocket development |
| `search` | Full-text search over models; also needs `database` plus a driver |

## Deployment

```shell
cargo build --release
npm run build          # npm run build:ssr if INERTIA_SSR=true, then `node bootstrap/ssr/app.js`
```

```ini
APP_ENV=production
APP_DEBUG=false
APP_KEY=base64:...
APP_URL=https://example.com
SERVER_HOST=0.0.0.0
SERVER_PORT=8000
SERVER_MAX_CONNECTIONS=2048
SERVER_IDLE_TIMEOUT=75
```

Always set `APP_DEBUG=false`: with debug on, errors render the error, its causes, the route,
and the request for anyone to see. Behind a load balancer, trust its range in `src/app.rs`:

```rust
.with_middleware(|middleware, _| {
    middleware.trust_proxies(["10.0.0.0/8"]);
})
```

Run `./example-app migrate --force`, `./example-app queue:work`, and a cron entry calling
`./example-app schedule:run`. A local `storage/` directory belongs to one server — keep
uploads in object storage in production.

Guides: <https://laravel.com/rust/docs/installation> ·
<https://laravel.com/rust/docs/configuration> ·
<https://laravel.com/rust/docs/structure> ·
<https://laravel.com/rust/docs/lifecycle> ·
<https://laravel.com/rust/docs/prelude> ·
<https://laravel.com/rust/docs/deployment>
