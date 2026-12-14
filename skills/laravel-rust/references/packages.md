> Verified against the laravel-rust 0.3.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-14 — re-verify before relying on signatures if the project pins a different 0.3.x.

# Package development

Official guide: `packages`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ `cargo add laravel-rust` with default features in a package. ✅ `--no-default-features` — Cargo unifies features across the graph, so defaults would force Inertia and MiniJinja on every app that installs the package.
- ❌ Enabling `inertia`/`minijinja` in a package that doesn't use them. ✅ Enable only what the package calls; `database` only if it ships migrations.
- ❌ Registering an auth guard from a package. ✅ Only the application registers guards, via `with_auth`.
- ❌ Auto-registering a provider. ✅ The app registers it explicitly in `src/app.rs`, so its startup sequence is visible in one place.
- ❌ Copying a package's views into the app. ✅ Namespace them and embed them with `embed!` so a deployed binary still has them.

## Creating a package

```shell
cargo new --lib example-package
cargo add laravel-rust --no-default-features
```

```toml
[dependencies]
laravel-rust = { version = "0.3", default-features = false, features = ["database"] }
```

## Service provider

```rust
use laravel::config::{Config, Env};
use laravel::container::{Container, Registrar};
use laravel::foundation::ServiceProvider;

pub struct InspireServiceProvider;

impl ServiceProvider for InspireServiceProvider {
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

`config` runs before the application's own configuration; `register` before the app registers;
`boot` after everything is registered.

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

## Installing a package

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

Providers run in the order added, so a later provider overrides an earlier one. Wherever
`with_providers` sits in the chain, the application's own callbacks (`with_config`,
`with_services`, `with_routing`, `with_middleware`, …) always run **after** all providers, so the
app can always customize or replace a package default.

Features a package enables on `laravel-rust` do not need to be repeated in the application —
Cargo unifies them.

Guides: <https://laravel.com/rust/docs/packages>
