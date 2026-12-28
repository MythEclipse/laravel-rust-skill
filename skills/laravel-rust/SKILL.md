---
name: laravel-rust
description: "Builds and debugs Rust apps using the laravel-rust crate."
license: MIT
compatibility: Rust 1.99+ (edition 2024); laravel-rust 0.5.x; `database` is optional, but enabling it without sqlite/postgres/mysql is a compile error
metadata:
  author: rizalaslams
  version: "0.4.0"
  category: development
  repository: https://github.com/MythEclipse/laravel-rust-skill
  crate-version: "0.5.0"
  content-verified: "2026-12-25"
  tags: "rust, laravel, axum, sqlx, web-framework"
---

# laravel-rust

Laravel for Rust: a full-stack web framework in the `laravel` crate — routing,
handlers, validation, sessions, database, queues, mail and testing in one crate.
Handlers are Axum handlers; the crate re-exports `axum`.

Content verified against the official guides at <https://laravel.com/rust/docs> on
2026-12-25. Those guides are rendered from the `docs/` folder shipped inside the
published crate, so the same Markdown is available offline at
`~/.cargo/registry/src/*/laravel-rust-0.5.0/docs/` once the crate is fetched.

## Version & Compatibility

- Latest checked: laravel-rust `0.5.0` (the version `laravel new example-app --rust` scaffolds), MSRV Rust `1.99`, edition 2024. `0.4.0`/`0.3.0` notes below still apply where not superseded.
- `0.5.0` breaking changes (full list in `docs/upgrade.md`): `queue::dispatch` returns `Option<JobId>` (`None` when a unique job is skipped), `queue::bulk` `Vec<Option<JobId>>`, `queue::chain` `Option<ChainDispatched>`; `Query::retry_on_lost_connection` is removed (lost-connection retry is now automatic for reads and writes outside cursors/transactions); `config::app::App` gained `locale` and `fallback_locale` fields (`APP_LOCALE`, `APP_FALLBACK_LOCALE`, both default `en`) — add `..App::from_env(env)` to struct literals. Behavioural: IPv6 guest limits and login throttling count a `/64` network together (use `request.ip_network()` for custom keys); `Auth::validate` works on routes without a session when a session guard is registered; `update!` keeps an explicit `updated_at` value.
- `0.5.0` new features: **AI SDK** (`ai` feature: agents, tools, structured output, streaming, images, audio, transcriptions, embeddings, classification — see `references/ai-sdk.md`) and **Localization** (`lang::get!`/`lang::choice!`, JSON files in `lang/`, `lang:publish`, mail/notification recipient locales — see `references/localization.md`); vector queries and search embedding accept plain text when `ai` is enabled.
- `0.4.0` breaking changes (full list in `docs/upgrade.md`): validation choices are arrays (`one_of(["draft", "published"])`, enum variants directly, conditional rules match any array value — compare a whole array with `required_if(ids, json!([1, 2]))`); `#[model]` generates a `load_where` method (rename clashing fields, keep the column with `#[column("load_where")]`); `laravel::str::Ulid` is its own lowercase type (`laravel::str::ulid()`, not `Ulid::new()`); sticky DB connections default to true (`DB_STICKY=false` opts out); scoped nested route bindings between unrelated models answer `500` (add the relationship or `.without_scoped_bindings()`); `RequestGuard::user` takes `&mut Request`; `S3Disk`/`TypesenseEngine` gained fields (use `..S3Disk::from_env(env)` in literals); `first_or_create`/`update_or_create` require a lookup condition at compile time; queue `jobs` index is `(queue, id)`.
- `0.4.0` changes that bite when porting older code: handlers take `laravel::http::Query<T>` (struct must carry `#[laravel::query]`, which itself derives `Deserialize` — drop `Deserialize` from your `#[derive(..)]` or get `E0119`), path params are `laravel::routing::Params as Path`, middleware is an `async fn(Request, Next) -> Response` marked `#[laravel::http::middleware]` and attached per route group via `route.middleware(mw).group(|route| { ... })`, and `req.current_route()` returns `None` in global middleware (attach after routing to read `route.uri()`).
- Laravel for Rust is in **beta**: releases before 1.0 may include breaking changes to APIs and configuration.
- The `0.x` branch on GitHub runs ahead of the published crate; guides there and the **Unreleased** section of `CHANGELOG.md` describe APIs the released crate does not have yet. **Trust the version-matched `docs/` folder inside the crate, not `main`/`0.x`.**
- If the project pins a different `0.5.x` (or an older `0.4.x`/`0.3.x`), re-verify affected signatures against its own bundled `docs/` before writing code.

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
  `redis`, `s3`, `sqs`, `ses`, `opentelemetry`, `reverb`, `search`, `ai`.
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
| AI SDK: agents, tools, streaming, embeddings, images, audio, classification | references/ai-sdk.md | ai |
| Localization: translations, plurals, validation/mail messages, recipient locales | references/localization.md | localization |
| Testing | references/testing.md | testing |
| Worked combinations & gotchas | references/recipes.md | cross-cutting: relation writes, relation filters, enum/date columns, guest-or-user access, redirects, frontend checks |
| Migrating an existing service (Rust/Axum or TypeScript/Node monorepo) | references/migrating-existing-service.md | cross-cutting: PLAN.md shape, flatten a workspace, contract freeze, framework replacement order, deploy/assets |
| Live end-to-end verification and desktop clients with a local control plane | references/live-e2e-and-desktop.md | cross-cutting: real DB/model run sweep, bounded live runs, auto-start backend from desktop, single-command launcher |
| SQLite local/desktop app: default connection, zero-config bootstrap, Postgres→SQLite data migration | references/sqlite-local-app.md | cross-cutting: sqlite-only Cargo feature, `Database` default config, in-memory tests, JSON/timestamp row conversion |

