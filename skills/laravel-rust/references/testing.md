> Verified against the laravel-rust 0.7.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-29 — re-verify before relying on signatures if the project pins a different 0.7.x.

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
- ❌ Asserting fixed auto-increment IDs like `1`. ✅ Rollbacks don't reset sequences, so assert the IDs your app returned.
- ❌ `CREATE TABLE` inside a test. ✅ Migrations only — on MySQL that statement commits the transaction.
- ❌ Sharing one booted `Application` across tests. ✅ A `create()` helper per test, so sessions, caches, clocks, and fakes stay isolated.
- ❌ Expecting a self-started queue worker to see test rows. ✅ A test's writes aren't visible to other processes.

## Writing tests

```rust
use laravel::testing::prelude::*;

#[laravel::test]
async fn the_application_returns_a_successful_response(app: Application) {
    app.get("/").await.assert_ok();
}
```

Keep `#[laravel::test]` tests that boot an application in `tests/*.rs`, not in a
`#[cfg(test)] mod tests` block inside `src/`. The attribute expands to `app::testing::...` using
the library crate name, which is not in scope inside the library's own unit-test module (the
compiler reports `could not find app in imported crates`). Plain unit tests that need no app can
stay in `src/` as ordinary `#[test]` functions.

`laravel::testing::prelude` is the app prelude plus the test client traits on `Application` and
the `json!` macro. `#[laravel::test]` runs sync or async tests; async ones use a current-thread
Tokio runtime. `#[should_panic]`, `#[ignore]`, and return values behave as in ordinary Rust tests.

A test's parameters declare what it needs, so a test with no parameters is a lightweight unit test
that never boots an application:

```rust
#[laravel::test]
fn titles_become_slugs() {
    assert_eq!("Laravel Is Here!".slug(), "laravel-is-here");
}
```

An `Application` argument gives the test a fresh application, and the whole test runs inside it, so
`crypt::encrypt_string` or `laravel::config()` work directly. Name the argument `_app` when you
only need those functions:

```rust
#[laravel::test]
fn secrets_can_be_decrypted(_app: Application) -> laravel::Result<()> {
    let payload = crypt::encrypt_string("secret")?;

    assert_eq!(crypt::decrypt_string(&payload)?, "secret");

    Ok(())
}
```

A test may be `async` and return a `Result` so you can use `?`. Each test runs with isolated
services, clock, and memoized values so concurrent tests never interfere.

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
use laravel::foundation::ApplicationBuilder;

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
            ("BROADCAST_CONNECTION", "discard"),
            ("CACHE_STORE", "memory"),
            ("FEATURE_STORE", "memory"),
            ("INERTIA_SSR", "false"),
            ("MAIL_MAILER", "log"),
            ("OTEL_SDK_DISABLED", "true"),
            ("QUEUE_CONNECTION", "sync"),
            ("SESSION_DRIVER", "memory"),
            ("SMS_SENDER", "log"),
            ("WORKFLOW_STORE", "memory"),
        ])
        .refresh_database()
}
```

`for_testing` loads `.env` (shell variables win), sets `APP_ENV=testing`, and fills in a fresh
`APP_KEY` when one is missing — so CI without a `.env` still runs. Anything not overridden in
`with_envs` takes effect from `.env` (`DATABASE_URL`, your API keys). Remove a line to let `.env`
win (e.g. to test against Redis). A `.env.testing` file is read **instead of** `.env` when it
exists, with the `src/testing.rs` overrides still applied on top.

In the `testing` environment every job goes to the default queue connection, even one that names
its own connection, so queued work runs during the test.

### Per-test overrides

To override variables for only some tests, write a function starting from
`app::testing::configure()` and name it in the attribute:

```rust
fn app_in_euros() -> Application {
    app::testing::configure().with_env("BILLING_CURRENCY", "eur").create()
}

