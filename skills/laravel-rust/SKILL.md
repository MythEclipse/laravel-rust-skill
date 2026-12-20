---
name: laravel-rust
description: "Builds and debugs Rust apps using the laravel-rust crate."
license: MIT
compatibility: Rust 1.99+ (edition 2024); laravel-rust 0.4.x; `database` is optional, but enabling it without sqlite/postgres/mysql is a compile error
metadata:
  author: rizalaslams
  version: "0.3.0"
  category: development
  repository: https://github.com/MythEclipse/laravel-rust-skill
  crate-version: "0.4.0"
  content-verified: "2026-12-19"
  tags: "rust, laravel, axum, sqlx, web-framework"
---

# laravel-rust

Laravel for Rust: a full-stack web framework in the `laravel` crate — routing,
handlers, validation, sessions, database, queues, mail and testing in one crate.
Handlers are Axum handlers; the crate re-exports `axum`.

Content verified against the official guides at <https://laravel.com/rust/docs> on
2026-12-19. Those guides are rendered from the `docs/` folder shipped inside the
published crate, so the same Markdown is available offline at
`~/.cargo/registry/src/*/laravel-rust-0.4.0/docs/` once the crate is fetched.

## Version & Compatibility

- Latest checked: laravel-rust `0.4.0` (the version `laravel new example-app --rust` scaffolds), MSRV Rust `1.99`, edition 2024. `0.3.0` notes below still apply where not superseded.
- `0.4.0` breaking changes (full list in `docs/upgrade.md`): validation choices are arrays (`one_of(["draft", "published"])`, enum variants directly, conditional rules match any array value — compare a whole array with `required_if(ids, json!([1, 2]))`); `#[model]` generates a `load_where` method (rename clashing fields, keep the column with `#[column("load_where")]`); `laravel::str::Ulid` is its own lowercase type (`laravel::str::ulid()`, not `Ulid::new()`); sticky DB connections default to true (`DB_STICKY=false` opts out); scoped nested route bindings between unrelated models answer `500` (add the relationship or `.without_scoped_bindings()`); `RequestGuard::user` takes `&mut Request`; `S3Disk`/`TypesenseEngine` gained fields (use `..S3Disk::from_env(env)` in literals); `first_or_create`/`update_or_create` require a lookup condition at compile time; queue `jobs` index is `(queue, id)`.
- `0.4.0` changes that bite when porting older code: handlers take `laravel::http::Query<T>` (struct must carry `#[laravel::query]`, which itself derives `Deserialize` — drop `Deserialize` from your `#[derive(..)]` or get `E0119`), path params are `laravel::routing::Params as Path`, middleware is an `async fn(Request, Next) -> Response` marked `#[laravel::http::middleware]` and attached per route group via `route.middleware(mw).group(|route| { ... })`, and `req.current_route()` returns `None` in global middleware (attach after routing to read `route.uri()`).
- Laravel for Rust is in **beta**: releases before 1.0 may include breaking changes to APIs and configuration.
- The `0.x` branch on GitHub runs ahead of the published crate; guides there and the **Unreleased** section of `CHANGELOG.md` describe APIs the released crate does not have yet. **Trust the version-matched `docs/` folder inside the crate, not `main`/`0.x`.**
- If the project pins a different `0.4.x` (or an older `0.3.x`), re-verify affected signatures against its own bundled `docs/` before writing code.

## When to Use

- The project's Cargo.toml depends on `laravel-rust` (or code imports `laravel::`)
- Writing routes, handlers, middleware, validation, models, migrations, auth, sessions
- Dispatching jobs, defining workflows or schedules, sending mail/notifications
- Writing tests, console commands, or configuring feature flags
- Debugging session/cache/queue driver configuration
- Planning or executing a migration of an existing service (including a TypeScript/Node monorepo) to one Laravel Rust crate — see `references/migrating-existing-service.md` for the PLAN.md structure

Do NOT use for PHP Laravel projects or Axum apps that don't depend on the crate.

## Mental Model

- One `Application` (`laravel::foundation`): `Application::configure()` wires config,
  services, routes, providers, middleware; `.run()` serves the app or runs a console command.