70 guides in 12 sections; `docs/documentation.md` is the index (not published as a page), and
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
| `retry_on_lost_connection()` | Removed in 0.5.0 — Laravel now retries a query once on a lost connection by default (not cursors or in a transaction) | Delete the call; give writes that must not repeat a unique index |
| `let id: JobId = queue::dispatch(job).await?;` / storing `bulk`/`chain` results | 0.5.0 returns `Option<JobId>`, `Vec<Option<JobId>>`, `Option<ChainDispatched>` — `None` when a unique job's lock is held | Handle `None`, or `unwrap()` for jobs that are never unique |
| `App { .. }` struct literal after upgrading to 0.5.0 | `config::app::App` gained `locale` and `fallback_locale` — the literal no longer compiles | Add both fields (`APP_LOCALE`/`APP_FALLBACK_LOCALE`, default `en`) or spread `..App::from_env(env)` |
| Custom rate-limit key built from `request.ip()` | 0.5.0 counts an IPv6 `/64` network as one client for guest limits and login throttling; a bare `ip()` key lets an attacker rotate addresses | Use `request.ip_network()` for the same behaviour |
| `db::vector("some text")` / `similar_to(col, "text", ..)` without the `ai` feature | Text targets are generated only when `ai` is enabled | Enable `features = ["ai"]` and set `AI_EMBEDDINGS_PROVIDER`, or pass a vector (`Vec<f32>`, `&[f32]`, `db::Vector`, `ai::Embedding`) |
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
| `SERVER_PORT`/`PORT` env set but server binds 8000 | Framework `Server` section reads only `SERVER_PORT` (and `PORT` only on Laravel Cloud) | Add `src/config/server.rs` with `#[config::section] fn server(env: &Env) -> Server`, copy `Server::from_env(env)`, then override `server.port` from your legacy variable names — or, when the legacy name only arrives as a process env var (unit file), map it in `src/main.rs` before `app::configure().run()`: `if std::env::var_os("SERVER_PORT").is_none() && let Some(p) = std::env::var_os("PORT") { unsafe { std::env::set_var("SERVER_PORT", p) } }` (single-threaded there). Values only in `.env` are not visible to `std::env` before boot, so document the native name in `.env.example` |
| `APP_URL`/`APP_KEY` unset in production while legacy vars exist | `APP_KEY` is `Option<String>` (no crash), but hosts/sessions need it; `APP_URL` defaults to `http://localhost` | Add `src/config/app.rs` with `#[config::section] fn app(env: &Env) -> App` to map legacy URL var and derive `APP_KEY` from an existing secret (e.g. SHA-256 domain-separated hash, `base64:` prefix) |
| `#[config::section]` function never runs | Framework discovers sections by scanning the `app` library crate; an undeclared module is not compiled | Declare every `src/config/*.rs` in `src/config/mod.rs` (`pub mod server;`) |
| `data!` macro missing in a view handler | It lives in the prelude, not the crate root | `use laravel::prelude::data;`; render with `laravel::view::view("home", data!{ .. }).render()?.into_string()` |
| `TestResponse` has no `axum::http`-style body access | Framework test client differs from `tower::ServiceExt::oneshot` | `#[laravel::test] async fn x(app: Application)`, `use laravel::testing::prelude::*;`, `app.get("/x").await` → `.status()`, `.header("cache-control")`, `.text()`, `.json()`, `.assert_ok()`, `.assert_see(..)`; build the test app with `configure().for_testing(env!("CARGO_MANIFEST_DIR")).with_envs([("APP_ENV","testing"),("CACHE_STORE","memory"),("OTEL_SDK_DISABLED","true")])` |
| Running `hermes verify` / `npm start` after code changes but before rebuilding | The package `start` script runs `./target/release/scraper`, so a stale release binary fails with the old config error and readiness stays down | `cargo build --release --locked --bin scraper` before running the verify recipe |
| A `content`/markdown/signature field posted from a textarea | Global `TrimStrings` trims every string input before the handler reads it, so a saved file silently loses its trailing newline and leading/trailing whitespace | Exclude the field in `with_middleware`: `middleware.replace(TrimStrings::except(["content"]))` (import `laravel::http::middleware::TrimStrings`) — never store raw content without this |
| A `{*wildcard}` route for a possibly-empty remainder (e.g. `/{owner}/{repo}/new/{reference}/{*path}` reached as `/new/main`) | 404 — the wildcard matches only a non-empty rest | Register a sibling route without the wildcard first: `route.get("/{owner}/{repo}/new/{reference}", files::create_root)` |
| Registering `/{owner}/{repo}/files/{*path}/move` next to `/{owner}/{repo}/files/{*path}` | Startup panic: `Insertion failed due to conflict with previously registered route` — a wildcard must be the last segment | Give the extra action its own static URI (`POST .../files/move`) and carry the source path in the body (`from`), not the URL |
| Constructing a `#[model]` struct literal from raw SQL | The `#[model]` macro adds a hidden connection field, so `Model { id: .., .. }` fails with a missing-field error | Query through the model layer: `db::query!(..).select_one_as::<Model>()`, `.update_returning_all_as::<Model>()`, or `db::table("..").get::<Model>()` |
| `.body(text)` on `laravel::http::client` | `E0061`: `body` takes two arguments | `.body(text, "application/json")` — use it when the exact bytes matter (e.g. HMAC-signed notifications) |
| Asserting Inertia page content with `.text().contains("pages/foo")` | Inertia v3 embeds the page JSON in `<script data-page="app" type="application/json">`, so plain substring checks on the HTML miss it | Use `.assert_inertia().component("pages/foo").has("rows").equals("rows.0.owner", "acme")` |
| `cargo run -- migrate` with only a `.env.testing` | The CLI reads `.env`; `for_testing` reads `.env.testing` / process env | Keep a gitignored `.env` for local CLI runs and put CI/test values in env vars or `.env.testing` |
| `APP_KEY` as a bare 44-char base64 string | Web routes 500: `the application encryption key is 44 bytes, but AES-256-CBC needs 32` — the framework uses the key bytes as-is unless they carry a `base64:` prefix | `cargo run -- key:generate` writes a `base64:` key (add `--force` to replace); or store `APP_KEY=base64:<44 chars>`; in production the web unit's secret set must contain `APP_KEY` or every web page 500s while `/api/*` still answers — or, when the app authenticates with its own stateless cookie and every web route is a GET, drop the framework session from the web group instead: `web.remove::<EncryptCookies>().remove::<StartSession>().remove::<PreventRequestForgery>()` (imports `laravel::cookie::EncryptCookies`, `laravel::session::StartSession`, `laravel::http::middleware::PreventRequestForgery`), appended with `inertia::middleware(HandleInertiaRequests)`. That removes the need for `APP_KEY`, the `sessions` table and a `SESSION_DRIVER`, and Inertia pages still render (the middleware only warns about discarded flash data) |
| `use hmac::KeyInit;` in a crate that also uses `aes_gcm` (e.g. a field cipher with AES-GCM plus an HMAC blind index) | `E0252: the name KeyInit is defined multiple times` — both crates re-export a different `KeyInit` trait | Do not import `KeyInit`; qualify the single call: `<Hmac<Sha256> as hmac::KeyInit>::new_from_slice(key)` |
| `CACHE_STORE=file` (or any store not in the enum) | Boot fails: the default cache store "file" isn't defined; only `memory`, `database`, `redis`, `failover` exist — there is no file cache | Use `CACHE_STORE=memory` when the app ships no cache table; if you drop the starter's `cache` migration, change `.env.example` with it |
| `db::query!("..", role_id = x)` (named bind args) | Macro error: it captures variables in scope by name, not named arguments | Bind locals with the exact names used in the SQL (`let (guild_id, user_id) = (..);`) and write `{guild_id}` in the string; destructure the input struct into those names first |
| `let row: Row = db::query!(..).select_one_as().await?;` / `.scalar()` typed as `T` | Type mismatch: `select_one_as()` yields `Option<T>` (annotate `Option<Row>` then unwrap), and `.scalar()` yields `Option<Option<T>>` (`SELECT to_regclass(..)` / `count(*)` → `.flatten()`) | Annotate the binding with the full return type before `.unwrap()`; `let Some(x) = row else { .. }` for optional rows |
| `table.unique(["a","b"]).name("t_idx")` then `DROP INDEX IF EXISTS t_idx` in a backfill | Postgres builder creates a UNIQUE **constraint** (not a plain index), so `DROP INDEX` fails with `cannot drop index .. because constraint requires it`; Drizzle-created legacy tables have a plain index | Query `pg_constraint` for the name on `'<table>'::regclass` and run `ALTER TABLE .. DROP CONSTRAINT <name>` when present, else `DROP INDEX IF EXISTS`, then `CREATE UNIQUE INDEX IF NOT EXISTS` — one code path handles fresh and adopted tables |
| `client::fake().with("discord.com/api/v10/guilds/123", ..)` and the request has `?with_counts=true` | Pattern is matched as `*<pattern>` against the **whole** URL, so a query string or path suffix makes it miss and the default empty 200 is returned (JSON parse then fails) | End the pattern with `*` when the URL carries a query (`..guilds/123?*`), register the most specific patterns first (first match wins), and use `assert_sent`/`assert_sent_count` to prove the call happened |
| Starter root view `{{ vite("resources/js/app.tsx", "resources/js/pages/" ~ page.component ~ ".tsx") }}` | Every page logs `Vite entry not found in the manifest` — the build manifest only contains `resources/js/app.tsx` (pages are pulled in by `import.meta.glob` in `app.tsx`) | Use `{{ vite("resources/js/app.tsx") }}` in `resources/views/app.html` |
| `timestamp.to_zoned(TimeZone::UTC)` on `laravel::time::Timestamp` | No such method (that is `ZonedDateTime` API) | `Timestamp::strftime("%Y-%m-%dT%H:%M:%S")` formats in UTC directly; for milliseconds use `subsec_nanosecond() / 1_000_000`; `as_millisecond()` gives epoch ms |
| `rand::random::<usize>()` in a crate whose dep graph also has another `rand` major | `Distribution<usize>` not implemented / multiple `StandardUniform` candidates | `rand::rng().random_range(0..n)` via the `Rng` trait (works with 0.9) |
| Local desktop app still configured for PostgreSQL (`database-postgres`, `DATABASE_URL=postgres://...`) | Needs a database server for a single-user app and `cargo test` also requires Postgres | Enable only `database-sqlite`, default the connection to `sqlite` in `src/config/database.rs`, bootstrap `sqlite://<data-dir>/<app>.sqlite?...` when `DATABASE_URL` is unset, and pin tests to `sqlite::memory:` (see references/sqlite-local-app.md) |
| `patch` tool reports `E0670: async fn is not permitted in Rust 2015` (or `expected one of .. found (`) on a file that is edition 2024 and compiles fine | The tool's built-in Rust syntax check runs with an edition-2015 parser, so `async fn`/`async move`/`let` chains are flagged on every edit | Ignore the lint noise from the patch tool; verify with `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, `cargo test` in the terminal instead of chasing the false error |
| `cargo test` failing to connect before any assertion runs | Postgres/MySQL feature tests need a reachable server at `DATABASE_URL` | For SQLite apps pin `DB_CONNECTION=sqlite` and `DATABASE_URL=sqlite::memory:` in `for_testing`/`with_envs` (no server; `refresh_database()` migrates each in-memory DB). For Postgres, start a local instance (e.g. `docker run -d -p 55432:5432 -e POSTGRES_HOST_AUTH_METHOD=trust -e POSTGRES_DB=test postgres:16-alpine`) and point `DATABASE_URL` at it |
| `route.middleware(Throttle::per_minute(120)).group(|route| { ... authenticated routes ... })` | Outer group middleware run before inner `Authenticate`, so the throttle bucket is keyed by guest IP and shared by every inner route; a polling client drains the burst and later requests (often the last endpoints of each tick) return 429 while earlier ones pass | Keep public routes in their own throttle group and authenticated routes in a sibling group; register `Authenticate::via::<ApiTokens>()` before `Throttle` in that group so the bucket keys by user ID, and size the limit for the client's polling rate (e.g. 2400/min for 4–10 requests per 500ms tick) |
| systemd `ExecStart=... serve` with only `PORT=4023` in `Environment=` | `serve` defaults to `127.0.0.1:8000`, ignores `PORT` outside Laravel Cloud, and crash-loops on "Address already in use" while the health probe fails | Pass the bind explicitly: `serve --host 127.0.0.1 --port 4023` (check `serve --help`); keep the deploy health check on the same host/port |
| Production `/health` answers `400 Bad Request` HTML while the process is up and local tests pass | `TrustHosts` rejects any Host not in `APP_URL` (+ subdomains); when `APP_URL` is unset it falls back to `localhost`, so the public domain and the loopback health probe both get 400 (host matching ignores the port) | Configure `middleware.trust_hosts([...])` in `with_middleware` with the public domain plus `localhost`, `127.0.0.1`, `[::1]` (optionally extended from an env var); in `local`/`testing` the check is off, which is why tests never see it |
| `npm run check` fails only after a semantic-release version bump | semantic-release rewrites `package.json` with npm formatting while `vp fmt` expects its own | Add `'package.json'` to `fmt.ignorePatterns` in `vite.config.ts` |
| A large mechanical port fails `cargo clippy --all-targets -- -D warnings` with dozens of style lints (`collapsible_if`, `unnecessary_map_or`, `useless_format`, `type_complexity`, `too_many_arguments`, `regex_creation_in_loops`, `needless_borrow`, `redundant_closure`, ...) | CI denies warnings, but rewriting generated code to satisfy pedantic style drifts it from the reference implementation | Fix real defects (unused imports/vars, dead code, `invalid_regex`, `if_same_then_else`), then add a `[lints.clippy]` table in Cargo.toml allowing only the style lints; keep correctness lints enabled |
| Credentialed URL literals such as `https://x-access-token:{token}@github.com/{repo}` written through file tools | Output can be silently rewritten to a literal `***` placeholder, producing clones/pushes that fail at runtime with no compile error | Build the URL by concatenating pieces (scheme, user, `@`, host) or from a helper, and grep generated code for `x-access-token:***` / `***` placeholders before testing |
| GitHub App JWT / token minting fails with `invalid GitHub App private key: InvalidEncoding` while the PEM looks fine | GitHub-issued App keys are PKCS#1 (legacy RSA PEM header), but `ring::signature::RsaKeyPair::from_pkcs8` only parses PKCS#8 DER | Detect the PKCS#1 PEM header and wrap the DER in a PKCS#8 `PrivateKeyInfo` (`SEQUENCE { INTEGER 0, AlgorithmIdentifier rsaEncryption+NULL, OCTET STRING pkcs1 }`) before `from_pkcs8`; accept both headers in one `rsa_key_pair_from_pem` helper and unit-test both fixtures |
| Google sign-in after migrating from better-auth/NextAuth answers `Error 400: redirect_uri_mismatch` | The OAuth client already has the legacy callback registered (`/api/auth/callback/google`), while the framework defaults to `/auth/{provider}/callback` | Give the callback route the registered path (`route.get("/api/auth/callback/{provider}", social::callback)`) and set `GOOGLE_REDIRECT_URI` to the full registered URL; verify the `location:` of `/auth/google/redirect` contains the exact `redirect_uri` |
| A repo `.gitignore` contains `*.pem` | New test key fixtures (`tests/fixtures/*.pem`) are silently untracked and CI fails with `couldn't read ... No such file` after the PR is merged | Add `!tests/fixtures/*.pem` and confirm `git ls-files tests/fixtures` lists them before pushing |
| Shared test helper module `tests/common/mod.rs` | Each integration test crate compiles it separately, so helpers unused by that file fail CI `clippy --all-targets -- -D warnings` as `dead_code` (local clippy may miss it) | Put `#![allow(dead_code)]` at the top of the helper module; run clippy over the same target set CI uses before pushing |
| `#[tokio::test]` around code that calls `laravel::http::client`, `laravel::config`, `url::to` or a provider using them | Panics: the helper can only be used inside the application context | Use `#[laravel::test] async fn name(_app: Application)` for those tests; keep plain `#[test]` only for pure functions |
| `max_steps(1)` on an AI SDK agent that must call tools | The runner marks the only step `is_final_step` and never invokes tool handlers, returning "reached its maximum number of steps" to the model | Use `max_steps(2)` with `.stop_when(Stop::after_steps(1))` so tools execute on step 0 and the loop stops before another model call; see `references/ai-sdk.md` |
| Passing an AI SDK `PendingPrompt` directly to `tokio::time::timeout` | `Result<Response>` does not implement `Future` | `PendingPrompt` implements `IntoFuture`: pass `async { prompt.await }` |
| `db::query!(".. WHERE key = {key}", key = value)` or `query!(User)` in tests | Macro error: it captures variables in scope by name, and model rows have no query macro | Bind `let key = value;` and write `{key}` in the SQL; fetch model rows with `User::all().await?` or `User::first_where(..)` |
| Storing evaluator/LLM metrics with extreme finite floats such as `f64::MAX` in a JSON/JSONB column | PostgreSQL `jsonb` renders the value as a 309-digit integer, and `serde_json` fails to decode it back with `number out of range` — later reads, event streaming and recovery commands error | Recursively clamp non-finite or `abs > 1e300` numbers in JSON values to `±1e300` (or `null` for non-finite) before every insert into `jsonb` payload/metrics columns; unit-test the sanitizer with `f64::MAX` |
| Desktop client pointed at a local backend shows `401` on every API call after startup | The backend correctly requires bearer auth, but the desktop starts with an empty or stale saved token; asking the user to paste a token for a local app is a broken first-run experience | On startup validate the saved token with `GET /api/me`; for loopback URLs run an idempotent console command (`desktop:token`) that creates/reuses a local user, revokes prior desktop tokens, mints a fresh token, and save it to settings. Respect explicit `WAS_TOKEN`/`--token`; never disable auth for localhost |
| Halogen/Inertia panel behind an in-process TLS listener (hyper/axum TLS accept, not Caddy/nginx) links `http://` assets, so browsers block CSS/JS as mixed content and the login form is dead | Laravel builds absolute URLs from the request scheme, and inside the terminator the request is plain HTTP | In the TLS accept path strip every client `Forwarded`/`X-Forwarded-*` header and insert `X-Forwarded-Proto: https`, then call `middleware.trust_proxies(["*"])` in `with_middleware` (safe only because the listener overwrites the header); assert it with `app.get("/admin/login").header("x-forwarded-proto", "https")` and require `https://` in the HTML with no `http://` |
| `app.options(path)` in a test | No such method on the test client | `app.request(laravel::http::Method::OPTIONS, path)` for CORS preflight |
| Parallel workers writing test files while the parent runs `cargo fmt` / `git add -A` | `cargo fmt` fails on half-written untracked files and `-A` stages them | Format only your files (`rustfmt --edition 2024 <files>`), stage explicit paths, and run `cargo test --test <target>` until siblings finish |
| A test exercising a wrapper gated by `is_configured()` / an API key | Passes locally because `.env` supplies the key, then fails CI where that env is absent (e.g. the wrapper returns a "not configured" message instead of calling the fake) | Test the underlying `#[ai::agent]` / SDK call directly with `ai::fake()` and verify locally with `env -u <KEY_VAR> cargo test` to match the CI environment |
| Migrating a hand-rolled tool loop and keeping a separate JSON tool catalog | The `#[ai::tool]` schemas and the hand-written catalog drift, and `is_configured()` guards block fake interception in CI | Build the external tool-definition list from the same `ai::tools![...]` value used by `Agent::tools()`, and keep the config guard at the outer app entry point only |