#[laravel::test(app = app_in_euros)]
async fn prices_are_shown_in_euros(app: Application) {
    app.get("/pricing").await.assert_see("€");
}
```

A test that names a factory still runs inside its application when it takes no argument, so it may
leave the argument out when it only calls functions like `laravel::config()`.

## Making requests

```rust
app.get("/posts").await.assert_ok().assert_see("Posts");
app.post("/users").json(json!({ "name": "Taylor" })).await.assert_created();
app.put("/posts/1").form([("title", "Hello")]).await.assert_redirect();
app.patch("/posts/1").form([("title", "Hi")]).await.assert_redirect();
app.delete("/posts/1").await.assert_no_content();
```

Requests target the host in `APP_URL` from `127.0.0.1` and are marked same-origin, so CSRF allows
them.

| Builder | Does |
|---|---|
| `.header(name, value)` | Custom header |
| `.token("..")` | `Authorization` header with a bearer token |
| `.with_ip([203, 0, 113, 7])` | Simulate a source IP (proxies, rate limits) |
| `.form([(k, v)])` | Browser form post — validation failures redirect back |
| `.json(value)` | JSON body with `Accept: application/json` |
| `.body(raw)` | Raw request body verbatim, e.g. a signed webhook payload |
| `.attach(field, Attachment)` | Multipart upload; combines with `.form` fields |
| `.cookie(k, v)` | Plain-text cookie; Laravel encrypts it for you |
| `.with_cookies_from(&response)` | Carry a prior response's cookie jar (session included) |
| `.with_session(json!(..))` | Seed session data before the request |
| `.acting_as(&user)` | Authenticated request |
| `.from("/sign-up")` | Sets `Referer`, so redirect-back has a target |
| `.follow_redirects()` | Follow each `GET` redirect carrying cookies; stops at another site |

`.form([(k, v)])` goes through `serde_urlencoded`: scalar fields only. An input struct with a
`Vec<u64>` field (checkbox ids, tag ids) must be posted with `.json(json!({ "label_ids": [id] }))`.
That is also what Inertia sends from the browser, so the JSON path is the realistic one.

A validation failure needs a `Referer` to redirect back to: `assert_redirect_back_with_errors`
panics with "the request didn't say which page it came from" unless the request carries
`.from("/the/form")`. Also, `.json(..)` sends `Accept: application/json`, so a failing validation
answers `422` rather than redirecting back — use `.form([..])` (or assert `422` for JSON).

Inertia assertions take values by value (`equals(path, value)`), so passing a struct's `String`
field like `.equals("author.username", user.username)` moves it and the next `user` borrow fails
to compile. Pass `.clone()` or `.as_str()` instead.

Uploads use `Attachment` from `laravel::http::client`. `Attachment::from_path` reads relative to the
application base path; `Attachment::from_data(bytes, name)` covers inline bytes;
`Attachment::fake(name, kilobytes)` and `Attachment::fake_image(name, width, height)` avoid fixture
files. Because `Attachment::fake` fills zero bytes, `image`/`mimes` rules reject it.

```rust
app.post("/avatar")
    .attach("avatar", Attachment::fake_image("taylor.png", 640, 480))
    .form([("name", "Taylor")])
    .await
    .assert_ok();
```

`app.travel(25.hours())`, `travel_to(time)`, `freeze_time()`, `freeze_second()`, `travel_back()`.

### Redirecting back

A failing form redirects back carrying errors and flashed input. `from` sets the origin page:

```rust
app.post("/sign-up")
    .from("/sign-up")
    .form([("name", "Taylor"), ("email", "taylor"), ("password", "secret123")])
    .await
    .assert_redirect_back_with_errors(&["email"])
    .assert_session_has_input("email", "taylor")
    .assert_session_missing_input("password");