- A new app is a scaffold with `src/app.rs` (configure), `src/routes/{web,api}.rs`,
  `src/http/handlers/`, `src/models/`, `src/config/{database,cors,services}.rs`,
  `database/migrations/`, `resources/js/pages/`, `tests/`.
- The library crate is **always named `app`** whatever the project is called — imports start
  `use app::models::User;`. Rename only `[package] name` in Cargo.toml, never `[lib] name`.
- Settings come from `.env` (via `Env`) **and** typed config files in `src/config/`
  (`#[config::section]`). Misspelled settings are compile errors.
- Features are Cargo flags: `inertia`, `minijinja` (defaults); `database-sqlite|postgres|mysql`,
  `redis`, `s3`, `sqs`, `ses`, `opentelemetry`, `reverb`, `search`.
- Enabling `database` without a driver feature is a compile error.
- A route is identified by its **handler**, so links use `route!(handler, params)` and
  `redirect!(handler, params)` rather than URI strings.

## Golden Path

1. Entry point in `src/app.rs`:
   `Application::configure().with_routing(|routing, _| { routing.web(routes::web::routes).api(routes::api::routes); }).run()`
2. A handler is an async fn in `src/http/handlers/<module>.rs`; declare it in
   `src/http/handlers/mod.rs`, point a route at it in `src/routes/web.rs`.
3. Ask for input as a struct: `#[laravel::input(fills = Post)]` + `#[validate(...)]`,
   then take `Valid<T>` as the **last** argument.
4. Before writing framework code, read the reference file for the area (table below).
5. Run `cargo fmt && cargo clippy --all-targets && cargo test` and `laravel route:list`.

## References (read the one matching the task)

| Area | File | Official guides covered |
|---|---|---|
| Install, configure, bootstrap | references/getting-started.md | installation, upgrading, development, configuration, structure, lifecycle, prelude, deployment |
| Architecture: container, context | references/architecture.md | container, context |
| Routes, handlers, middleware, HTTP | references/routing-http.md | routing, handlers, middleware, requests, responses, urls, errors, rate-limiting |
| Input validation | references/validation.md | validation |
| Database, queries, models | references/models-db.md | database, queries, pagination, schema, migrations, seeding, models, model-relationships, factories |
| Auth, sessions, security | references/auth-sessions.md | authentication, authorization, session, cookies, csrf, hashing, passwords, verification, encryption, social-login |
| Queues, workflows, tasks, events | references/queues-workflows.md | queues, workflows, tasks, events, broadcasting, websockets, processes |
| Mail, notifications, Slack, SMS | references/mail-notifications.md | mail, notifications, slack, sms |
| Files, cache, search, HTTP client | references/storage-cache-search.md | filesystem, cache, redis, search, feature-flags, http-client |
| Views, Inertia, templates, head | references/views-frontend.md | inertia, views, templates, head |
| Console commands, scheduling, utilities | references/console-scheduling.md | console, scheduling, strings, time, lottery |
| Logging and tracing | references/logging-tracing.md | logging, tracing |
| Package development | references/packages.md | packages |
| Testing | references/testing.md | testing |
| Worked combinations & gotchas | references/recipes.md | cross-cutting: relation writes, relation filters, enum/date columns, guest-or-user access, redirects, frontend checks |
| Migrating an existing service (Rust/Axum or TypeScript/Node monorepo) | references/migrating-existing-service.md | cross-cutting: PLAN.md shape, flatten a workspace, contract freeze, framework replacement order, deploy/assets |

68 guides in 11 sections; `docs/documentation.md` is the index (not published as a page), and
`docs/upgrade.md` holds the per-release breaking changes (also not published — read it from the
crate). Every other guide maps to a page at `https://laravel.com/rust/docs/<guide>`.

## Common Pitfalls

