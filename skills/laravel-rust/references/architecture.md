> Verified against the laravel-rust 0.5.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-25 — re-verify before relying on signatures if the project pins a different 0.5.x.

# Architecture: the service container and the context

Official guides: `container`, `context`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Registering `Arc<Stripe>`. ✅ Register `Stripe` — the container already shares one instance and `Inject<Stripe>` looks it up under `Stripe`. Keep `Arc<T>` for the fields of services that depend on other services.
- ❌ `singleton` for a service that needs the current request (the tenant, the logged-in user). ✅ `bind` — its factory runs every time inside the request that asks, so it may read that request's context values.
- ❌ Per-request state in a singleton's fields. ✅ A singleton serves every request for as long as the application runs; pass the current user and other per-request values to its methods, and use `AtomicU64`/`Mutex` for what it changes as it runs.
- ❌ Holding a `std::sync::Mutex` guard across an `.await`. ✅ It doesn't compile — the error points at the route as "this function can't handle requests". Release the lock before the `.await`, or use `tokio::sync::Mutex`.
- ❌ Expecting a struct's traits to be registered along with it. ✅ Register the contract separately with `singleton_as`, `bind_as`, `instance_as`, or `#[singleton(as = dyn Trait)]` — the container never binds a struct's traits on its own.
- ❌ `tokio::spawn` for background work. ✅ `laravel::task::spawn` carries the context and tracing span; task-local values don't reach a raw Tokio task, so helpers such as `laravel::url::to()` panic inside it.
- ❌ Registering every service in `src/app.rs`. ✅ `#[singleton]`/`#[bind]` next to the code — Laravel finds them in any module declared in `src/lib.rs`.
- ❌ Registering stateless domain logic as a service. ✅ Plain `pub async fn` functions in a module such as `src/orders.rs`; reserve the container for configuration, external clients, shared state, or a trait contract.
- ❌ Assuming a broken factory fails at boot. ✅ Services build on first use, so the first request that needs one fails; resolve it in a `booted` callback to build it at boot.
- ❌ `context::add` for a value that must not reach the logs. ✅ `context::add_hidden`, read with `get_hidden`, removed with `forget_hidden`.
- ❌ Passing a whole model to a `#[laravel::once]` function. ✅ Arguments must be owned and `Hash` — pass `user.id`, and `slug.to_owned()` rather than `&str`.

## Registering services

A handler asks for only the services it uses (`Inject<Stripe>`), and a service nothing asks for is never built. Registration happens in `src/app.rs` through `with_services`:

```rust
// src/app.rs
use laravel::Application;
use laravel::foundation::ApplicationBuilder;

use crate::services::stripe::{Stripe, StripeConfig};

pub fn configure() -> ApplicationBuilder {
    Application::configure().with_services(|app| {
        app.singleton(async |app| {
            let key = &app.config().section::<StripeConfig>().key;

            Ok(Stripe::new(key))
        });
    })
}
```

The factory receives the container, so it may read configuration with `app.config()`. It returns a `laravel::Result`, so `?` works; if it fails, the code that asked gets the error and the next request tries again.

| Call | Builds the service | Factory receives |
|---|---|---|
| `app.singleton(async \|app\| { .. })` | once, then shares it with every request | the container |
| `app.bind(async \|app\| { .. })` | every time something asks for it | the container |
| `app.instance(value)` | never — you build it and pass the finished value | — |
| `app.singleton_as(..)` / `app.bind_as(..)` | as above, registered under a `dyn Trait` contract | the container |
| `app.instance_as(value)` | as above, for a value you already built | — |
| `#[singleton]` / `#[bind]` on an async fn | as above, next to the service's own code | `Section<T>` and `Inject<T>` arguments |

When a service needs nothing from configuration or other services, build it yourself and register the value:

```rust
app.instance(Pricing::new(0.07));
```

## Depending on other services

Keep the other service in an `Arc<T>` field, and resolve it from the container in the factory — `resolve` returns an `Arc<T>`, ready to keep in a field:

```rust
pub struct Checkout {
    stripe: Arc<Stripe>,
}

app.singleton(async |app| {
    let stripe = app.resolve::<Stripe>().await?;

    Ok(Checkout::new(stripe))
});
```

`Checkout` shares the same `Stripe` as every handler that takes `Inject<Stripe>`.

## Trait contracts

