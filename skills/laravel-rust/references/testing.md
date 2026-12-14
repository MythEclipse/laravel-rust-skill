> Verified against the laravel-rust 0.3.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-14 — re-verify before relying on signatures if the project pins a different 0.3.x.

# Testing

Official guide: `testing`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Binding a socket or starting a server in a test. ✅ `app.get("/")` runs the full middleware, routing, and handler stack in-process.
- ❌ Calling `app.get(..)` without the traits in scope. ✅ `use laravel::testing::prelude::*;` — they are trait methods.
- ❌ Two `Application` arguments on one test. ✅ Exactly one; the guide marks two as deliberately failing to compile.
- ❌ Assuming a test with no `Application` argument has an app. ✅ It runs without one; add the argument or `#[laravel::test(app = create)]`.
- ❌ `sleep` for time-dependent behaviour. ✅ `app.travel(25.hours())` — each test has an isolated clock.
- ❌ `ZonedDateTime::now()` / `SystemTime::now()` in app code. ✅ `laravel::now()`, so tests can control it.
- ❌ `let _ = mail::fake();`. ✅ Bind the guard — it stays active until dropped.
- ❌ Reading stdout for `console.success`. ✅ Status messages go to stderr; use `assert_error_output_contains`.
- ❌ Hand-rolled `serde_json::json!`. ✅ The testing prelude exports `json!`.

## Writing tests

```rust
use laravel::testing::prelude::*;

#[laravel::test]
async fn the_application_returns_a_successful_response(app: Application) {
    app.get("/").await.assert_ok();
}
```

`laravel::testing::prelude` is the app prelude plus the test client traits on `Application` and
the `json!` macro. `#[laravel::test]` runs sync or async tests; async ones use a current-thread
Tokio runtime. `#[should_panic]`, `#[ignore]`, and return values behave as in ordinary Rust tests.

```shell
cargo test
cargo test invitations
cargo nextest run
```

Tests run in parallel, each with an isolated application and (with `refresh_database`) an isolated
database.

## Configuring tests

`app::testing::create` lives in `src/testing.rs`:

```rust
pub fn create() -> Application {
    configure().create()
}

pub fn configure() -> ApplicationBuilder {
    crate::configure()
        .for_testing(env!("CARGO_MANIFEST_DIR"))
        .with_envs([
            ("APP_ENV", "testing"),
            ("APP_DEBUG", "true"),
            ("BCRYPT_ROUNDS", "4"),
            ("CACHE_STORE", "memory"),
            ("FEATURE_STORE", "memory"),
            ("MAIL_MAILER", "log"),
            ("QUEUE_CONNECTION", "sync"),
            ("SESSION_DRIVER", "memory"),
            ("WORKFLOW_STORE", "memory"),
        ])
        .refresh_database()
}
```

`for_testing` loads `.env` (shell variables win), sets `APP_ENV=testing`, and fills in a fresh
`APP_KEY` when one is missing — so CI without a `.env` still runs. Anything not overridden in
`with_envs` takes effect from `.env`. Remove a line to let `.env` win (e.g. to test against Redis).
In the `testing` environment every job goes to the default queue connection, so queued work runs.
A `.env.testing` file is also supported.

## Making requests

```rust
app.get("/posts").await.assert_ok().assert_see("Posts");
app.post("/users").json(json!({ "name": "Taylor" })).await.assert_created();
app.put("/posts/1").form([("title", "Hello")]).await.assert_redirect();
app.patch("/posts/1").form([("title", "Hi")]).await.assert_redirect();
app.delete("/posts/1").await.assert_no_content();
```

Requests target `APP_URL` from `127.0.0.1` and are marked same-origin, so CSRF allows them.

| Builder | Does |
|---|---|
| `.header(name, value)` | Custom header |
| `.token("..")` | `Authorization: Bearer ..` |
| `.with_ip([203, 0, 113, 7])` | Simulate a source IP (proxies, rate limits) |
| `.form([(k, v)])` | Browser form post — validation failures redirect back |
| `.json(value)` | JSON body with `Accept: application/json` |
| `.file(field, name, contents)` | Upload a file |
| `.cookie(k, v)`, `.session(..)` | Cookies and session state |
| `.acting_as(&user)` | Authenticated request |
| `.follow_redirects()` | Follow each `GET` redirect carrying cookies; stops at another site |

