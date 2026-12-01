> Verified against docs.rs/laravel-rust/0.1.1 on 2026-12-01 — re-verify before
> relying on signatures if the project pins a newer 0.1.x.

# Routing & HTTP

Modules: `routing`, `http` (+ `http::middleware`, `http::client`), `errors`, `rate_limit`, `url`, `cookie`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ String-building URLs to routes. ✅ `url::route(handler, params)` finds the route by its handler and fills parameters; handlers redirect with `Redirect::route(home, ())`.
- ❌ Splitting the URI to read params. ✅ Typed extractor `Params<u64>`, plus `RouteModel` and `Bound` to load models from route params.
- ❌ Checking `status()` manually on every outgoing call. ✅ `.ensure_successful()` — without it, awaiting returns the `Response` with the body already read whatever the status; with it, a failed request returns `client::Error`, which `?` converts into `laravel::Error`.
- ❌ Hand-rolled retry loops. ✅ `.retry(3, 100.milliseconds())` on the pending request.
- ❌ Using the `rate_limit` module to throttle requests to a route. ✅ The `Throttle` middleware limits requests; `rate_limit::attempt` counts attempts of your own code (failed logins, messages per minute).
- ❌ Counting attempts you don't need to. ✅ `attempt` when every call counts; `check`/`hit`/`clear` when you count only some (e.g. failed logins).
- ❌ Assuming cookies travel in clear text everywhere. ✅ On `web`-group routes, `EncryptCookies` encrypts every cookie you send and decrypts what the browser returns.
- ❌ Tamperable params on unsigned links. ✅ `signed_route` / `temporary_signed_route`, verified with the `ValidateSignature` middleware.
- Error rendering is fixed by the framework: JSON requests get a JSON response, others an error page; an `errors/404` view beats an `errors/4xx` class view; headers returned with an error (e.g. `RETRY_AFTER`) stay on the response.

## API surface

`routing` — `Router` registers routes, groups, and resources (`route.get("/users/{user}", show)`; groups via `routing.web(web)` in `with_routing`). Handlers read typed params with `Params<T>`, load models with `RouteModel` and `Bound`.

`http` — a handler takes `Request` or extractors such as `Json`; it returns anything `IntoResponse`: a string, `Json`, `Redirect`, `Download`, a `Streamed` body, or a built `Response`. `Request` offers `.path()`, `.cookie(name)`, `.parse::<T>()`. `Response` offers `.with_cookie`, `.without_cookie`. `Middleware` runs around handlers; `MiddlewareConfig` holds global middleware and route groups; `#[middleware]` attribute available. `http::middleware` ships `TrustHosts`, `TrimStrings`, `PreventRequestForgery`, `Throttle`, `ValidateSignature`, `CacheHeaders`, `LimitBody`, `LimitUploads`, `Timeout`.

`http::client` — verb helpers `get`, `head`, `post`, `put`, `patch`, `delete`, `request` (any method), `base_url` (reusable relative URLs); each sends through the application's `Client`. `PendingRequest` chains options: `.token`, `.accept_json`, `.json`, `.ensure_successful`, `.retry`, `.attach` (multipart `Attachment`), `.stream` (`StreamedResponse`). Awaiting returns `Response` with the body pre-read. Test fakes: `fake`, `response`, `sequence`, `failed_connection`, type `HttpFake`. Failures: `Error` enum, `ConnectionError`, `DecodeError`, `InvalidRequest`.

`errors` — configure the handler with `Errors`; give error types a status with the `#[derive(Status)]`; raise with `abort(status)` / `abort_with`. With `APP_DEBUG` on, failures render a debug page with the error, its type and location, the route, and the request; a panic in a handler renders as a `500` like a returned failure.

`rate_limit` — `rate_limit::attempt(key, Limit)` counts an attempt and returns whether it was within the `Limit`; `check`, `hit`, `clear` split the same work. `Limit::per_minute`, `Limit::per_hour`. Counts live in the default cache store; needs a store with `compare_and_swap` (memory, database, Redis).

`url` — `route`, `to` (path), `signed_route`, `temporary_signed_route`, `vendor_asset("billing", "app.css")`.

`cookie` — read via `Request::cookie(name)`, send via `Response::with_cookie` as a `("name", "value")` pair or a `Cookie` with attributes (`Cookie::new("remember", "1").max_age(30.days())`), remove with `.without_cookie`.

## Worked example

Routes with a typed param:

```rust
use laravel::routing::{Params, Router};

async fn show(Params(id): Params<u64>) -> String {
    format!("User {id}")
}

pub fn routes(route: &mut Router) {
    route.get("/users/{user}", show);
}
```

https://docs.rs/laravel-rust/0.1.1/laravel/routing/index.html

Handler returning JSON:

```rust
use laravel::http::{Json, Request};
use serde_json::{Value, json};

pub async fn show(request: Request) -> Json<Value> {
    Json(json!({ "path": request.path() }))
}
```

https://docs.rs/laravel-rust/0.1.1/laravel/http/index.html

Outgoing HTTP client:

```rust
use laravel::http::client;
use laravel::time::ToSpan;

let user: User = client::get("https://api.github.com/user")
    .token(token)
    .accept_json()
    .ensure_successful()
    .await?
    .json()?;

client::post("https://example.com/users")
    .json(serde_json::json!({ "name": "Taylor" }))
    .retry(3, 100.milliseconds())
    .await?;
```

https://docs.rs/laravel-rust/0.1.1/laravel/http/client/index.html

Rate-limiting a user's messages:

```no_run
use laravel::rate_limit::{self, Limit};

# async fn send(user_id: u64) -> laravel::Result<()> {
let quota = rate_limit::attempt(&format!("messages:{user_id}"), Limit::per_minute(5)).await??;
# Ok(()) }
```

https://docs.rs/laravel-rust/0.1.1/laravel/rate_limit/index.html

URL generation:

```no_run
# async fn show() {}
# async fn unsubscribe() {}
# fn example() -> laravel::Result<()> {
use laravel::time::ToSpan;

laravel::url::route(show, 1)?; // http://localhost/users/1...
laravel::url::to("/about"); // http://localhost/about...
laravel::url::signed_route(unsubscribe, 1)?;
laravel::url::temporary_signed_route(unsubscribe, 1.day(), 1)?;
laravel::url::vendor_asset("billing", "app.css");
# Ok(())
# }
```

https://docs.rs/laravel-rust/0.1.1/laravel/url/index.html

Cookies:

```no_run
use laravel::http::{Request, Response};
use laravel::cookie::Cookie;
use laravel::time::ToSpan;

async fn toggle_theme(request: Request) -> Response {
    let theme = match request.cookie("theme").as_deref() {
        Some("dark") => "light",
        _ => "dark",
    };

    Response::new(theme)
        .with_cookie(("theme", theme))
        .with_cookie(Cookie::new("remember", "1").max_age(30.days()))
        .without_cookie("tour")
}
```

https://docs.rs/laravel-rust/0.1.1/laravel/cookie/index.html

## Configuration

- `APP_DEBUG` — enables the errors debug page (failures only; expected outcomes like `404` render as usual).
- `rate_limit` needs a cache store with `compare_and_swap` — the memory, database, and Redis stores qualify.
- Per-route request limits: `Throttle` middleware; signed URLs verified by `ValidateSignature`; cookie encryption applies on the `web` group.
- No crate feature flags documented on these pages.
