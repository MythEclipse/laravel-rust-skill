---
name: laravel-rust
description: Builds, tests, and debugs Rust web applications written with the laravel-rust crate (the `laravel` lib on crates.io/docs.rs — "Laravel for Rust" by Taylor Otwell, built on Axum + sqlx). TRIGGER whenever the project depends on laravel-rust, imports laravel::, laravel::prelude, or Application::configure(), or the user mentions Laravel for Rust, rust-framework, artisan-style commands, Inertia + Rust, or routing/validation/models/queues/sessions/mail in a Rust Laravel app. SKIP for PHP Laravel projects and for plain Axum projects that do not depend on the crate.
license: MIT
compatibility: Rust 1.99+ (edition 2024); laravel-rust 0.1.x with a database driver feature enabled (enabling `database` without sqlite/postgres/mysql is a compile error).
metadata:
  author: rizalaslams
  version: "0.1.0"
  category: development
  repository: https://github.com/rizalaslams/laravel-rust-skill
  crate-version: "0.1.1"
  content-verified: "2026-12-01"
  tags: "rust, laravel, axum, sqlx, web-framework"
---

# laravel-rust

Laravel for Rust: a full-stack web framework in the `laravel` crate — routing,
validation, sessions, db, queues, mail and tests in one env-configured crate.
Handlers are Axum handlers; the crate re-exports `axum`.
Content verified against docs.rs/laravel-rust/0.1.1 on 2026-12-01.

## Version & Compatibility

- Latest checked: laravel-rust `0.1.1` (crates.io, 2026-11-30), MSRV Rust `1.99`, edition 2024.
- 0.1.x APIs may change between minor releases. Prefer the released API on docs.rs;
  do not trust snippets from git main or blog posts for behavior.
- If the project pins a different 0.1.x, re-verify affected signatures on docs.rs
  before writing code.

## When to Use

- The project's Cargo.toml depends on `laravel-rust` (or code imports `laravel::`)
- Writing routes, controllers, validation, models, migrations, auth, sessions
- Dispatching jobs, defining workflows or schedules, sending mail/notifications
- Writing tests, console commands, or configuring feature flags
- Debugging session/cache/queue driver configuration

Do NOT use for PHP Laravel projects or Axum apps that don't depend on the crate.

## Mental Model

- One `Application` (`laravel::foundation`): `Application::configure()` wires config,
  services, routes, providers; `.run()` serves.
- Config comes from the environment via typed sections (`laravel::config`), not config files.
- Features are Cargo flags: `inertia`, `minijinja` (defaults); `database-sqlite|postgres|mysql`,
  `redis`, `s3`, `sqs`, `ses`, `opentelemetry`, `reverb`, `search`.
- Enabling `database` without a driver feature is a compile error.

## Golden Path

1. Entry point: `Application::configure().with_routing(|routing, _| { routing.web(web); }).run()`
2. Handlers are plain Axum handlers; parse input with `#[laravel::input]` structs:
   `let name = request.parse::<Profile>()?.name.or_abort(422)?;`
3. Before writing framework code, read the reference file for the area (table below).

## References (read the one matching the task)

| Area | File | Modules covered |
|---|---|---|
| Bootstrap, config, DI | references/getting-started.md | foundation, config, prelude, container, context |
| Routes, middleware, errors | references/routing-http.md | routing, http, errors, rate_limit, url, cookie |
| Input validation | references/validation.md | validation, `#[laravel::input]` |
| Models, SQL, pagination | references/models-db.md | model, db, pagination, numeric |
| Auth & sessions | references/auth-sessions.md | auth, session, hash, crypt |
| Jobs, workflows, events | references/queues-workflows.md | queue, workflow, schedule, event, broadcast, task, process |
| Mail, notifications, Slack | references/mail-notifications.md | mail, notification, sms, slack |
| Storage, cache, search, flags | references/storage-cache-search.md | storage, cache, redis, search, feature |
| Views, Inertia, head | references/views-frontend.md | view, inertia, head, embed |
| Console commands & helpers | references/console-scheduling.md | console, lottery, str, time |
| Testing | references/testing.md | testing, stream |

## Common Pitfalls

| Pitfall | Problem | Solution |
|---|---|---|
| Bare `database` feature | Compile error | Enable `database-sqlite`, `-postgres`, or `-mysql` |
| Answering from memory on 0.1.x APIs | Stale signatures | Re-check the docs.rs module page first |
| `redis`/`sqs`/`ses` drivers without their feature | Missing driver at runtime | Enable the Cargo feature the driver needs |
| Assuming PHP-Laravel config files | Wrong mental model | Config is env-based (`laravel::config`), not `.php`/`.yaml` files |