`app.travel(25.hours())`, `travel_to(time)`, `freeze_time()`, `freeze_second()`, `travel_back()`.

## Assertions

### Status

`assert_status(code)`, `assert_ok()`, `assert_created()`, `assert_accepted()`, `assert_no_content()`,
`assert_successful()`, `assert_client_error()`, `assert_server_error()`, `assert_bad_request()`,
`assert_unauthorized()`, `assert_forbidden()`, `assert_not_found()`, `assert_unprocessable()`,
`assert_too_many_requests()`, `assert_internal_server_error()`.

### Redirects

| Method | Asserts |
|---|---|
| `assert_redirect()`, `assert_found()`, `assert_moved_permanently()` | Any redirect, `302`, `301` |
| `assert_redirect_to(path)` | Redirect to a path or URL |
| `assert_redirect_contains(text)` | Redirect URL contains text |
| `assert_redirect_to_route(handler, params)` | Redirect to a handler's route |
| `assert_redirect_to_signed_route(handler, params)` | Redirect to a signed route |

### Content

| Method | Asserts |
|---|---|
| `assert_see(text)`, `assert_dont_see(text)` | Body contains / lacks text (plain or HTML-escaped) |
| `assert_see_in_order(&[..])` | Each string appears in sequence |
| `assert_see_html(markup)`, `assert_dont_see_html(markup)` | Raw markup verbatim |

### Validation

`assert_invalid(&[..])`, `assert_valid(&[..])`, `assert_invalid_messages(&[(field, text)])`,
`assert_invalid_in(field, &[..])` — these work for JSON `422` responses **and** session-flashed web
errors alike.

### Auth state

`assert_authenticated()`, `assert_authenticated_as(&user)`, `assert_guest()`.

### JSON

```rust
app.get("/api/users").await.assert_ok().assert_json(json!({ "data": [] }));
```

`assert_json`, `assert_json_path`, `assert_json_missing`, `assert_json_count`, and fluent
`assert_json(...).at("data.0", ..)` style chains. `response.json()` returns a
`serde_json::Value` when you need to inspect directly.

## Database

```rust
app.post("/imports/7/cancel").await.assert_redirect();

app.assert_database_has("imports", json!({ "id": 7, "status": "failed" })).await;
app.assert_database_missing("imports", json!({ "id": 7, "failed_at": null })).await;
app.assert_database_empty("import_chunks").await;
```

| Assertion | Asserts |
|---|---|
| `assert_database_has(table, columns)` | A row has all given values |
| `assert_database_missing(table, columns)` | No row has all given values |
| `assert_database_count(table, n)` | Exactly `n` rows |
| `assert_database_empty(table)` | No rows |
| `assert_model_exists(&model)` / `assert_model_missing(&model)` | A row with the model's key exists / doesn't |

`null` matches SQL NULL. Write dates in the database's own text format (PostgreSQL
`2026-10-23 12:00:00+00`). `refresh_database()` gives each test a clean database;
`seed(..)` runs seeders.

## Fakes

Each returns a guard that must be bound:

```rust
let mail = mail::fake();
let queue = queue::fake();
let storage = storage::fake();
let events = event::fake();
let notifications = notification::fake();
let http = client::fake();
let processes = process::fake();
let features = feature::fake();
let broadcasts = broadcast::fake();
let sms = sms::fake();
```

Then assert on what was recorded (`mail.assert_sent(..)`, `queue.assert_pushed(..)`,
`storage.assert_exists(..)`, and so on) — see each subsystem's testing section.

## Swapping services

```rust
app.swap::<Stripe>(FakeStripe::default());
```

Replaces a container service for the test. `app.listener::<Event>(..)` runs a single listener;
`app.without_events(async { .. })` mutes model events.

## Console commands

```rust
app.command("newsletter:send --queue=high")
    .await
    .assert_successful()
    .assert_error_output_contains("Sent.");
```

Status messages (`console.success`, `info`, `warn`, `error`, `step`) write to **stderr**; `line`
and `table` write to stdout. Assertions: `assert_successful()`, `assert_output_contains`,
`assert_error_output_contains`, `assert_output_missing`, `assert_error_output_missing`,
`assert_no_output`. Simulate input with `expects_question(..)`, `expects_confirmation(..)` before
awaiting.

Guides: <https://laravel.com/rust/docs/testing>
