> Verified against the laravel-rust 0.7.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-29 — re-verify before relying on signatures if the project pins a different 0.7.x.

# Getting started

Official guides: `installation`, `upgrading`, `development`, `configuration`, `structure`,
`lifecycle`, `prelude`, `deployment`. The crate ships 72 guides in 12 sections
(`docs/documentation.md` is the index); 0.6.0 added `two-factor-authentication` and
`api-authentication` under Security — personal access tokens, token scopes, and SPA session auth
(`references/auth-sessions.md`).

## Patterns ✅ / Anti-Patterns ❌

- ❌ Enabling bare `database` — a compile error. ✅ Enable a driver feature: `database-sqlite`, `database-postgres`, or `database-mysql`.
- ❌ Expecting the prelude to export `Result`/`Error` — it leaves both out so they don't shadow the standard library's. ✅ Write `laravel::Result` and `laravel::Error` in full.
- ❌ Calling prelude-trait methods (`or_abort`, `snake`, `with_cookie`, `route!`) without the import — they exist only while the trait is in scope. ✅ `use laravel::prelude::*;` in handler and route files; import non-prelude items from their module (e.g. `laravel::foundation::ServiceProvider`) so the module name shows at the top of the file.
- ❌ Renaming the `[lib]` to match your project. ✅ The library is **always** `app`; change only `[package] name`.
- ❌ Assuming all config is env-only. ✅ Settings come from `.env` **and** typed `src/config/*.rs` sections.
- ❌ Building API clients or pools per request. ✅ `#[singleton]` on an async factory fn — the container builds once and shares it, discovering it without registration.
- ❌ `tokio::spawn` for background work — the task gets no context, so helpers such as `laravel::url::to()` panic inside it. ✅ `laravel::task::spawn`, or run the future inside `Application::scope`.
- ❌ Assuming an unparseable env var degrades silently. ✅ The application refuses to start and lists every invalid variable at once — fix all in one pass.
- ❌ Stringly-typed settings lookup scattered through handlers. ✅ Typed `Config` sections: a misspelled setting doesn't compile.
- ❌ Writing a service provider for your own application's startup code. ✅ `src/app.rs` has the same hooks (`with_services`, `booted`, …) and they always run after every package's provider.
- ❌ Running `cargo clean` with no flags when `.cargo/config.toml` sets `build-dir`. ✅ `cargo clean --workspace` — a bare `cargo clean` deletes the shared build cache for **every** Laravel application on the machine.
- ❌ Upgrading by hand-editing `Cargo.toml` and guessing what broke. ✅ Run the `upgrading-laravel-rust` skill, which reads the new crate's own `docs/upgrade.md`.
- ❌ Letting an agent write framework code from memory or a web search. ✅ Point it at the docs bundled in the installed crate (`.agents/skills/writing-laravel-rust-apps/scripts/docs-path.mjs`).
- ❌ Running `migrate` on every server of a multi-server deploy. ✅ Run it from one server only, before the new version serves traffic.
- ❌ Deploying without restarting the queue workers. ✅ A worker runs the code it was compiled with — restart workers on every deploy, like the server.

## Install and create

