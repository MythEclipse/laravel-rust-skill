> Verified against the laravel-rust 0.5.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-25 — re-verify before relying on signatures if the project pins a different 0.5.x.

# Package development

Official guide: `packages`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ `cargo add laravel-rust` with default features in a package. ✅ `--no-default-features` — Cargo unifies features across the graph, so defaults would force Inertia and MiniJinja on every app that installs the package.
- ❌ Enabling `inertia`/`minijinja` in a package that doesn't use them. ✅ Enable only what the package calls; `database` only if it ships migrations.
- ❌ Registering an auth guard from a package. ✅ Only the application registers guards, via `with_auth`.
- ❌ Auto-registering a provider. ✅ The app registers it explicitly in `src/app.rs`, so its startup sequence is visible in one place.
- ❌ Copying a package's views into the app. ✅ Namespace them and embed them with `embed!` so a deployed binary still has them.
- ❌ Resolving services inside `register`. ✅ Services are constructed lazily; resolve a dependency inside the service's own factory.
- ❌ Registering routes, services, or commands in `boot`. ✅ `boot` is for startup checks only.
- ❌ Private route handlers. ✅ Make them `pub` — routes are identified by their handler path, so apps link to them with `route!(example_package::inspire)?`.
- ❌ Shipping built Vite assets only in git. ✅ Include `dist/**` in `[package] include`, or `cargo publish` drops them.
- ❌ New migration files without a `build.rs`. ✅ `laravel::db::migrations!` scans at compile time, so Cargo needs `rerun-if-changed`.
- ❌ Sharing one booted `Application` across a package's tests. ✅ A `create()` helper per test, so fakes, clocks, and config stay isolated.

## Creating a package

```shell
cargo new --lib example-package
cargo add laravel-rust --no-default-features
```

```toml
# Cargo.toml
[dependencies]
laravel-rust = { version = "0.4", default-features = false, features = ["database"] }
```

A package is a standard Rust library crate that depends on `laravel-rust` and integrates through a
service provider, adding configuration, services, routes, views, assets, and migrations. The guide
builds `example-package`, which serves inspiring quotes.

## Service provider

```rust
use laravel::config::{Config, Env};
use laravel::container::{Container, Registrar};
use laravel::foundation::{Providers, ServiceProvider};

pub struct InspireServiceProvider;

impl ServiceProvider for InspireServiceProvider {
    fn providers(&self, providers: &mut Providers) {
        // Register additional providers bundled with the package (0.4.0).
    }

    fn config(&self, config: &mut Config, env: &Env) {
        // Register the package's default configuration.
    }

    fn register(&self, app: &mut Registrar) {
        // Services, routes, views, commands, and more.
    }

    async fn boot(&self, app: &Container) -> laravel::Result<()> {
        Ok(())
    }
}
```

All four methods are optional, and Laravel invokes them in order:

1. **`providers`** (0.4.0) registers additional service providers the package brings along; each
   added provider's `config`, `register`, and `boot` run right after its parent's.
2. **`config`** runs on every provider to register default configuration. Application configuration
   runs afterwards, so application settings override package defaults.
3. **`register`** runs on every provider to bind services, routes, views, commands, and other hooks.
   Configuration is final at this stage, so you may inspect `app.config()` to decide what to register.
4. **`boot`** runs once during startup, before serving requests or running commands — for resolving
   services and startup checks.

`register` cannot resolve services directly, because services are constructed lazily on first use;
resolve dependencies inside the service's factory, or in `boot` (which runs after every provider
has registered).

### What `register` can add

| Builder | Registers | App counterpart |
|---|---|---|
| `routing()` | Routes and embedded assets | `with_routing` |
| `middleware()` | Global, `web`, and `api` middleware | `with_middleware` |
| `views()` | View namespaces, engines, shared data | `with_views` |
| `events()` | Event listeners | `with_events` |
| `commands()` | Console commands | `with_commands` |
| `schedule()` | Scheduled tasks | `with_schedule` |
| `ticks()` | Ticks repeating in the server and workers | `with_ticks` |
| `errors()` | Error statuses and renderers | `with_errors` |
| `logging()` | Custom `tracing` layers | `with_logging` |
| `head()` | Default head tags | `with_head` |
| `migrations()` | Package migrations | `with_migrations` |
| `sessions()`, `cache()`, `mail()`, `queue()`, `features()` | Custom drivers | `with_services` |