Register the service under a trait contract so handlers ask for `Inject<dyn Geocoder>` and switching implementations changes one registration. Rust can't call `async fn` trait methods through `dyn Trait`, so add `async-trait = "0.1"` to `Cargo.toml` and put `#[async_trait]` on the trait and on each implementation.

```rust
#[async_trait]
pub trait Geocoder: Send + Sync {
    async fn locate(&self, address: &str) -> laravel::Result<Coordinates>;
}

app.singleton_as(async |app| {
    let token = &app.config().section::<MapboxConfig>().token;

    Ok(Arc::new(Mapbox::new(token)) as Arc<dyn Geocoder>)
});
```

```rust
pub async fn show(geocoder: Inject<dyn Geocoder>) -> laravel::Result<String> {
    let place = geocoder.locate("1600 Pennsylvania Ave NW, Washington, DC").await?;

    Ok(format!("{}, {}", place.latitude, place.longitude))
}
```

Registering `Mapbox` itself does not register `Geocoder`: register the contract separately. In tests, swap the contract with `swap_as` (see the testing reference).

## Registering services with attributes

`#[singleton]` and `#[bind]` register a service next to its code. The function takes what the service needs as arguments, the same way a handler does — configuration sections as `Section<T>`, other services as `Inject<T>`.

```rust
// src/services/stripe.rs
use laravel::container::singleton;

#[singleton]
async fn stripe(config: Section<StripeConfig>) -> laravel::Result<Stripe> {
    Ok(Stripe::new(&config.key))
}
```

```rust
// src/services/reports.rs
use laravel::container::bind;

#[bind]
async fn tenant_reports() -> laravel::Result<TenantReports> {
    Ok(TenantReports::new(laravel::context::get("tenant")))
}
```

Name the contract with `as` to register the service under a trait too — `Inject<dyn Geocoder>` and `Inject<Mapbox>` then share one instance:

```rust
#[singleton(as = dyn Geocoder)]
async fn mapbox(config: Section<MapboxConfig>) -> laravel::Result<Mapbox> {
    Ok(Mapbox::new(&config.token))
}
```

Laravel discovers these without registration, in any module that is declared (`pub mod services;` in `src/lib.rs`). Rust compiles only declared modules, so a service in an undeclared file is never seen.

## Using services

Handlers take `Inject<T>`, which dereferences to the service:

```rust
pub async fn store(stripe: Inject<Stripe>) -> laravel::Result<Redirect> {
    stripe.charge(2_000).await?;

    Ok(Redirect::back())
}
```

Middleware functions, jobs, listeners, and console commands take services as `Inject<T>` arguments the same way. Code without handler arguments — a scheduled task, the closure given to `once` — calls `laravel::resolve`, which may build the service and so must be awaited:

```rust
pub async fn charge_monthly_fee() -> laravel::Result<()> {
    let stripe = laravel::resolve::<Stripe>().await?;

    stripe.charge(1_000).await
}
```

`laravel::resolve` works in requests, commands, jobs, boot hooks, and tests.

Services build on first use, not at boot. To build one at boot, resolve it in a `booted` callback, which runs once after every package's provider boots; an error there stops the application from booting:

```rust
Application::configure().booted(async |app| {
    app.resolve::<Stripe>().await?;

    Ok(())
})
```

Registering the same type again replaces the earlier registration, and your application's services register after every package's — so you may replace a package's service with your own.

## Singletons and shared state

`Inject<T>` gives each request a shared reference to one instance, as an `Arc` would, so a service's fields hold what every request shares. `pay` only has `&self`, so a counter is an `AtomicU64`; use a `Mutex` for other data the service changes as it runs.

```rust
pub struct Checkout {
    stripe: Arc<Stripe>,
    orders: AtomicU64,
}

pub async fn pay(&self, user: &User, cents: u64) -> laravel::Result<()> {
    self.stripe.charge(cents).await?;
    self.orders.fetch_add(1, Ordering::Relaxed);

    tracing::info!(user.id = user.id, cents, "Checkout complete");

    Ok(())
}
```

The handler passes the logged-in user in, so two customers checking out at the same moment never see each other's details:

```rust
pub async fn store(
    user: Authenticated<User>,
    checkout: Inject<Checkout>,
) -> laravel::Result<Redirect> {
    checkout.pay(&user, 2_000).await?;

    Ok(Redirect::back())
}
```

## The context