```

`assert_redirect_back` checks only the redirect; `assert_redirect_back_without_errors` also checks
that no validation errors were flashed. `assert_session_has_input` reads the old input that the next
page sees with `request.old`, and password fields are never flashed.

## Assertions

Every assertion borrows and returns the response so checks chain.

### Status

`assert_status(code)` (number or `StatusCode`), `assert_ok()`, `assert_created()`,
`assert_accepted()`, `assert_no_content()`, `assert_successful()`, `assert_client_error()`,
`assert_server_error()`, `assert_bad_request()`, `assert_unauthorized()`, `assert_forbidden()`,
`assert_not_found()`, `assert_unprocessable()`, `assert_too_many_requests()`,
`assert_internal_server_error()`.

### Redirects

| Method | Asserts |
|---|---|
| `assert_redirect()`, `assert_found()`, `assert_moved_permanently()` | Any redirect, `302`, `301` |
| `assert_redirect_to(path)` | Redirect to a path or URL |
| `assert_redirect_contains(text)` | Redirect URL contains text |
| `assert_redirect_to_route(handler, params)` | Redirect to a handler's route |
| `assert_redirect_to_signed_route(handler, params)` | Redirect to a signed route |
| `assert_redirect_back()` | Redirect to the page the request came `from` |
| `assert_redirect_back_with_errors(&[..])` | Redirect back **and** those fields failed |
| `assert_redirect_back_without_errors()` | Redirect back with no validation errors |

```rust
app.post("/posts").form([("title", "Hello")]).await.assert_redirect_to_route(posts::index, ());
app.post("/orders").form([("plan", "pro")]).await.assert_redirect_to_route(orders::show, &order);
app.post("/invitations")
    .form([("email", "abigail@laravel.com")])
    .await
    .assert_redirect_to_signed_route(invitations::accept, &invitation);
```

### Headers and downloads

```rust
app.get("/api/posts")
    .await
    .assert_header("x-request-id", "req_123")
    .assert_header_contains("cache-control", "no-store")
    .assert_header_present("etag")
    .assert_header_missing("x-powered-by");

let response = app.get("/invoices/1/download").await;

response.assert_ok().assert_download("invoice-1.pdf");

assert!(response.bytes().starts_with(b"%PDF-"));
```

| Method | Asserts |
|---|---|
| `assert_header(name, value)` | A header's exact value |
| `assert_header_contains(name, text)` | A substring of any of the header's values |
| `assert_header_present(name)`, `assert_header_missing(name)` | Presence / absence |
| `assert_download(name)` | The response downloads a file with that filename |

### Content

| Method | Asserts |
|---|---|
| `assert_see(text)`, `assert_dont_see(text)` | Body contains / lacks text (plain or HTML-escaped) |
| `assert_see_in_order(&[..])` | Each string appears in sequence |
| `assert_see_text(text)`, `assert_dont_see_text(text)` | Rendered text contains / lacks text, ignoring tags, decoding entities, collapsing whitespace (0.4.0; tags are removed first, so use `assert_dont_see_html` for markup) |
| `assert_see_text_in_order(&[..])` | Each string appears in the rendered text in sequence (0.4.0) |
| `assert_see_html(markup)`, `assert_dont_see_html(markup)` | Raw markup verbatim |

### Validation

`assert_invalid(&[..])`, `assert_valid(&[..])`, `assert_invalid_messages(&[(field, text)])`,
`assert_invalid_in(form, &[..])` — these work for JSON `422` responses **and** session-flashed web
errors alike. `assert_invalid_in` targets one of several named forms on a page.

### Auth state

`assert_authenticated()`, `assert_authenticated_as(&user)`, `assert_guest()`.

### Cookies and sessions

Each request starts with an empty cookie jar. `with_cookies_from(&first)` carries the session
cookie into the next request:

```rust
let first = app.post("/settings/theme").form([("theme", "dark")]).await;

app.get("/settings").with_cookies_from(&first).await.assert_see("Dark theme");
```

```rust
app.post("/checkout")
    .with_session(json!({ "coupon": "WELCOME10" }))
    .await
    .assert_redirect_to("/orders")
    .assert_session_has("status", "Order placed!")
    .assert_session_missing("coupon");
```

| Method | Asserts |
|---|---|
| `assert_session_has(key, value)` | Session (or flash) value at a key |
| `assert_session_missing(key)` | Key absent |
| `assert_session_present(key)` | Key exists, any value |
| `assert_session_where(key, \|v: T\| ..)` | Deserialized value passes the closure |
| `assert_session_has_input(key, value)` / `assert_session_missing_input(key)` | Flashed old input |

Session keys support dot notation (`settings.theme`), and the helpers apply only to routes running
the session middleware (the `web` group).

Cookies: `.cookie(name, value)` sends a plain-text value (Laravel encrypts it, so the handler sees
it whether or not `EncryptCookies` runs). On the response, `assert_cookie(name, value)` compares
decrypted values, `assert_cookie_expired(name)` catches removals, and
`assert_cookie_present`/`assert_cookie_missing` check presence.

```rust
app.post("/theme").form([("theme", "dark")]).await.assert_cookie("theme", "dark");
app.post("/tour/dismiss").await.assert_cookie_expired("tour");
```

### Views

A response that rendered a view records its name and template data:

```rust
app.get("/users")
    .await
    .assert_view_is("users.index")
    .assert_view_has("users.0.name", "Taylor");