| Pitfall | Problem | Solution |
|---|---|---|
| Bare `database` feature | Compile error | Enable `database-sqlite`, `-postgres`, or `-mysql` |
| Assuming a database feature is mandatory | Default features are `inertia` + `minijinja`; `database` is optional and only needs a driver when enabled | Omit `database-*` for a stateless/API-only app after `cargo check` confirms the rest of the feature set |
| Answering from memory on 0.x APIs | Stale signatures that don't compile | Read the crate's own `docs/` for the pinned version first |
| `redis`/`sqs`/`ses` drivers without their feature | Missing driver at runtime | Enable the Cargo feature the driver needs |
| `search` without a database driver | Compile error | `search` needs `database` plus a driver feature |
| Assuming config is env-only | Wrong mental model | `.env` **and** `src/config/*.rs` sections both exist |
| Axum `Form<T>`/`Json<T>`/`Query<T>` for input | Plain-text errors, no redirect-with-errors | Use `Valid<T>` and `Query<T>` (`#[laravel::query]`) |
| `Request` or `Valid<T>` not last | "this function can't handle requests" | Move the body-reading argument last; add `#[debug_handler]` to locate it |
| Deriving `Clone`/`Debug`/`Serialize` on `#[model]` | Conflicting impls | `#[model]` already derives all three |
| Naming a model field `query`/`find`/`create`/`update`/`delete`/`load_where` | Name clash with generated methods (`load_where` since 0.4.0) | Rename the field, map it with `#[column("query")]` |
| `one_of("draft")` / `not_one_of("x")` / `contains("x")` / `doesnt_contain("x")` | 0.4.0 takes arrays only | `one_of(["draft"])`, or pass enum variants directly |
| `required_if(ids, [1, 2])` expecting a whole-array compare | 0.4.0 conditional rules match any value in the list | `required_if(ids, json!([1, 2]))` |
| `Ulid::new()` | 0.4.0 `laravel::str::Ulid` is its own lowercase type with no `new` | `laravel::str::ulid()`; lowercase existing uppercase keys in a migration |
| `retry_on_lost_connection()` | Removed in 0.4.0 (connections ping after 1 s idle and retry once automatically) | Delete the call |
| Nested `{child}` route binding between unrelated models | 0.4.0 answers `500` naming both models | Add the relationship or `.without_scoped_bindings()` |
| Expecting 419 on CSRF failure | Wrong status since 0.3.0 | It is `403` with `TokenMismatch` and `X-CSRF-Error: token-mismatch` |
| `#[validate(...)]` without `anyone`/`authenticated`/`authorize` | Does not compile | Every validated request type states who may submit it |
| Assuming bulk `insert`/`db::table` set timestamps | Silent missing timestamps | Only model writes maintain `created_at`/`updated_at` |
| `invalid!(..)` inside an `unwrap_or_else` closure or a helper returning `String` | Type mismatch: `invalid!` is `return Err(..)`, so a closure returns from itself and a non-Result fn can't use it | Make the helper return `laravel::Result<T>` and call it with `?`; use `let Some(x) = .. else { invalid!(..) };` instead of a closure |
| `Profile::from(&issue.author)` where `author: BelongsTo<User>` | `From` does not see deref coercion, compile error | `issue.author.try_loaded().expect("..")` (or `.loaded()?`) gives `&User` |
| Calling a `.signed_in()`-style accessor on a guest-readable page | Panics on the public route | Keep `user: Option<User>` on the access struct and compute props with `user.as_ref().is_some_and(..)` |
| Asserting `.equals("x", owner.username)` then using `owner` again | Partial move of the `String` field | `.clone()` (or `.as_str()`) in the assertion |
| `.form([..])` for input that has a `Vec<u64>` field | `serde_urlencoded` cannot encode arrays | `.json(json!({ "label_ids": [id] }))` — Inertia posts JSON too, so the JSON body is the realistic shape |
| `table.foreign_id(..).nullify_on_delete()` | No such builder method | `null_on_delete()` (siblings: `cascade_on_delete`, `restrict_on_delete`) |
| Counting a child list after moving fields out of the parent in a struct literal | Partial-move compile error | Bind `let count = row.children.count();` before building the struct |
| `table.foreign_id("actor_id").constrained()` (also `follower_id`, `merged_by_id`, ...) | `constrained()` guesses the table from the column prefix (`actors`, `followers`) and the migration fails at runtime | Add `.references("users")` before `.cascade_on_delete()` / `.null_on_delete()` |
| A `#[belongs_to]` relation field named like its own FK column | Two fields with one name / wrong FK | Store the FK as `<relation>_id` (column `merged_by_id`, relation `merged_by: BelongsTo<Option<User>>`) |
| `let mut c = a.eq(..); if .. { c = c & b.eq(..); }` | CI clippy `manual_implementation_of_an_assign_op` fails under `-D warnings` (older local clippy misses it) | Build the condition once with `if`/`else` or `match` returning a `Condition` |
| `return match field { "a" => invalid!(..), _ => invalid!(..) }` | Compiler warning "unreachable expression" | `if field == "a" { invalid!(a => ".."); } invalid!(b => "..");` |
| Hardcoding `/things/1` in redirect or Inertia assertions | Auto-increment ids are not reset between tests in one binary, so the id drifts | Read the created row back and format the URL from its id |
| `app.get(&format!(..))` or explicit lifetimes in test helpers | Local clippy can be older than CI's; CI flags `needless_borrows_for_generic_args` and `needless_lifetimes` under `-D warnings` | Pass `format!(..)` by value and elide lifetimes |
| A library you drive spawns its own `tokio::spawn` tasks (russh accept loop, background servers, stream adapters) | Those tasks never inherit the task-local context, so model queries/config/logging inside the library's callbacks panic or report "no application context" even though the outer future was started with `laravel::task::spawn` | Capture `let context = laravel::context::Context::current()` once in your serve/run function, pass it into the library's handler/factory clones, and wrap every callback body (DB lookup, config read, `git::blocking` / `spawn_blocking`) in `context.clone().scope(async move { ... }).await` |
| Reusing the same `Context` by value after a `scope` call | `Context::scope` consumes `self`; the next use is a compile error | Keep one clone for the factory/handler and always call `context.clone().scope(..)` per use |
| Adding a field to a `#[model]` struct | The macro's `create!` macro validates every field at compile time, so every existing `create!(ThatModel { .. })` literal in `src/` and in unrelated `tests/*.rs` fails with `E0080: can't create a Model without field` | Give the migration a default, then grep the whole repo (`rg -n 'create!\(ModelName' src tests`) and add the field to every literal before running `cargo test` |
| `.timeout(Duration::from_secs(30).into())` on `laravel::http::client` | `E0283: type annotations needed` for the generic timeout conversion | Import `laravel::prelude::*` and call `.timeout(30.seconds())` (same as webhook dispatch) |
| `let filesystems = laravel::config().section::<Filesystems>();` | `E0716: temporary value dropped while borrowed` — `config()` returns an owned `Config` the section borrows from | Bind it first: `let config = laravel::config(); let filesystems = config.section::<Filesystems>();` |
| Binary started with `runuser -u app -- ...` / `sudo -u app` from another user's cwd | The framework reads `.env` from the **working directory** and an unreadable one is fatal (`the environment is invalid: .env can't be read: Permission denied`); `runuser` inherits root's cwd (`/root`) | `cd` into the app/release directory first (no `.env` there is fine — env comes from the process environment or the secret wrapper): `( cd "$REL" && runuser -u app -- bws-exec app "$REL/Binary" migrate --force )` |
| Calling `storage::disk("s3")` without checking `AWS_BUCKET` | The `s3` disk is always registered but lookup fails when the bucket name is empty | Inspect `config.section::<Filesystems>().disks.get("s3")` for `DiskConfig::S3(d)` with `!d.bucket.is_empty()` before using it, and fall back to the local disk otherwise |
| Axum extractors (`axum::extract::Query`/`Path`, `axum::middleware::Next`, plain `http::Request`) in handlers or middleware | `E0277: this function can't handle requests` / `IntoMiddleware is not satisfied` | Use the framework's own types: `laravel::http::{Json, Query, StatusCode, IntoResponse, Response, header}`, `laravel::routing::Params as Path`, `laravel::http::{Next, Request, middleware}`; error types implement `laravel::http::IntoResponse` returning `laravel::http::Response` |
| `#[laravel::query]`/`#[laravel::input]` struct that still derives `Deserialize` | `E0119: conflicting implementations of trait Deserialize` — the attribute macro adds its own | Remove `Deserialize` from the derive list; keep `Serialize`/`ToSchema` |
| Request reaches production and gets bare `400 Bad Request` with no body (including loopback `/metrics` scrapes while `/up` works) | `TrustHosts` rejects any `Host` not matching `APP_URL`/subdomains unless env is local/testing | Set `APP_URL` to the public host or call `middleware.trust_hosts(["*"])` for a public API behind a reverse proxy; point scrapers at the public host, not `127.0.0.1`, and verify `/metrics` with the exact Host the scraper sends |
| S3 path-style catch-all (`/{bucket}/{*key}`) plus a static route such as `/metrics` | `/metrics` is parsed as a bucket name and answers 400 instead of reaching the handler | Register static routes (`/health`, `/metrics`, assets) before the S3 catch-all and keep `/metrics` unauthenticated like `/health`; verify with `curl -i` using the scraper's exact Host |
| `SERVER_PORT`/`PORT` env set but server binds 8000 | Framework `Server` section reads only `SERVER_PORT` (and `PORT` only on Laravel Cloud) | Add `src/config/server.rs` with `#[config::section] fn server(env: &Env) -> Server`, copy `Server::from_env(env)`, then override `server.port` from your legacy variable names |
| `APP_URL`/`APP_KEY` unset in production while legacy vars exist | `APP_KEY` is `Option<String>` (no crash), but hosts/sessions need it; `APP_URL` defaults to `http://localhost` | Add `src/config/app.rs` with `#[config::section] fn app(env: &Env) -> App` to map legacy URL var and derive `APP_KEY` from an existing secret (e.g. SHA-256 domain-separated hash, `base64:` prefix) |
| `#[config::section]` function never runs | Framework discovers sections by scanning the `app` library crate; an undeclared module is not compiled | Declare every `src/config/*.rs` in `src/config/mod.rs` (`pub mod server;`) |
| `data!` macro missing in a view handler | It lives in the prelude, not the crate root | `use laravel::prelude::data;`; render with `laravel::view::view("home", data!{ .. }).render()?.into_string()` |
| `TestResponse` has no `axum::http`-style body access | Framework test client differs from `tower::ServiceExt::oneshot` | `#[laravel::test] async fn x(app: Application)`, `use laravel::testing::prelude::*;`, `app.get("/x").await` → `.status()`, `.header("cache-control")`, `.text()`, `.json()`, `.assert_ok()`, `.assert_see(..)`; build the test app with `configure().for_testing(env!("CARGO_MANIFEST_DIR")).with_envs([("APP_ENV","testing"),("CACHE_STORE","memory"),("OTEL_SDK_DISABLED","true")])` |
| Running `hermes verify` / `npm start` after code changes but before rebuilding | The package `start` script runs `./target/release/scraper`, so a stale release binary fails with the old config error and readiness stays down | `cargo build --release --locked --bin scraper` before running the verify recipe |
| A `content`/markdown/signature field posted from a textarea | Global `TrimStrings` trims every string input before the handler reads it, so a saved file silently loses its trailing newline and leading/trailing whitespace | Exclude the field in `with_middleware`: `middleware.replace(TrimStrings::except(["content"]))` (import `laravel::http::middleware::TrimStrings`) — never store raw content without this |
| A `{*wildcard}` route for a possibly-empty remainder (e.g. `/{owner}/{repo}/new/{reference}/{*path}` reached as `/new/main`) | 404 — the wildcard matches only a non-empty rest | Register a sibling route without the wildcard first: `route.get("/{owner}/{repo}/new/{reference}", files::create_root)` |
| Registering `/{owner}/{repo}/files/{*path}/move` next to `/{owner}/{repo}/files/{*path}` | Startup panic: `Insertion failed due to conflict with previously registered route` — a wildcard must be the last segment | Give the extra action its own static URI (`POST .../files/move`) and carry the source path in the body (`from`), not the URL |