Every request and console command runs in its own context: a Tokio task-local value holding the application plus the values that belong to that request or command. `laravel::config`, `laravel::url::route`, and `laravel::resolve` read it, so a function deep in your code needs no application argument:

```rust
pub fn profile_url(user: &User) -> laravel::Result<String> {
    laravel::url::route(users::show, user.id)
}
```

Queued jobs, queued listeners, scheduled tasks, and tests that take an `Application` argument each run in a context of their own.

Add values — a middleware is a good place, since every log line in the context then carries them:

```rust
#[middleware]
pub async fn identify_tenant(request: Request, next: Next) -> Response {
    let tenant = request.host().split('.').next().unwrap_or_default().to_owned();

    laravel::context::add("tenant", tenant);

    next.run(request).await
}
```

| Call | Does |
|---|---|
| `context::add("tenant", value)` | Adds a value; adding the same key again replaces it |
| `context::get("tenant")` | Returns `Option<T>` — `None` when the key has no value |
| `context::has("tenant")` | Whether the key has a value |
| `context::forget("tenant")` | Removes the key |
| `context::add_hidden("plan", value)` | Adds a value kept out of the logs |
| `context::get_hidden("plan")` | Reads a hidden value |
| `context::forget_hidden("plan")` | Removes a hidden value |

When the request ends, Laravel removes the values you added. A queued job starts with the values of the code that dispatched it, and a failure is reported with those values plus the ones the job added.

## Memoizing with once

`#[laravel::once]` runs a function's body once per request; later calls get a clone of the first result. It runs once even when several callers ask at the same time, and the result is only remembered for the current request. `once` remembers an error like any other result, so a failed query isn't retried until the next request.

```rust
#[laravel::once]
pub async fn user_count() -> laravel::Result<u64> {
    User::query().count().await
}
```

Each caller gets a clone, so the value must implement `Clone`. When it doesn't, or when it's large, return an `Arc` so every caller shares the one value:

```rust
#[laravel::once]
pub async fn sales_report() -> laravel::Result<Arc<SalesReport>> {
    Ok(Arc::new(SalesReport::build().await?))
}
```

With arguments, `once` remembers a separate result per set of arguments — `find_user(1)` twice queries once, `find_user(2)` runs its own query. Arguments must be owned and implement `Hash`.

To memoize mid-function, call `laravel::once` with a closure, or `laravel::once_for` with a key and a closure that receives it:

```rust
pub async fn find_user(id: i64) -> laravel::Result<Option<User>> {
    laravel::once_for(id, async |id| User::find(id).await).await
}
```

The closure can't capture variables, so pass whatever the value depends on as the key.

## Finish callbacks

Since 0.4.0 `context::on_finish` registers async cleanup (or a flush of buffered work) that runs
when the current request, command, queued job, scheduled task, background task, or streamed
response producer finishes — even if the handler returns an error:

```rust
use std::path::PathBuf;

use laravel::context;

pub async fn import_contacts(working_dir: PathBuf) -> laravel::Result<()> {
    context::on_finish(async move || {
        tokio::fs::remove_dir_all(&working_dir).await?;

        Ok(())
    });

    // Read and import the contacts...

    Ok(())
}
```

Callbacks run in registration order within the same context; a failing or panicking callback is
reported and the remaining callbacks still run without affecting the response or exit code. For
HTTP requests they run before the response is sent — spawn a background task instead if they
shouldn't delay it. `context::on_finish_for(key, ..)` keeps only one pending callback per key
(calling it again with the same key replaces the earlier one in place), for code that runs
repeatedly in one request or job.

## Spawned tasks

```rust
use laravel::db;
use laravel::task;

let handle = task::spawn(async { db::table("orders").count().await });

let users = db::table("users").count().await?;
let orders = handle.await??;
```

`task::spawn` starts the future as an independent task that may run on another worker thread, and carries the current context and tracing span into it. A task must own its data, so capture values with `async move`. Awaiting the handle fails if the task panicked; when the output is itself a `Result`, `??` unwraps both layers. Spawned task errors are not reported automatically.

Dropping the handle does not cancel the task — it keeps running, and server shutdown will not wait for it. `task::background` is the form graceful shutdown waits for. Because the context is shared, `once` still computes each value only once, and the task's log lines carry the values you added.

Guides: <https://laravel.com/rust/docs/container> ·
<https://laravel.com/rust/docs/context>