```

### Inertia

`assert_inertia()` returns a page assertion object for the component, props, and flash data:

```rust
app.get("/users/1")
    .await
    .assert_inertia()
    .component("Users/Show")
    .has("user")
    .equals("user.name", "Taylor")
    .missing("user.password");
```

| Assertion | Asserts |
|---|---|
| `component(name)`, `url(url)`, `version(version)` | The page's component, URL, or asset version |
| `has(path)`, `missing(path)`, `has_any(&[..])` | A prop exists / doesn't / at least one does |
| `equals(path, value)` | A prop's value (objects match regardless of key order) |
| `satisfies(path, \|v: T\| ..)` | The prop deserializes as `T` and passes the closure |
| `contains(path, item)` | A list item or object value equals `item` in full |
| `has_count(path, n)`, `has_count_in(path, 1..=3)` | Items in a list or object prop |
| `deferred(group, &[..])` | The props deferred in a group |
| `flash(path, value)`, `has_flash(path)`, `missing_flash(path)` | Flash data |
| `scope(path, ..)`, `first(path, ..)`, `each(path, ..)` | Nested objects and list items |

`component(..)` also verifies the page file exists under `resources/js/pages`, so a misspelling
fails the test. Prop paths support dot notation (`user.name`, `users.0.name`). A scoped closure
fails if any prop inside the scope goes unasserted; end it with `etc()` to allow the rest:

```rust
app.get("/posts")
    .await
    .assert_inertia()
    .has_count("posts", 2)
    .first("posts", |post| {
        post.equals("title", "Hello")
            .satisfies("views", |views: u64| views > 10)
            .scope("author", |author| author.equals("name", "Taylor").etc())
    })
    .each("posts", |post| post.has("id").missing("author.email").etc());
```

Partial reloads reuse the original request's headers, cookies, and authenticated user:

```rust
let page = app.get("/posts/1").await.assert_inertia();

page.missing("reviews");

page.reload_only(&["reviews"]).await.has_count("reviews", 3);
page.reload_except(&["reviews"]).await.has("post").missing("reviews");
page.reload().await.has("post");
```

Deferred props load on demand, mirroring the browser's follow-up requests:

```rust
let page = app.get("/dashboard").await.assert_inertia();

page.missing("stats").deferred("default", &["stats"]);

page.load_deferred_props().await.has("stats.visits");
page.load_deferred_groups(&["sidebar"]).await.has("teams");
```

### Head metadata

`assert_head()` reads either an HTML view's `<head>` or an Inertia page's `head` prop:

```rust
app.get("/products/1")
    .await
    .assert_head()
    .title("Trail Running Shoes · Laravel")
    .meta("og:title", "Trail Running Shoes · Laravel")
    .link("canonical", "http://localhost/products/1")
    .schema("Product")
    .missing("robots");
```

| Assertion | Checks |
|---|---|
| `title(text)` | A single `<title>` with that text |
| `meta(name, content)` | A `<meta>` by `name` or `property` with that content |
| `link(rel, href)` | A `<link>` with that `rel` and URL |
| `schema(type)` | A JSON-LD schema with that `@type` |
| `has(key)`, `missing(key)` | A tag matching the key exists / is absent |

A partial reload omits the `head` prop, so assert `missing("head")` after reloading.

### Errors

A response rendered for an error retains the original error, so you assert on the type instead of
matching HTML:

```rust
app.post("/checkout").await.assert_payment_required().assert_error::<PaymentFailed>();

app.post("/checkout")
    .await
    .assert_error_where(|error: &PaymentFailed| error.reason == "insufficient funds");
```

`assert_reported::<E>()` verifies an error of type `E` was reported (by failing the request or via
`laravel::report`), `assert_not_reported::<E>()` that none was, and `assert_nothing_reported()` that
nothing at all was reported.

### JSON

`assert_json` is a **partial** match from the root: extra object keys and trailing array items are
ignored, array elements compare in order from index `0`. Failures name the first mismatched path
(`data.1.name`).

```rust
app.get("/api/users")
    .await
    .assert_ok()
    .assert_json(json!({ "data": [{ "name": "Taylor" }, { "name": "Abigail" }] }));