Requires Rust 1.99+ (via [rustup](https://rustup.rs)), Node.js LTS, and Git.

```shell
curl -fsSL https://laravel.com/install.sh | sh   # macOS / Linux; installs `laravel` into ~/.laravel/bin
laravel new example-app                          # choose Rust, or pass --rust
cd example-app
laravel dev                                      # app + queue worker + Vite Plus
```

Windows PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -c "irm https://laravel.com/install.ps1 | iex"
```

`laravel --version` must start with `Laravel CLI`. If it doesn't, Laravel Herd or the
Composer installer is shadowing it — check `which -a laravel` (`Get-Command laravel -All`
on Windows) and move `~/.laravel/bin` above the other entries.

New apps default to PostgreSQL:

```ini
DB_CONNECTION=postgres
DATABASE_URL=postgres://postgres@127.0.0.1/laravel
```

For SQLite, swap the Cargo feature to `database-sqlite` and point `.env` at a file:

```ini
DB_CONNECTION=sqlite
DATABASE_URL=sqlite://storage/app/database.sqlite?mode=rwc
```

Then `laravel migrate` (it offers to create a missing database). `?mode=rwc` tells SQLite to
create the file on first connect.

## Running locally

`laravel dev` runs the web server, a queue worker, and Vite's asset server together. While it
runs, saving a file in `src/`, `Cargo.toml`, `Cargo.lock`, or `.env` rebuilds and restarts the
server and worker, and refreshes the browser once the server is ready. Frontend edits in
`resources/` hot-reload through Vite, and template edits in `resources/views/` reload the page.

To run one process alone, use the `package.json` scripts:

```shell
npm run dev:server
npm run dev:queue
npm run dev:vite
```

Console commands run through the `laravel` CLI from any directory inside the project, such as
`laravel migrate` or `laravel route:list`; the CLI compiles first and shows the compiler's
output only when the build fails. Where the CLI isn't installed, run them through Cargo:

```shell
cargo run -- route:list
```

`laravel list` prints every command the application has. If the app broadcasts over WebSockets,
enable the `reverb` feature and run `laravel reverb:start` in another terminal alongside
`laravel dev`.

Before opening a pull request or handing off a change:

```shell
cargo test
cargo fmt
cargo clippy --all-targets
npm run types:check
npm run check
```

`cargo test posts` filters to one test or module; `npm run check:fix` applies the frontend lint
and formatting fixes it can.

## Application lifecycle

`src/main.rs` is just:

```rust
fn main() -> std::process::ExitCode {
    app::configure().run()
}
```

`src/app.rs` holds `configure()`, which calls `Application::configure()` and chains the
builders. The default listen address is `127.0.0.1:8000`; health checks answer at `/up`.

```rust
// src/app.rs
use laravel::prelude::*;

pub fn configure() -> ApplicationBuilder {
    Application::configure()
        .with_routing(|routing, _| {
            routing
                .web(routes::web::routes)
                .api(routes::api::routes);
        })
}
```

`laravel route:list` compiles the app and runs with the same configuration and services as
the server, so a route that fails to build fails there too.

### Startup sequence

Tests build the same application through `app::testing::create` in `src/testing.rs`. Whether it
serves requests or runs a test, Laravel assembles it in this order:

1. **Configuration.** Laravel reads the environment and `.env`. Service providers set their
   defaults, then your `src/config/` files run, so your values override a package's.
2. **Providers register.** Each package's provider registers its services and adds its routes,
   middleware, commands, and other definitions.
3. **Your application registers.** Laravel finds your `#[singleton]`/`#[bind]` services,
   listeners, and commands. Then `with_services`, `with_routing`, `with_middleware`, and the
   other callbacks in `src/app.rs` run, after every provider.
4. **Laravel checks the result.** An invalid environment variable, two conflicting routes, or a
   task scheduled for a missing command stops the application.

Then it boots: every provider's `boot` runs, followed by the `booted` callbacks in `src/app.rs`.
Booting happens once, before the first request or command, and every request and command after
that shares its services. An error from a boot hook stops the application before it handles
anything. **Booting does not build your services** — each is built the first time something asks
for it.

Per request: the HTTP kernel removes forwarded headers unless the request came through a trusted
proxy, assigns a request ID and a context, then global middleware run (host rejection, CORS,
string trimming) **before routing**, so method spoofing works. The router then matches the route;
an unmatched URI is served from `public/`, then the fallback route, then `404`. The matched route
runs its group's middleware (`web`: decrypt cookies, start the session, check CSRF, plus
`HandleInertiaRequests`; `api`: stateless by default — call `middleware.stateful_api()` to let a
first-party SPA's session cookie authenticate its API requests), then its own middleware, then the
handler. The response travels back out through the middleware in reverse order. A handler error or panic is
rendered into a response first, so middleware see an ordinary `404`/`500`.

### Where startup code goes

Your application doesn't need a service provider of its own. `src/app.rs` has the same hooks, and
they always run after every package's provider — put your startup code there. Service providers
are for packages you publish and share.

## Directory structure

| Path | Holds |
|---|---|
| `src/app.rs` | `configure()` — routing, middleware, providers, services |
| `src/routes/{web,api}.rs` | Route files, registered with `.web(..)` / `.api(..)` |
| `src/http/handlers/` | Handler modules (`posts.rs`, `photos/comments.rs`) |
| `src/http/middleware/` | Your own `#[middleware]` functions |
| `src/models/` | `#[model]` structs, policies, factories |
| `src/config/{database,cors,services}.rs` | Typed `#[config::section]` files |
| `src/console/mod.rs` | Commands and the schedule |
| `src/testing.rs` | `app::testing::create` for tests |
| `database/migrations/`, `database/seeders/` | Migrations and seeders |
| `resources/js/{app.tsx,pages/}` | Inertia entry and page components |
| `resources/views/app.html` | Root view |
| `resources/css/app.css` | Styles |
| `lang/` | Translations; not in a fresh app — create it when you add a language |
| `public/`, `storage/`, `bootstrap/ssr/` | Served files, writable storage, SSR bundle |
| `tests/` | Integration tests |

`src/config/` holds only three files in a fresh app: `database.rs`, `cors.rs`, `services.rs`.
Adding a new one requires a `mod` line in `src/config/mod.rs`.

Modules you add follow the same rule — declare the file in the module's `mod.rs` and the module
in `src/lib.rs`. Rust compiles only declared modules, so a forgotten `mod` line silently skips
the file and nothing in it runs. Usual ones: `src/jobs/`, `src/mail/`, `src/notifications.rs`,
`src/policies/`, `src/services/`, `src/features.rs`. Declare a module `pub` when tests need its
items.

## The prelude

```rust
use laravel::prelude::*;
```

Brings in `Request`, `Response`, `Redirect`, `Json`, `Query`, `StatusCode`, `Router`,
`Params`, `Session`, `Inject`, `Application`, `Valid`, `Authenticated`, the `route!` and
`redirect!` macros, `view` and `data!`, and the `Enum`/`Newtype` derives. It also adds
methods: `context`/`with_context`, `or_abort`, `can`/`authorize`, `features`,
`Rule::unique`/`Rule::exists`, string helpers (`snake`), date helpers (`is_past`), spans
(`5.minutes()`), `with_cookie`/`without_cookie`, and `load`/`with` for eager loading.

Those methods come from traits, so they only work in files that import the prelude. When the
compiler says `or_abort` doesn't exist, check the file's imports.

Everything else comes from its own module — `laravel::foundation::ServiceProvider`,
`laravel::view::View`. The prelude deliberately leaves out `Result` and `Error` so they don't
replace Rust's own.

Tests import `laravel::testing::prelude::*` instead: everything in the prelude plus the request
methods (`get`, `post`, …), `command`, the database assertions, and `json!`.

## Configuration files

A config file is a function marked `#[config::section]` that receives the environment and
returns one of the framework's sections:

```rust
// src/config/database.rs
use laravel::config::database::{ConnectionConfig, Database};
use laravel::config::{self, Env};

#[config::section]
fn database(env: &Env) -> Database {
    let mut database = Database::from_env(env);

    database.add_connection(
        "reporting",
        ConnectionConfig::new(env.get::<String>("REPORTING_DATABASE_URL").unwrap_or_default()),
    );

    database
}
```

Reading variables: `env.get("SESSION_LIFETIME").unwrap_or(120)` returns an `Option<T>`;
`env.require("STRIPE_KEY")` refuses to start when the variable is missing. Every problem is
listed at once:

```text
the environment is invalid:
  - `APP_DEBUG` is set to `maybe`, which is invalid: provided string was not `true` or `false`
  - `STRIPE_KEY` is required, but isn't set
```

Read config anywhere with `laravel::config()`, or take a section as a handler argument:

```rust
let config = laravel::config();
format!("Welcome to {}", config.app.name)
```

## Your own config sections

```rust
// src/config/services.rs
use laravel::config::Section;
use laravel::time::ExactDuration;

#[derive(Clone, Section)]
pub struct Stripe {
    /// Stripe's secret key.
    #[env("STRIPE_KEY", required)]
    pub key: String,

    /// The account to send payouts to, if any.
    #[env("STRIPE_ACCOUNT")]
    pub account: Option<String>,

    /// How long to wait for Stripe before giving up.
    #[env("STRIPE_TIMEOUT", seconds, default = 10)]
    pub timeout: ExactDuration,
}
```

No registration needed. `STRIPE_TIMEOUT=30` means 30 seconds; without the variable the
timeout is 10 seconds. Read it as `Section<Stripe>` in a handler or
`laravel::config().section::<Stripe>()` elsewhere.

## Feature flags

| Feature | Enables |
| --- | --- |
| `inertia` (default) | Inertia pages, in `laravel::inertia` |
| `minijinja` (default) | `.html` views in Jinja's syntax, rendered by MiniJinja |
| `database` | Enables the database layer; **needs a driver feature below** |
| `database-sqlite`, `database-postgres`, `database-mysql` | Connections for each driver, plus models (MySQL feature also covers MariaDB) |
| `redis` | Redis connections, plus the `redis` cache store, session driver, and queue driver |
| `s3` | S3-compatible file storage |
| `sqs` | The `sqs` and `cloud` queue drivers |
| `ses` | The `ses` mail transport |
| `opentelemetry` | Trace export over OTLP, configured by the `OTEL_*` variables |
| `reverb` | The `reverb:start` command for local WebSocket development |
| `search` | Full-text search over models; also needs `database` plus a driver |
| `ai` | The AI SDK (`laravel::ai`): agents, tools, structured output, streaming, images, audio, transcriptions, embeddings, classification — see `references/ai-sdk.md` |

## Cargo build artifacts and disk space

Cargo compiles every crate in the dependency graph from source, so artifacts can reach tens of
gigabytes across several applications, worktrees, or debug/release builds. New applications ship
two defaults that keep it down.

`.cargo/config.toml` points Cargo's intermediate build directory at one shared location:

```toml
[build]
build-dir = "{cargo-cache-home}/build/laravel-rust"
```

Compiled dependencies land in `~/.cargo/build/laravel-rust` (macOS and Linux), so each
application's `target/` holds only its own final binaries, and a second application or worktree
reuses what is already compiled. Remove the `build-dir` line to keep an application's artifacts
inside its own `target/`.

`Cargo.toml` trims debug information while keeping readable stack traces for your own code:

```toml
[profile.dev]
debug = "line-tables-only"

[profile.dev.package."*"]
debug = false
```

`line-tables-only` keeps file names and line numbers in panics and backtraces without writing
full variable tables; `debug = false` for third-party crates omits their symbols. Set
`debug = true` temporarily to inspect local variables in `lldb`/`gdb`.

Cleaning up:

| Command | Removes |
|---|---|
| `cargo clean --dry-run` | Nothing — previews what would be removed and how much space it reclaims |
| `cargo clean --workspace` | The current application's artifacts only; compiled dependencies stay in the shared cache |
| `cargo clean --release` | Only the release profile |
| `cargo clean` | The project's `target/` **and** the whole shared cache at `~/.cargo/build/laravel-rust` |

Because `build-dir` is shared, a bare `cargo clean` forces every Laravel application on the
machine to recompile its dependencies. Habits that keep caches lean: run `cargo clean` once after
each `rustup update`; remove unused toolchains with `rustup toolchain remove <name>`; enable only
the Cargo features you use; avoid local release builds; and watch both
`~/.cargo/build/laravel-rust` and `~/.cargo/registry`.

## Developing with AI agents

Every new application ships two instruction files and a `.agents/skills/` directory:

- `AGENTS.md` — the application's layout, verification commands, and conventions.
- `CLAUDE.md` — imports `@AGENTS.md`, so either file gives the same instructions.
- `.agents/skills/` — nine Agent Skills loaded on demand (since 0.7.0): `writing-laravel-rust-apps`,
  `database-and-models`, `validation-and-input`, `auth-and-authorization`,
  `queues-and-workflows`, `ai-sdk`, `testing-laravel-rust-apps`, `inertia-frontend`,
  `upgrading-laravel-rust`. When upgrading an existing app, add any newly introduced skill to
  the Skills section of `AGENTS.md` as well.

Update `AGENTS.md` and `.agents/skills/` as the application grows, so every session follows the
team's patterns. Because the crate bundles the complete Markdown guides for the installed
version, an agent reads the exact docs rather than memorized signatures:

```shell
node .agents/skills/writing-laravel-rust-apps/scripts/docs-path.mjs
```

That prints the docs directory for the current `Cargo.lock`; open `<docs>/documentation.md` and
the guide for the feature at hand before writing code. Cloud coding agents work well for the same
reason: compilation and full test suites run remotely, several tasks proceed in parallel, and
`cargo test` / `npm run check` give objective feedback the agent can act on.

## Upgrading

Laravel for Rust is in **beta**: releases before 1.0 may include breaking changes to APIs and
configuration. Every published release ships its own version-matched `docs/` inside the crate,
including a release-by-release `docs/upgrade.md`, and every new application includes the
`upgrading-laravel-rust` Agent Skill.

Because `docs/upgrade.md` is organized chronologically, an agent applies every version section
strictly newer than the starting version, oldest to newest, in a single pass. Following the
skill, it will:

1. Record the currently resolved `laravel-rust` version with `cargo pkgid laravel-rust` in
   **this checkout** — do not skip the upgrade because recalled memories say it was already
   merged; those often describe a different repository.
2. Check crates.io, edit the `laravel-rust` requirement in `Cargo.toml` (preserving enabled
   Cargo features) whenever crossing a `0.x` minor version, then run
   `cargo update -p laravel-rust` and confirm with `cargo pkgid laravel-rust` — `cargo update -p`
   alone respects Cargo's `0.x` semver rules and will not leave the old minor series. Bump companion crates that depend on
   `laravel-rust` (such as `halogen` / `halogen-react`) in lockstep: inspect their
   `[dependencies.laravel-rust]` in `~/.cargo/registry/src/*/<crate>-<version>/Cargo.toml` to find
   the earliest version requiring the target series, align their matching npm packages too, and
   check the new versions' Cargo features for removals before running `cargo update` — an obsolete
   feature in a dev-dependency blocks resolution even when the framework itself resolves cleanly.
   After bumping a companion crate, read the trait definitions your app implements in its `src/`
   before running `cargo check`: for example, Halogen 0.8 replaced the resource-generic
   `Action<R>` with a non-generic `Action` declaring `type Model`/`type User` (a blanket
   `ActionOf<R>` impl keeps resource registration working) and replaced the `contract-checks`
   dev feature with `testing`.
3. Locate the newly installed crate's `docs/` and read `docs/upgrade.md` in full.
4. Search the application for every breaking change between the two versions, apply the
   migrations that affect it, and sync local `.agents/skills/` with the target tag's official
   skills: download `https://codeload.github.com/laravel/rust/tar.gz/refs/tags/vX.Y.Z` (the
   `laravel/rust` tag ships `.agents/skills/`; the `laravel/rust-framework` tag does not), diff it
   against the repo's `.agents/skills/`, and copy only changed files so app-specific skills survive.
   Preserve exact upstream bytes (tarball extraction or `curl -fsSL -o`) — routing file contents
   through tool stdout can drop the trailing newline and create spurious diffs against upstream
   blob hashes; compare local files to the tag's git blob SHAs (`sha1("blob <len>\0" + bytes)`) to
   confirm an exact sync. For a small set of changed files, `gh api
   'repos/laravel/rust/contents/<path>?ref=vX.Y.Z' --jq .content | base64 -d > <path>` writes the
   exact blob straight to disk; enumerate the tag's files first with
   `gh api repos/laravel/rust/git/trees/vX.Y.Z?recursive=1 --jq '.tree[].path'`.
5. Run `cargo fmt`, `cargo clippy --all-targets`, `cargo test`, and `cargo run -- route:list`,
   plus `npm run build` when the app has frontend assets, then report what changed plus any
   behavioural or `.env` defaults worth reviewing. When a check fails, stash only the manifests
   (`git stash push Cargo.toml Cargo.lock`) and rerun it on the base version before attributing it
   to the upgrade; for test binaries sharing one SQLite database, distinguish parallel-state flakes
   with `cargo test --test <target> -- --test-threads=1`.

The prompt is just "Upgrade Laravel to the latest version." (or a specific release). For an
application created before the skill existed, install it first:

```text
Download https://raw.githubusercontent.com/laravel/rust/0.x/.agents/skills/upgrading-laravel-rust/SKILL.md into .agents/skills/upgrading-laravel-rust/SKILL.md, list `upgrading-laravel-rust` under the Skills section of AGENTS.md if it isn't already there, and then follow that skill to upgrade this application to the latest release of laravel-rust.
```

Commit `.agents/skills/upgrading-laravel-rust/SKILL.md` so later upgrades only need a short
prompt.

### Breaking changes by release

**v0.7.0** — from `docs/upgrade.md`:

- `config::app::App` gained `asset_url: Option<String>` — add `asset_url: None` or
  `..App::from_env(env)` to exhaustive struct literals. Search `App {` in `src/config/` and `tests/`.
- Behavioural: `ASSET_URL` is now honoured at runtime for built Vite assets — upload `public/build`
  to the CDN or remove the variable before deploying. AI conversations keep a reference to files
  attached from a storage disk or local path and re-read them on later turns (keep them for the
  conversation's lifetime; uploads are still saved with the message). OpenAI-compatible providers
  now receive PDFs, audio, and other files — a non-image can't be attached by URL, so
  `Attachment::from_url` returns an error for one (attach its contents instead). `web_search()`
  domain filters are honoured by OpenAI and xAI; Gemini fails when a domain filter is present.
  Typesense errors on `null` filters (index a boolean such as `has_author`); Meilisearch still
  supports `is_null`/`is_not_null` but errors comparing a range or list with `null`.
  `workflow:recover` waits until a run is 15 minutes overdue before requeueing. `SQS_REGION`
  overrides `AWS_DEFAULT_REGION` for the `sqs` connection.
- New applications ship updated `.agents/skills/` (the authentication skill covers two-factor
  authentication, personal access tokens, and password confirmation); upgrading the framework
  doesn't change the skills in your repository, so ask your coding agent to update them.

**v0.6.0** — from `docs/upgrade.md`:

- New English plural/singular rules change some default table names and resource route parameters
  (code still compiles — check before deploying): `Feedback` → `feedback`, `Medium` → `media`,
  `Schema` → `schemas`, `CameraLens` → `camera_lenses`, `Travel` → `travel`, `Energy` → `energies`;
  parameters `caches` → `{cache}`, `media` → `{medium}`, `data` → `{data}`, `lenses` → `{lens}`.
  Keep a table with `#[model(table = "feedbacks")]`; `constrained` follows the same rules — use
  `table.foreign_id("feedback_id").references("feedbacks")`; `plural`/`singular` return the new
  spellings. Search `#[model]` structs without `table`, `.constrained()`, `resource!`,
  `.plural()`, `.singular()`.
- `isolation_lock_expires_at` is now `isolated_for` (the old name is ignored, so the lock expires
  after the default hour).
- `RelationCount` is now `RelationAggregate<u64>` (`User::posts.count()`/`count_where`); calls such
  as `.count().ge(3)` don't change — only named types in signatures.
- Config structs gained fields (use `..T::from_env(env)` in exhaustive literals): `S3Disk`
  (`server_side_encryption`, `kms_key_id`, `bucket_key_enabled`, `storage_class`), `Mail` (`tries`,
  `backoff`), `Anthropic` (`headers`), `Cloud` (`error_monitoring`, `command_uuid`).
- AI SDK types gained fields: `Step`/`StepResponse` `raw_usage` (`serde_json::Value::Null`),
  `ProviderError` `usage` (`None`), `Event::StreamStart` `conversation_id` (`None`; `..` in a match
  pattern also works).
- `#[derive(Authenticatable)]` now adds a `token_can` method (rename a clashing method) and treats
  a field named `two_factor` as two-factor credentials (rename a field used for something else and
  keep its column with `#[column("two_factor")]`).
- `#[validate(distinct)]` on a single-value field is now a compile error — put it on the list and
  name the field: `#[validate(distinct(email))]` on `invitees: Vec<Invitee>`.
- Behavioural: `attempt`/`validate` allow five attempts per minute per login and client network
  without calling `throttle` (delete your own `rate_limit::attempt` code; JSON clients get `429`
  instead of `422` when throttled). PostgreSQL `table.ip_address(..)` creates `inet` — use
  `std::net::IpAddr` fields (a `String` fails on a fresh database such as the test one) or
  `table.string("ip_address").length(45)`. MySQL/MariaDB `upsert` now fails with a unique violation
  when a row conflicts on a unique index other than the named columns. `zh_TW`/`zh_HK` no longer
  read `lang/zh.json` — add `lang/zh_Hant.json`.
- New guides: `api-authentication` (personal access tokens, scopes, SPA session auth) and
  `two-factor-authentication`.

**v0.5.0** — from `docs/upgrade.md`:

- Dispatching a job now returns an `Option` (0.5.0): `queue::dispatch(job).await?` → `Option<JobId>`,
  `queue::bulk(jobs).await?` → `Vec<Option<JobId>>`, `queue::chain(jobs).await?` →
  `Option<ChainDispatched>`. `None` means a unique job was skipped because its lock is held; a
  non-unique job always returns `Some`. Calls that ignore the result don't change; anything that
  stores/returns the ID must handle `None`. Search for `JobId`/`ChainDispatched` and `let` bindings
  of the three calls.
- `retry_on_lost_connection` has been removed: Laravel retries reads and writes once on a new
  connection after a lost connection (not cursors, not inside a transaction; a committed write
  can be applied twice — protect such writes with a unique index). Delete each call; search `src/`,
  `database/`, `tests/`.
- `config::app::App` gained `locale` and `fallback_locale` (from `APP_LOCALE`/`APP_FALLBACK_LOCALE`,
  both default `en`). Struct literals listing every field no longer compile — add both or
  `..App::from_env(env)`.
- Behavioural: IPv6 guest rate limits and login throttling count a `/64` network as one client
  (IPv4 stays per address); build custom keys with `request.ip_network()`. `Auth::validate` now
  works on routes without a session when a session guard is registered. `update!`/`UpdateBuilder`
  keep an explicit `updated_at` equal to the stored value.
- New: AI SDK (`ai` feature), Localization (`lang/` JSON files, `lang::get!`/`lang::choice!`,
  `lang:publish`), text embeddings in `db::vector`/`similar_to`/search when `ai` is enabled.

**v0.4.0** — from `docs/upgrade.md`:

- Validation choices are arrays: `one_of(["draft", "published"])`, `not_one_of([..])`,
  `contains([..])`, `doesnt_contain([..])`; enum variants may be passed directly
  (`one_of([Visibility::Draft, Visibility::Published])`). Conditional rules match any value in an
  array/vec/slice; to compare a whole array use `required_if(ids, json!([1, 2]))`.
- `#[model]` structs gain a `load_where` method — rename any field/method of that name (keep the
  column with `#[column("load_where")]`).
- `laravel::str::Ulid` is its own lowercase type: `Ulid::new()` → `laravel::str::ulid()`, it
  displays/serializes/stores lowercase and parses either case. Existing uppercase keys on
  PostgreSQL/SQLite no longer match — lowercase stored keys and referencing columns in a migration
  (`UPDATE posts SET id = lower(id)`); convert to/from the `ulid` crate's `ulid::Ulid` (v3) for
  `increment()`/`with_source`.
- `TypesenseEngine` gains `embedding_api_key` (from `TYPESENSE_EMBEDDING_API_KEY`) — use
  `..TypesenseEngine::from_env(env)` in struct literals.
- Scoped route bindings now require a relationship: nested `{child:key}` params (or
  `scope_bindings`) between unrelated models return `500` naming both models — add the
  relationship, or call `.without_scoped_bindings()` on the route/group. A hand-written
  `RouteModel` fails as a scoped child.
- `RequestGuard::user` takes `&mut Request`.
- `S3Disk` gains `prefix` (`AWS_PREFIX`), `connect_timeout`, `timeout` — use
  `..S3Disk::from_env(env)` or `..S3Disk::new(bucket, region)`.
- Remember-me cookies now carry and check an expiration date; cookies from 0.3 have none, so
  remembered users sign in again when their session expires.
- `first_or_create` / `update_or_create` now require a lookup condition at compile time.

**v0.3.0** — the database layer dropped `sqlx` for its own driver layer over `tokio-postgres`,
`mysql_async`, and `rusqlite`:

| Before | After |
|---|---|
| `laravel::db::AnyConnection` | `laravel::db::Connection` |
| `laravel::db::AnyTransaction<'_>` | `laravel::db::Transaction<'_>` |
| `laravel::db::AnyQuery<'_>` | `laravel::db::Query<'_>` |
| `laravel::db::AnyRow` | `laravel::db::Row` |
| `laravel::db::AnyQueryResult` | `laravel::db::QueryResult` |
| `laravel::db::AnyResultSet` | `laravel::db::ResultSet` |
| `laravel::db::connection_for::<DB>(name)` | `laravel::db::connection(name)` |
| `laravel::db::default_connection_for::<DB>()` | `laravel::db::default_connection()` |
| `laravel::db::sqlx::AssertSqlSafe` | `laravel::db::AssertSqlSafe` |
| `laravel::db::sqlx::Error` | `laravel::db::DatabaseError` |
| `sqlx::postgres::PgConnectOptions` | `laravel::config::database::PostgresOptions` |
| `sqlx::mysql::MySqlConnectOptions` | `laravel::config::database::MySqlOptions` |
| `sqlx::sqlite::SqliteConnectOptions` | `laravel::config::database::SqliteOptions` |

`laravel::db::sqlx` and `laravel::db::Backend` are gone; migration signatures take
`&mut Transaction<'_>` or `&Connection`. CSRF failures are now `403` with
`laravel::http::middleware::TokenMismatch` and `X-CSRF-Error: token-mismatch` instead of `419`
(the built-in `419 => "Page Expired"` override was removed). Fallbacks handle only `GET`/`HEAD`;
unknown API URIs and wrong methods on API routes answer JSON `404`/`405`; idle connections close
after 75 seconds.

**v0.2.0** — `laravel::db::migrations!` became a module-level declaration:

```rust
// Before (src/app.rs)
.with_migrations(laravel::db::migrations!("database/migrations"))

// After (src/app.rs)
laravel::db::migrations!(fn migrations = "database/migrations");

.with_migrations(migrations())
```

`laravel::db::schema!(..)` did not change. Sticky database connections now default to `true`
(`DB_STICKY=false` or `.sticky(false)` opts out), zero `Decimal` values keep their scale when
displayed or serialized, the JSON key byte budget is ten times the route's `LimitBody`, and the
database queue `jobs` index became `(queue, id)`.

## Deployment

```shell
cargo build --release
npm run build          # npm run build:ssr if INERTIA_SSR=true, then `node bootstrap/ssr/app.js`
```

The binary lands in `target/release/`, named after the project. Always deploy a release build.

Put these next to the binary on the server, and start it from the application directory:

| Path | Holds |
|---|---|
| `public/` | The assets `npm run build` writes to `public/build/` |
| `resources/views/` | Your views and the root view every page renders in |
| `lang/` | Your translations, if the application is translated |
| `storage/` | Files the application writes — uploads, log files |
| `bootstrap/ssr/` | The SSR bundle, if you use server-side rendering |

If a process manager starts the binary elsewhere, set `APP_BASE_PATH` to the application
directory — setting it in `.env` does not work, because Laravel reads `.env` from the directory
it starts in.

```ini
APP_ENV=production
APP_DEBUG=false
APP_KEY=base64:...
APP_URL=https://example.com
DATABASE_URL=postgres://app:***@db.internal/example
SERVER_HOST=0.0.0.0
SERVER_PORT=8000
```

Generate a production key with `./example-app key:generate --show`; never reuse the local one.
Always set `APP_DEBUG=false`: with debug on, errors render the error, its causes, the route, and
the request for anyone to see.

Run `./example-app` with no arguments to serve. Run it under a process manager (systemd or the
container platform) so it starts with the machine and restarts if it stops; a new version means
replacing the binary and restarting the process.

| Variable | Default | Meaning |
|---|---|---|
| `SERVER_HOST` / `SERVER_PORT` | `127.0.0.1:8000` | Listen address; use `0.0.0.0` in a container |
| `SERVER_SHUTDOWN_TIMEOUT` | 20 seconds | How long `SIGTERM`/Ctrl+C lets in-flight requests finish; anything still running gets `503` |
| `SERVER_MAX_CONNECTIONS` | 8,192 | Concurrent TCP connections, idle keep-alive and event streams included; `0` disables the limit |
| `SERVER_IDLE_TIMEOUT` | 75 seconds | Closes connections that send no request; `0` disables it |
| `SERVER_BODY_TIMEOUT` | 60 seconds (16 KB/60 s average) | Fails a request whose body arrives slower than 16 KB per 60 s with `408`; `0` disables |

Keep `SERVER_SHUTDOWN_TIMEOUT` below your process manager's kill grace period, and
`SERVER_IDLE_TIMEOUT` above the upstream idle timeout of any proxy in front of the server.
During shutdown, event streams close immediately, ticks stop scheduling, and a tick marked
`run_on_shutdown` runs once after active requests and background work finish.

Behind a load balancer, trust its range in `src/app.rs` so `request.ip()` is the client's address
and generated URLs start with `https://`:

```rust
.with_middleware(|middleware, _| {
    middleware.trust_proxies(["10.0.0.0/8"]);
})
```

Health checks answer at `/up` with a `200` once the application has started; change the path with
`routing.health("/up")` if it clashes with a route.

Run `./example-app migrate --force` before the new version serves traffic — `migrate` asks for
confirmation in production, and on several servers you run it from one of them only.

Run at least one `./example-app queue:work` under the process manager, and restart the workers on
every deploy. For scheduled tasks, one cron entry runs the scheduler every minute:

```shell
* * * * * cd /path/to/example-app && ./example-app schedule:run >> /dev/null 2>&1
```

If the schedule has sub-minute tasks, run `./example-app schedule:interrupt` once the new build is
in place, so a `schedule:run` that is already repeating them stops instead of running the previous
build until the end of the minute.

A local `storage/` directory belongs to one server, and many hosts erase it on every deploy — keep
uploads in object storage (Laravel Cloud Object Storage, or an S3-compatible disk with the `s3`
feature) in production.

On Laravel Cloud, the application listens on the address and port Cloud gives it — no
`SERVER_HOST`/`SERVER_PORT` — and each environment gets its own `APP_KEY`. Add
`cargo build --release` and `npm ci && npm run build` to the build commands, and
`example-app migrate --force` to the deploy commands; Cloud runs deploy commands once per deploy
however many instances there are. Replace `example-app` with the `name` in your `Cargo.toml` — Cloud
copies the binary to `/var/www/bin` and adds it to `PATH`, so `example-app migrate:status` runs from
the environment's **Commands** tab. Enable `sqs` and set `QUEUE_CONNECTION=cloud` for managed
queues, use Cloud's managed Reverb instead of `reverb:start`, and turn on the **Scheduler** toggle
instead of a cron entry. With several instances, mark once-only tasks `on_one_runner` and point
`CACHE_STORE` at a shared store such as `database`.

Guides: <https://laravel.com/rust/docs/installation> ·
<https://laravel.com/rust/docs/development> ·
<https://laravel.com/rust/docs/configuration> ·
<https://laravel.com/rust/docs/structure> ·
<https://laravel.com/rust/docs/lifecycle> ·
<https://laravel.com/rust/docs/prelude> ·
<https://laravel.com/rust/docs/upgrading> ·
<https://laravel.com/rust/docs/deployment>
