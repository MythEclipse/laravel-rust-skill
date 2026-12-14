---
name: laravel-rust
description: Builds, tests, and debugs Rust web applications written with the laravel-rust crate (the `laravel` lib on crates.io — "Laravel for Rust" by Taylor Otwell, built on Axum + Tokio + SQLx). TRIGGER whenever the project depends on laravel-rust, imports laravel::, laravel::prelude, or Application::configure(), or the user mentions Laravel for Rust, rust-framework, artisan-style commands, Inertia + Rust, or routing/validation/models/queues/sessions/mail in a Rust Laravel app. SKIP for PHP Laravel projects and for plain Axum projects that do not depend on the crate.
license: MIT
compatibility: Rust 1.99+ (edition 2024); laravel-rust 0.3.x with a database driver feature enabled (enabling `database` without sqlite/postgres/mysql is a compile error).
metadata:
  author: rizalaslams
  version: "0.2.0"
  category: development
  repository: https://github.com/MythEclipse/laravel-rust-skill
  crate-version: "0.3.0"
  content-verified: "2026-12-14"
  tags: "rust, laravel, axum, sqlx, web-framework"
---

# laravel-rust

Laravel for Rust: a full-stack web framework in the `laravel` crate — routing,
handlers, validation, sessions, database, queues, mail and testing in one crate.
Handlers are Axum handlers; the crate re-exports `axum`.

Content verified against the official guides at <https://laravel.com/rust/docs> on
2026-12-14. Those guides are rendered from the `docs/` folder shipped inside the
published crate, so the same Markdown is available offline at
`~/.cargo/registry/src/*/laravel-rust-0.3.0/docs/` once the crate is fetched.

## Version & Compatibility

- Latest checked: laravel-rust `0.3.0` (crates.io, published 2026-12-08), MSRV Rust `1.99`, edition 2024.
- Laravel for Rust is in **beta**: releases before 1.0 may include breaking changes to APIs and configuration.
- The `0.x` branch on GitHub runs ahead of the published crate. Guides there can describe APIs the released crate does not have yet (for example `auth.attempt().throttle(..)`, `assert_see_text`, `table.timestamp_tz`). **Trust the version-matched `docs/` folder inside the crate, not `main`/`0.x`.**
- If the project pins a different `0.3.x`, re-verify affected signatures against its own bundled `docs/` before writing code.

## When to Use

- The project's Cargo.toml depends on `laravel-rust` (or code imports `laravel::`)
- Writing routes, handlers, middleware, validation, models, migrations, auth, sessions
- Dispatching jobs, defining workflows or schedules, sending mail/notifications
- Writing tests, console commands, or configuring feature flags
- Debugging session/cache/queue driver configuration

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

68 guides in 11 sections; `docs/documentation.md` is the index (not published as a page), and
`docs/upgrade.md` holds the per-release breaking changes (also not published — read it from the
crate). Every other guide maps to a page at `https://laravel.com/rust/docs/<guide>`.

## Common Pitfalls

| Pitfall | Problem | Solution |
|---|---|---|
| Bare `database` feature | Compile error | Enable `database-sqlite`, `-postgres`, or `-mysql` |
| Answering from memory on 0.x APIs | Stale signatures that don't compile | Read the crate's own `docs/` for the pinned version first |
| `redis`/`sqs`/`ses` drivers without their feature | Missing driver at runtime | Enable the Cargo feature the driver needs |
| `search` without a database driver | Compile error | `search` needs `database` plus a driver feature |
| Assuming config is env-only | Wrong mental model | `.env` **and** `src/config/*.rs` sections both exist |
| Axum `Form<T>`/`Json<T>`/`Query<T>` for input | Plain-text errors, no redirect-with-errors | Use `Valid<T>` and `Query<T>` (`#[laravel::query]`) |
| `Request` or `Valid<T>` not last | "this function can't handle requests" | Move the body-reading argument last; add `#[debug_handler]` to locate it |
| Deriving `Clone`/`Debug`/`Serialize` on `#[model]` | Conflicting impls | `#[model]` already derives all three |
| Naming a model field `query`/`find`/`create`/`update`/`delete` | Name clash with generated methods | Rename the field, map it with `#[column("query")]` |
| Expecting 419 on CSRF failure | Wrong status since 0.3.0 | It is `403` with `TokenMismatch` and `X-CSRF-Error: token-mismatch` |
| `#[validate(...)]` without `anyone`/`authenticated`/`authorize` | Does not compile | Every validated request type states who may submit it |
| Assuming bulk `insert`/`db::table` set timestamps | Silent missing timestamps | Only model writes maintain `created_at`/`updated_at` |