```

| Method | Asserts |
|---|---|
| `assert_json(value)` | Partial match from the root |
| `assert_json_path(path, value)` | One value by dot notation (`data.0.name`) |
| `assert_json_path_where(path, \|v: T\| ..)` | A deserialized value passes the closure |
| `assert_json_missing_path(path)` | The path is absent |
| `assert_json_count(n)`, `assert_json_count_at(path, n)` | Array/object length (root, or at a path) |
| `assert_json_fragment(value)` | The object appears **anywhere** in the payload |
| `assert_json_missing(value)` | The object appears nowhere |
| `assert_json_structure(value)` | Keys and nesting, values unpinned |
| `assert_exact_json_structure(value)` | Same, but extra keys fail |
| `assert_exact_json(value)` | The entire payload, no extra keys or elements |
| `assert_similar_json(value)` | Entire payload, ignoring array ordering |

```rust
app.get("/api/users")
    .await
    .assert_json_path("data.0.name", "Taylor")
    .assert_json_count_at("data", 2)
    .assert_json_path_where("meta.total", |total: u64| total >= 2)
    .assert_json_missing_path("data.0.password");
```

`assert_json_structure` takes arrays of required keys, objects of nested structures, and `"*"` to
validate every array item:

```rust
app.get("/api/users").await.assert_json_structure(json!({
    "data": { "*": ["id", "name", { "team": ["id", "name"] }] },
    "meta": ["total"],
}));
```

#### Fluent JSON assertions

`assert_json_matches` fails when any key in the response goes unchecked unless you opt out with
`etc()` — which is how you catch an API accidentally exposing a new sensitive column:

```rust
app.get("/api/users/1").await.assert_json_matches(|json| {
    json.equals("id", 1)
        .equals("name", "Taylor")
        .missing("password")
        .scope("team", |team| team.has("id").etc())
});
```

| Method | Asserts |
|---|---|
| `has(path)`, `has_any(&[..])`, `missing(path)` | A path has a value / one of them does / none does |
| `equals(path, value)` | The value at a path |
| `satisfies(path, check)` | The value passes your check, read as the closure's argument type |
| `contains(path, item)` | A list item or object value equals `item` in full |
| `has_count(path, n)`, `has_count_in(path, range)` | Items in a list or object |
| `scope(path, ..)`, `first(path, ..)`, `each(path, ..)` | Nested object, first item, or every item |
| `etc()` | Nothing: allows the keys the closure doesn't assert on |

### Inspecting responses directly

Beyond the helpers, read `status()`, `header(name)`, `cookie(name)`, `bytes()`, `text()`, and
`json()` — use `bytes()` for binary downloads, because `text()` replaces invalid UTF-8. Because
each assertion borrows the response, bind it if you also want its cookies or to print the body:

```rust
let response = app.get("/posts").await;

response.assert_ok().assert_see("Posts");

println!("{}", response.text());
```

Cargo suppresses output from passing tests unless you pass `-- --nocapture`.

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

`null` matches SQL NULL, and numbers and booleans match however the database stores them. Write
dates in the database's own text format (PostgreSQL `2026-10-23 12:00:00+00`, MySQL
`2026-10-23 12:00:00`); a failed `assert_database_has` shows the closest rows in that format. For a
non-default connection: `app.assert_database_count("audits", 1).connection("reporting").await`.

Querying a model directly is often cleaner for enums, dates, and computed values:

```rust
let import = Import::find_or_fail(import.id).await?;