Authentication guards are the one thing a package cannot register.

### Registering additional providers (0.4.0)

A package split across feature providers can attach them from `providers` so applications only
register one entry point:

```rust
impl ServiceProvider for MonitoringServiceProvider {
    fn providers(&self, providers: &mut Providers) {
        providers.add(HealthServiceProvider);
        providers.add(UptimeServiceProvider);
    }
}
```

Laravel collects every added provider before configuration runs, runs each added provider's
`config`/`register`/`boot` right after its parent's in the order added, and skips a provider
whose type is already registered (so a shared provider runs once). Child providers may add more;
`app.providers()` lists them in execution order.

### Custom registrar builders (0.4.0)

To let packages and the application extend your package during startup, call `app.builder::<T>()`
inside `register` or `with_services`: it returns `&mut T`, creating `T::default()` on first use
(`T: Default + Send + Sync + 'static`). Give it a readable name with an extension trait on
`Registrar`:

```rust
pub trait RegistersHealthChecks {
    fn health_checks(&mut self) -> &mut HealthChecks;
}

impl RegistersHealthChecks for Registrar {
    fn health_checks(&mut self) -> &mut HealthChecks {
        self.builder()
    }
}
```

After all providers and `with_services` callbacks run, Laravel registers each builder in the
container as a singleton of its type (unless the application replaced it with `app.instance`,
`app.singleton`, or `app.bind`). Resolve it in a factory or `boot`, or inject it with
`Inject<HealthChecks>`. Call `app.health_checks()` in your own `register` so the builder is
bound even when the application registers no checks.

## Configuration

Derive `Section` for a public config struct and annotate fields with `#[env(..)]` so applications can
set them from the environment:

```rust
use laravel::config::Section;

#[derive(Debug, Clone, Section)]
pub struct InspireConfig {
    #[env("INSPIRE_HEADER", default = true)]
    pub header: bool,
    #[env("INSPIRE_QUOTES", separator = "|")]
    pub quotes: Vec<String>,
}
```

Laravel discovers `#[derive(Section)]` structs in an application's own `app` crate automatically;
packages opt in from their provider's `config` method:

```rust
fn config(&self, config: &mut Config, env: &Env) {
    config.discover(env!("CARGO_CRATE_NAME"), env);
}
```

If you construct the section in Rust instead, register it with `config.set(..)` there. Because every
package provider's `config` runs before the application's `with_config`, an app can override single
fields while keeping the rest of your defaults — which is why the struct should derive `Clone`:

```rust
// src/app.rs (in the consuming application)
Application::configure()
    .with_config(|config, _| {
        config.section_mut::<InspireConfig>().header = false;
    })
```

## Services

Register services inside `register`; singleton factories run lazily on first resolution, so they
always see the final configuration:

```rust
fn register(&self, app: &mut Registrar) {
    app.singleton(async |app| {
        let config = app.config().section::<InspireConfig>();

        Ok(Quotes::new(config.quotes.clone()))
    });
}
```

You may also define services with `#[singleton]` or `#[bind]` and call `app.discover` to register all
attribute-based services, command functions, listeners, and scheduled tasks in your crate at once:

```rust
#[singleton]
async fn quotes(config: Section<InspireConfig>) -> laravel::Result<Quotes> {
    Ok(Quotes::new(config.quotes.clone()))
}

fn register(&self, app: &mut Registrar) {
    app.discover(env!("CARGO_CRATE_NAME"));
}
```

Applications can inject your service with `Inject<Quotes>` or replace it in `with_services`.

## Routes