assert_eq!(import.status, "failed");
assert!(import.failed_at.is_some());
```

### Refreshing the database

`refresh_database` gives each test a clean database built from your migrations (new applications
include it). It reads `DATABASE_URL` from `.env`/`.env.testing`, or you point it at a test database
in `src/testing.rs`:

```rust
pub fn configure() -> ApplicationBuilder {
    crate::configure()
        .for_testing(env!("CARGO_MANIFEST_DIR"))
        .with_env("DATABASE_URL", "postgres://postgres@127.0.0.1/laravel_test")
        .refresh_database()
}
```

Each test borrows a numbered copy (`laravel_test_1`, …) that no other running test uses, so tests
run in parallel. Laravel creates the copies on PostgreSQL and MySQL, so the database user needs
permission to create databases.

The copies persist between runs, so tests don't re-migrate every time. Laravel rebuilds them when
application code changes (including migrations and schema files); changing only tests doesn't. To
force a rebuild after editing a file a migration reads, touch a source file first:

```shell
touch src/app.rs && cargo test
```

Each test runs in a transaction that never commits, so its changes vanish. Consequences:

- Auto-increment IDs keep counting across tests, because a rollback doesn't reset them.
- Create tables in migrations, not tests — on MySQL `CREATE TABLE` commits the transaction.
- Rows a test writes aren't visible to other processes, such as a worker you started yourself.

Hundreds of migrations make the rebuild slow; squash them into a schema file and Laravel loads
that, then runs only the newer migrations.

### Seeding

Prefer factories for one or two records, so each test shows the data it relies on:

```rust
let user = User::factory().create().await?;

let posts = Post::factory().for_(Post::user, &user).count(3).create().await?;
```

For a larger fixture set, `app.seed(seeders::posts).await` runs a seeder inside the test's
transaction, so its rows disappear afterwards. For rows most tests need, seed each copy once in
`src/testing.rs` with `seed_once(crate::seeders::roles)` — it runs once per copy right after the
migrations, and again only when application code changes. A test may still call `seed` for extra
rows; seeders that already ran for the copy don't run twice.

```rust
fn app_with_posts() -> Application {
    app::testing::configure().seed(app::seeders::posts).create()
}

#[laravel::test(app = app_with_posts)]
async fn the_archive_paginates(app: Application) {
    app.get("/archive?page=2").await.assert_ok();
}
```

Both `seed` and `seed_once` require `refresh_database`, so a test seeder can't write fixtures into a
shared development database.

## Fakes

Every fake but `feature::fake` returns a guard handle that must be bound — it stays active until
dropped. (`feature::fake` pins a value for the rest of the test instead.)

| Fake | Records | Assertions |
|---|---|---|
| `mail::fake()` | Emails with their mailable | `assert_sent::<T>()`, `assert_queued::<T>()`, `assert_sent_where`, `assert_queued_where`, `assert_sent_times`, `assert_queued_times`, `assert_not_sent`, `assert_nothing_sent`, `sent::<T>()`, `queued::<T>()` |
| `queue::fake()` | Dispatched jobs (round-tripped through serialization) | `assert_pushed::<T>()`, `assert_pushed_where`, `assert_pushed_times`, `assert_not_pushed`, `assert_not_pushed_where`, `assert_nothing_pushed` |
| `storage::fake("public")?` | An isolated empty disk replacing any disk | `assert_exists`, `assert_missing`, `assert_contents` |
| `event::fake()` | Dispatched events | `assert_dispatched::<T>()`, `assert_dispatched_where`, `assert_dispatched_times`, `assert_not_dispatched`, `assert_not_dispatched_where`, `assert_nothing_dispatched`, `dispatched::<T>()` |
| `notification::fake()` | Notifications per notifiable and channel | `assert_sent::<T>()`, `assert_sent_to::<T>(&n)`, `assert_sent_to_where`, `assert_sent_where`, `assert_sent_times`, `assert_not_sent`, `assert_not_sent_to`, `assert_nothing_sent`, `sent::<T>()` |
| `client::fake()` | Outgoing HTTP requests, including retries | `.with(pattern, response)`, `assert_sent`, `assert_not_sent`, `assert_sent_count`, `assert_nothing_sent` |
| `process::fake()` | External commands | `.with(pattern, result)`, `.prevent_stray_processes()`, `assert_ran`, `assert_ran_times`, `assert_not_ran`, `assert_ran_in_order`, `assert_ran_where`, `assert_nothing_ran` |
| `feature::fake(flag, value)` | Pins a flag across all scopes | — (`feature::fake_using(flag, \|scope\| ..)` for per-scope values) |
| `broadcast::fake()` | Broadcasts in memory (listeners still run) | `assert_broadcasted`, `assert_broadcasted_where`, `assert_broadcasted_times`, `assert_not_broadcasted`, `assert_nothing_broadcasted`, `broadcast_named(name)` |
| `sms::fake()` | Text messages | `assert_sent_where`, `assert_queued_where`, `assert_sent_times`, `assert_queued_times`, `assert_nothing_sent`, `sent()`, `queued()` |
| `task::fake_sleep()` | Durations passed to `task::sleep`; each sleep returns at once | `slept()` |

```rust
let mail = mail::fake();
let queue = queue::fake().only::<ProcessPodcast>();
let events = event::fake().except::<OrderShipped>();
let storage = storage::fake("public")?;
let http = client::fake();
let processes = process::fake();
let broadcasts = broadcast::fake();
let sms = sms::fake();
let notifications = notification::fake();

feature::fake(features::new_api, true);
feature::fake_using(features::new_api, |user| user.id == 1);
```

Notable details, all from the per-subsystem guides:

- `queue::fake()` records only after commit, respects transactions, and preserves model fields like
  `job.user` without relationships — so predicates need no database access. Unfaked jobs dispatch
  normally.
- `storage::fake(..)` returns a `Result` and isolates each test's files.
- `process::fake()` fakes results with `.with(pattern, result)` — a string, `process::result()`
  (`.output`, `.error_output`, `.exit_code`, `.timed_out()`, `.failed_to_start(kind)`), a
  `process::sequence`, or a closure over `&Invocation`.
- `client::fake()` defaults every request to an empty `200`; `.with` patterns match anywhere in the
  URL with `*` wildcards, in registration order. `client::sequence()` + `.when_empty(..)` scripts
  retries, `client::failed_connection()` simulates `Error::Connection`, and a closure receives
  `&Request`. Third-party SDKs with their own HTTP client bypass this fake.
- `broadcast::fake()` is the one to use for broadcasts: an `event::fake()` records the event without
  broadcasting it.
- The notification fake hides messages from the mail and SMS fakes while active; without it, those
  fakes record notification messages alongside regular ones.
- `feature::fake` beats `Lottery::fix` in HTTP tests, because session garbage collection and
  `ShareFeatures` may consume fixed draws first.

## Swapping services

```rust
let stripe = app.swap(Stripe::fake());

app.post("/checkout").await.assert_redirect();

stripe.assert_charged(2_000);
```

`app.swap` replaces the container service and returns an `Arc<T>` for assertions; swap before
sending any request that resolves it. For a trait contract (`Inject<dyn Geocoder>`), keep your own
`Arc` and use `swap_as`:

```rust
let geocoder = Arc::new(FakeGeocoder::default());

app.swap_as(Arc::clone(&geocoder) as Arc<dyn Geocoder>);

app.get("/stores?address=Chicago").await.assert_ok();

assert_eq!(*geocoder.addresses.lock().unwrap(), ["Chicago"]);
```

`app.listener(handler, event)` runs one listener in isolation (returning any error it produces);
`model::without_events(async { .. })` mutes model events — hooks still run, so derived fields like
slugs are still populated.

## Testing without requests

A test accepting `Application` runs inside the application context, so resolve services with
`app.resolve::<T>()` and call your own functions:

```rust
let cart = app.resolve::<Cart>().await;

assert_eq!(cart.count(), 0);
```

## Time travel

```rust
let invitation = app.post("/invitations").await;
let link = invitation.json()["link"].as_str().unwrap().to_owned();

app.travel(25.hours());

app.get(&link).await.assert_forbidden();
```

`travel` takes a span in any unit (`25.hours()`, `1.month()`); afterwards time stands still until
`travel_back()`. `travel_to(time)` jumps to a specific `ZonedDateTime` or `Timestamp`,
`freeze_time()` stops time, and `freeze_second()` stops at the start of the current second so a
value matches one the database stored to the second. Each test application keeps an isolated clock.

## Console commands

```rust
app.command("newsletter:send --queue=high")
    .await
    .assert_successful()
    .assert_error_output_contains("Sent.");