```rust
fn register(&self, app: &mut Registrar) {
    app.routing().web(|route| {
        route.get("/inspire", inspire);
    });
}

/// `GET /inspire`: every quote, one per line.
pub async fn inspire(quotes: Inject<Quotes>) -> String {
    quotes.all().join("\n")
}
```

Register in the `web` or `api` group. Handlers must be `pub`, because applications link to package
routes by handler path: `route!(example_package::inspire)?`.

## Middleware

Because every provider's `config` and the application's `with_config` have run before `register`, you
can inspect the final config and attach middleware conditionally:

```rust
impl ServiceProvider for InspireServiceProvider {
    fn register(&self, app: &mut Registrar) {
        if app.config().section::<InspireConfig>().header {
            app.middleware().web(|web| {
                web.append(AddInspiration);
            });
        }
    }
}
```

Consuming applications run `with_middleware` after all providers, so they can also remove a package's
middleware with `web.remove::<AddInspiration>()`.

## Views

A deployed application is a single binary without your package's source tree, so embed templates with
`laravel::embed!` (resolved relative to your package's `Cargo.toml`) and register a namespace:

```rust
fn register(&self, app: &mut Registrar) {
    app.views().namespace("inspire", laravel::embed!("resources/views"));
}
```

Render with `view("inspire::quote", data! { quote })`. Applications override any package view by
placing a file at `resources/views/vendor/inspire/quote.html`. Your package does **not** need the
`minijinja` feature for `.html` views in production, because the application provides the engine;
enable it in dev-dependencies for the package's own tests:

```shell
cargo add --dev laravel-rust --no-default-features --features minijinja
```

In debug builds Laravel reads embedded files directly from your package directory, so template edits
appear without recompiling (adding a new file still needs a rebuild).

## Translations

A package may ship its own translation files in a `lang` directory and register them in its
service provider so they are embedded in the compiled binary (0.5.0):

```rust
fn register(&self, app: &mut Registrar) {
    app.translations(laravel::embed!("lang"));
}
```

When the application's own `lang/` files translate the same text, the application's translation
wins, so a package's wording can be overridden without editing the package. See
`references/localization.md`.

## Assets

```rust
fn register(&self, app: &mut Registrar) {
    app.routing().assets("inspire", laravel::embed!("public"));
}
```

Laravel serves them under `/vendor/<namespace>/<path>` and appends a content hash for cache busting
(`/vendor/inspire/inspire.css?id=34b6aba9…`). Reference them with `vendor_asset("inspire", "inspire.css")`
in Rust or templates:

```html
<link rel="stylesheet" href="{{ vendor_asset("inspire", "inspire.css") }}">
```

Applications override any asset by placing a replacement in `public/vendor/inspire/`.

### Building assets with Vite

If your package compiles JavaScript or CSS with Vite, build before publishing, include the built
directory in the published crate, and embed it — so consuming applications need no Node or Vite. For a
single entry point, this Vite 8 configuration outputs deterministic filenames (`dist/app.js`,
`dist/style.css`):

```js
import { defineConfig } from 'vite';

export default defineConfig({
    base: '/vendor/dashboard/',
    publicDir: false,
    build: {
        outDir: 'dist',
        cssCodeSplit: false,
        rolldownOptions: {
            input: 'resources/js/app.js',
            output: {
                entryFileNames: 'app.js',
                assetFileNames: '[name][extname]',
                codeSplitting: false,
            },
        },
    },
});
```

Import your CSS from the JavaScript entry point (`import '../css/app.css'`) and set `base` to
`/vendor/<namespace>/` so relative font and image URLs resolve. Then register the build directory and
link the assets:

```rust
app.routing().assets("dashboard", laravel::embed!("dist"));
```

```html
<link rel="stylesheet" href="{{ vendor_asset("dashboard", "style.css") }}">
<script type="module" src="{{ vendor_asset("dashboard", "app.js") }}"></script>
```

Because `embed!` reads built files when an application compiles your package, include `dist/**` in
`Cargo.toml` even when `.gitignore` ignores it:

```toml
[package]
include = ["src/**", "resources/views/**", "dist/**", "Cargo.toml", "README.md", "LICENSE"]
```

Before `cargo publish`, run `npx vite build` then `cargo package --list` and confirm `dist/app.js`,
`dist/style.css`, and your views appear (and `node_modules/` doesn't).

## Migrations

```rust
laravel::db::migrations!(fn migrations = "database/migrations");

impl ServiceProvider for InspireServiceProvider {
    fn register(&self, app: &mut Registrar) {
        app.migrations().add(migrations());
    }
}
```

Running `migrate` in an application executes package and application migrations together in filename
order. The macro scans your directory at compile time, so Cargo won't notice new migration files
unless you tell it to watch them — add a `build.rs`:

```rust
// build.rs
fn main() {
    println!("cargo::rerun-if-changed=database/migrations");
}
```

## Commands and scheduled tasks

```rust
/// List every inspiring quote.
#[command("inspire:list")]
pub async fn list_quotes(console: &mut Console, quotes: Inject<Quotes>) {
    for quote in quotes.all() {
        console.line(quote);
    }
}
```

Register `#[command]` functions with `app.discover(env!("CARGO_CRATE_NAME"))` in `register`, or
register command structs explicitly with `app.commands().add::<ListQuotes>()`. An application command
with the same name overrides the package's.

Recurring work goes through `app.schedule()`:

```rust
impl ServiceProvider for BillingServiceProvider {
    fn register(&self, app: &mut Registrar) {
        app.schedule().command("billing:sync-invoices").daily_at("08:00");
    }
}
```

Scheduled package tasks run whenever the consuming application runs its scheduler.

## Errors

Attach a status to your domain errors with `#[derive(Status)]`, so applications don't have to map each
one:

```rust
#[derive(Debug, thiserror::Error, Status)]
#[error("The card was declined.")]
#[status(402)]
pub struct CardDeclined;
```

`app.errors()` inside `register` exposes the same `Errors` builder as `with_errors` — suppress logging
for expected declines, keep sensitive fields out of flashed old input, and render structured JSON for
API requests:

```rust
impl ServiceProvider for BillingServiceProvider {
    fn register(&self, app: &mut Registrar) {
        let errors = app.errors();

        errors.dont_report::<CardDeclined>();
        errors.dont_flash(["card.number", "card.cvc"]);

        errors.render(|error: &CardDeclined, request, status| {
            if !request.wants_json() {
                return None;
            }

            Some((status, Json(json!({ "error": "card_declined", "message": error.to_string() }))).into_response())
        });
    }
}
```

Consuming applications run their own `with_errors` after all providers, so application status mappings
and renderers always win for the same error type.

## Logging

Packages attach custom `tracing` layers through `app.logging()`:

```rust
fn register(&self, app: &mut Registrar) {
    if app.config().section::<TelemetryConfig>().enabled {
        app.logging().layer(telemetry_layer());
    }
}
```

Custom layers receive events at every level by default, so attach a `with_filter` from
`tracing_subscriber` — see the logging guide's "sending logs elsewhere" section.

## Checks at boot

Returning an error from `boot` prevents the application from starting, catching misconfiguration at
deploy time rather than on the first request:

```rust
async fn boot(&self, app: &Container) -> laravel::Result<()> {
    if !app.config().section::<InspireConfig>().header {
        return Ok(());
    }

    let quotes = app.resolve::<Quotes>().await?;

    if let Some(quote) = quotes.all().iter().find(|quote| HeaderValue::from_str(quote).is_err()) {
        return Err(laravel::abort_with(500, format!("The quote `{quote}` can't be sent in a header.")));
    }

    Ok(())
}
```

The startup error names your provider, so developers can identify the failing package. Keep
registrations in `register` and service initialization in service factories.

## Installing a package

Installing takes two explicit steps: add the crate, then register its provider.

```shell
cargo add example-package
cargo add example-package --features pdf
cargo add --path ../example-package     # local checkout
```

```rust
use laravel::Application;

Application::configure()
    .with_providers(|providers| {
        providers.add(example_package::InspireServiceProvider);
    })
```

Adding the crate alone makes types importable but wires nothing in. Providers run in the order added,
so a later provider overrides an earlier one. Wherever `with_providers` sits in the chain, the
application's own callbacks (`with_config`, `with_services`, `with_routing`, `with_middleware`, …)
always run **after** all providers, so the app can always customize or replace a package default.

Features a package enables on `laravel-rust` do not need to be repeated in the application — Cargo
unifies them. Optional package features can be enabled with `--features pdf` or in `Cargo.toml`:

```toml
[dependencies]
example-package = { version = "0.1.0", features = ["pdf"] }
```

## Testing a package

Put integration tests in `tests/` at the root of the package crate (e.g. `tests/package.rs`). Cargo
compiles each file as a separate crate, so tests exercise the package through its public API as a
consuming application will. If a test needs a feature the package doesn't enable in `[dependencies]`,
add it under `[dev-dependencies]` so it never reaches applications:

```toml
[dev-dependencies]
laravel-rust = { version = "0.4", default-features = false, features = ["minijinja"] }
```

A package has no `src/app.rs` or `src/testing.rs`, so define `configure` and `create` helpers in the
test file and pass `create` to the attribute:

```rust
// tests/package.rs
use laravel::foundation::ApplicationBuilder;
use laravel::testing::prelude::*;

fn configure() -> ApplicationBuilder {
    Application::configure()
        .for_testing(env!("CARGO_MANIFEST_DIR"))
        .with_providers(|providers| {
            providers.add(InspireServiceProvider);
        })
}

fn create() -> Application {
    configure().create()
}

#[laravel::test(app = create)]
async fn the_package_route_and_assets_work(app: Application) {
    let response = app.get("/inspire").await;

    response.assert_ok();
    assert!(response.header("x-inspiration").is_some());

    app.get("/vendor/inspire/inspire.css")
        .await
        .assert_ok()
        .assert_header("content-type", "text/css");
}
```

`#[laravel::test(app = create)]` calls `create()` for every test, so each boots an isolated
application in the `testing` environment with a fresh encryption key and in-memory fallbacks for unset
settings. Extract the helper rather than sharing one booted `Application`, which keeps sessions,
caches, clocks, fakes, and overrides isolated so tests run safely in parallel.

Returning an `ApplicationBuilder` from `configure()` gives one place for shared defaults:
`.with_envs(..)`, `.refresh_database()` for packages that ship migrations, or host routes via
`.with_routing(..)` to verify package middleware and injected services:

```rust
fn configure() -> ApplicationBuilder {
    Application::configure()
        .for_testing(env!("CARGO_MANIFEST_DIR"))
        .with_providers(|providers| {
            providers.add(InspireServiceProvider);
        })
        .with_routing(|routing, _| {
            routing.web(|route| {
                route.get("/host", async |quotes: Inject<Quotes>| quotes.all().join("\n"));
            });
        })
}
```

Across several files under `tests/`, move `configure()` and `create()` into `tests/common/mod.rs` as
`pub` functions, declare `mod common;` in each file, and pass `common::create` to the attribute.

When one test needs custom environment variables or config, omit the `Application` argument and build
the app from `configure()` inside the test:

```rust
#[laravel::test]
async fn disabling_the_header_skips_the_middleware() {
    let response = configure()
        .with_envs([("INSPIRE_HEADER", "false")])
        .create()
        .get("/inspire")
        .await;

    response.assert_ok();
    assert_eq!(response.header("x-inspiration"), None);
}
```

To test a boot check that should reject invalid configuration, call `.create().boot().await` and
assert the failure:

```rust
#[laravel::test]
async fn invalid_quotes_stop_the_application_from_booting() {
    let error = configure()
        .with_config(|config, _| {
            config.set(InspireConfig {
                header: true,
                quotes: vec!["Line one\nLine two".to_owned()],
            });
        })
        .create()
        .boot()
        .await
        .expect_err("booting should fail")
        .to_string();

    assert!(error.contains("can't be sent in a header"));
}
```

Run the suite with `cargo test`.

Guides: <https://laravel.com/rust/docs/packages>