```

`app.command` splits the string with shell-like quoting without invoking a shell; pass exact
arguments with `app.command_args(["posts:publish", "42", "--force"])`.

Status messages (`console.success`, `info`, `warn`, `error`, `step`, notes, progress) write to
**stderr**; `line` and `table` write to stdout. Assertions: `assert_successful()`, `assert_failed()`,
`assert_exit_code(code)`, `assert_output_contains`, `assert_error_output_contains`,
`assert_output_missing`, `assert_error_output_missing`, `assert_no_output`.

Interactive prompts are scripted before awaiting, in the order the command asks them:

```rust
app.command("user:create")
    .expects_question("What is the user's name?", "Taylor")
    .expects_password("Choose a password", "secret-password")
    .expects_confirmation("Create the user?", true)
    .await
    .assert_successful();
```

`expects_choice` and `expects_multiselect` cover menus, taking the underlying choice values. Once
you script any answer you must script every prompt; an unused expectation, unexpected prompt, or
rejected answer fails the test. Without scripted answers each prompt uses its default. Signal traps
are tested with `.sends_signal(Signal::Interrupt)`. Tests don't wait for a command's background work,
and commands run their real side effects (`key:generate` rewrites `.env`; `serve` can't run in a
test).

## Porting a legacy Vitest suite

When a TypeScript/Node service is migrated to one Laravel Rust crate, port the legacy tests
file-by-file and keep the legacy assertions, adapting only the seam:

- Pure helpers and parsers stay ordinary `#[test]` functions (no app needed).
- Anything calling `laravel::http::client`, `laravel::config`, `url::to`, or a provider that uses
  them panics outside an application context ("can only be used inside the application"). Use
  `#[laravel::test] async fn name(_app: Application)` instead of `#[tokio::test]`.
- Replace `vi.fn()`/injected fetch with a local `TcpListener` HTTP stub (record requests, script
  responses, `Connection: close`); point the code under test at it through a config base URL.
  If a base URL is hardcoded (e.g. `https://api.github.com`), thread the existing config base URL
  through the function instead of trying to mock the network.
- Replace injected `exec` with real child processes, fake shell scripts placed first on `PATH`, and
  temp directories. Never touch the live `/tmp` lock/state paths or real webhooks; strip
  `DISCORD_WEBHOOK_URL`, `DISCORD_ALERT_WEBHOOK_URL`, `PR_AGENT_NOTIFY_URL` and agent API keys.
- Env-mutating tests race other tests in the same binary (cargo runs them in parallel): put all
  env assertions for one feature in a single sequential `#[test]`, restore the previous values,
  and use absolute interpreter paths (`/bin/sh`) elsewhere so PATH mutations cannot break them.
- A shared `tests/common/mod.rs` helper is compiled into every integration-test crate separately,
  so helpers used by only one test file trigger `dead_code` under `cargo clippy --all-targets --
  -D warnings` in CI. Start the helper module with `#![allow(dead_code)]`.
- While sibling test files are still being written by parallel workers, run `cargo test --test
  <your_file>` (it compiles only the lib and that target) and `rustfmt --edition 2024 <files>`;
  a workspace-wide `cargo fmt` fails on half-written untracked files, and `git add -A` would stage
  them. Stage only your own paths.

Framework test API details that differ from Vitest/Node:

- Test client has `get/post/put/patch/delete` only; for OPTIONS/CORS preflight use
  `app.request(laravel::http::Method::OPTIONS, path)`.
- `db::query!` captures locals by name, not named bind args: `let key = ..; db::query!("... WHERE key = {key}")`.
  Model rows: `User::all().await?` (there is no `query!(User)` macro).
- `#[config::section]` functions may take `env: &Env` to read legacy variables; construct an Env
  in unit tests with `[(k, v)].into_iter().collect()` and assert the legacy names (seconds vs
  milliseconds, integer-percent temperature, provider base URL names) from the old config module.
- Google OAuth/allowlist flow: `laravel::auth::social::fake().with(Provider::GOOGLE,
  SocialUser::fake("id").name(..).verified_email(..))`, `.unverified_email(..)` for the rejection
  arm, `.denied(Provider::GOOGLE)` for cancellation; assert the DB user row and redirect.
- Console commands: `app.command("admin:create --email=.. --password=..").await.assert_successful()`.
- Form validation failures redirect back (`302`) without a `Referer`; JSON requests with
  `Accept: application/json` answer `422`.

Guides: <https://laravel.com/rust/docs/testing>
