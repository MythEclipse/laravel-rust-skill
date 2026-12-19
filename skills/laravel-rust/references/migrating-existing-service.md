> Verified against the laravel-rust 0.4.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-19 — re-verify before relying on signatures if the project pins a different 0.4.x.

# Migrating an existing Rust service to one Laravel Rust crate

Use this when porting an existing Axum/workspace service into a single Laravel Rust app, matching
the shape of the user's reference applications (TeleUploader, GitFerrum, GMW): one package at the
repository root, `[lib] name = "app"`, `laravel-rust` owning the lifecycle, and no `apps/`
workspace.

## Procedure

0. **Scaffold from the official starter, do not hand-write the skeleton.** The user requires
   `laravel new example-app --rust` (current CLI scaffolds laravel-rust 0.4.x). Run it in a
   scratch dir, copy its `Cargo.toml` feature set, `src/app.rs`, `src/routes/`, `src/testing.rs`,
   `resources/`, `.env.example` conventions into the repo, then port the old code into that
   shape. Check the starter's `src/app.rs` for `.with_routing(...).with_middleware(...).with_ticks(...)`
   and mirror it.
1. **Freeze the contract before touching code.** Capture the current route inventory (method +
   path), merged OpenAPI JSON, golden wire fixtures, every environment variable the running
   service reads, the baseline passing-test count, and the release binary's dynamic links
   (`ldd`). These are the parity gates for every later slice.
2. **Read the pinned framework docs and the reference apps.** Use the `docs/` bundled in the
   installed crate, not memory or `main`. Inspect a reference app's `Cargo.toml`, `src/app.rs`,
   `src/config/`, `src/testing.rs`, deploy script and package scripts so the new tree uses the
   same conventions rather than a new architecture.
3. **Flatten the workspace first, still on the current stack.** Move member sources to root
   `src/`, replace the workspace manifest with a root `[package]`, set `[lib] name = "app"`,
   rename imports/tests from the old library name, delete `apps/`, and update Docker, CI,
   lefthook, version-bump and deploy scripts. Gate this mechanical slice on the existing test
   suite and a release build. Isolating this churn makes the framework port debuggable.
4. **Add the framework skeleton.** `src/main.rs` (`mimalloc` + `app::configure().run()`),
   `src/lib.rs`, `src/app.rs`, `src/config/*`, `src/routes/{web,api}.rs`, `src/http/middleware/`,
   `src/testing.rs`. Port `/health` first, then wire logging/tracing, request context, graceful
   shutdown, CORS and compression. Keep legacy env names accepted by typed config sections.
5. **Port the HTTP surface in risk slices.** Simple feature groups first, scraper groups second,
   download/subprocess groups third, dashboard/telemetry last. Keep parsing, repositories and
   use cases in feature-owned modules; move only the HTTP adapter into `src/http/handlers/`.
   Preserve path, method, query names, status code, headers and JSON shape for every endpoint.
6. **Replace infrastructure with framework primitives, in this order:** custom router/plugin
   registry → explicit routes; custom validation → `#[laravel::input]`/`#[laravel::query]` +
   `#[validate]`; custom cache/Redis manager → `laravel::cache`/`laravel::redis`; custom
   cron/queue → `with_ticks` or `#[schedule::tasks]` + jobs; custom HTML strings → MiniJinja
   views; `Command::new` subprocess wrappers → `laravel::process::Process` or a singleton
   service. Keep third-party crates where the framework is not a replacement (HTML parser,
   `reqwest`, `rayon`).
7. **Preserve observability and persistence contracts.** Route-template counters, status JSON
   fields, Redis key prefixes/hash layout, staleness semantics and homepage HTML markers are
   part of the contract, not implementation details. Port them with tests before deleting the
   old modules.
8. **Update deploy/CI last, then cut over.** Add runtime views/assets to the deploy payload, set
   `APP_BASE_PATH`, update the systemd unit if needed, update version parsing to the root
   `[package]`, and keep the previous release for rollback. Merge only when the full parity
   suite is green; deploy on a branch and smoke-test the live surface.

## Pitfalls

- **Framework validation defaults do not match a legacy JSON API.** Validation failures and
  redirects can arrive as 422 or a redirect while the old service returned 400 with its own
  envelope. Register a custom error renderer and test every error path before porting handlers.
- **Framework CORS defaults to `api/*`.** A service with root-level routes (`/download`,
  `/tool`, `/image`) loses cross-origin access unless CORS is configured globally or the paths
  are widened. Test a preflight request.
- **`inventory`-style self-registration disappears.** Explicit framework routes have no built-in
  route→OpenAPI→dashboard linkage. Use one metadata registry or a per-feature route descriptor
  and add a parity test that every mounted route is documented once and every documented route
  is mounted.
- **Do not add a database feature just because the starter has one.** The crate's default
  features are `inertia` + `minijinja`; `database` is optional and only needs a driver when
  enabled. A stateless service should verify `cargo check` without `database-*` before adding
  tables or migrations it does not use.
- **Views are runtime files, not embedded assets.** MiniJinja reads `resources/views` relative
  to `APP_BASE_PATH`; an artifact deploy that only ships the binary will serve 404/500 for the
  homepage. Ship `resources/views` (and `public/` if used) and set `APP_BASE_PATH`, or use a
  compile-time embedded template and document the trade-off.
- **Do not introduce a queue worker or scheduler process for a no-op job.** If the old service
  ran a daily trigger in-process, a framework tick with a UTC time guard preserves behavior
  without a new systemd unit. Add `schedule:work`/`queue:work` only when real queued work exists.
- **Optional Redis needs an explicit failure policy.** Confirm how the chosen cache store behaves
  when Redis is down; a read/write failure must not fail requests if the old service degraded to
  in-process counters. Keep the old key format and a final shutdown flush.
- **Audit dead code instead of porting it.** Unmounted middleware, unused event buses, no-op DB
  initializers and unused config sections add compile surface and hide real dependencies.
  Delete them after an audit, not by reflex during the port.
- **Never silently rename production environment variables.** Accept legacy names in typed
  config sections, document the mapping, and verify the live unit/drop-in before removing one.
  Read the real production env **names** without printing values (e.g. `bws-env <app>` piped
  through `sed -E 's/=.*//'`, or a systemd unit cat) — a legacy deploy often sets `APP__SERVER_PORT`,
  `APP__ENVIRONMENT`, `APP__REDIS_URL`, `APP__URLS__SITE_URL` and no `APP_URL`/`APP_KEY`. Map them
  in `src/config/{server,app}.rs` (`Server::from_env(env)` then override `server.port`; `App::from_env(env)`
  then set `app.url` and derive `app.key`).
- **Route telemetry needs matched-route metadata.** A global middleware sees no matched route;
  attach the middleware to a route group (`route.middleware(telemetry_middleware).group(|route| { .. })`)
  so `req.current_route()` is populated, and keep the OpenAPI/catalog parity test.
- **Verify the deployed service, not just CI green.** After the deploy workflow succeeds:
  check `systemctl is-active`, `NRestarts`, `readlink -f /opt/<app>/current`, the binary dir
  contents (payload now needs `resources/`), `/health` version equals the new version, one
  request per route family through localhost and through the public reverse-proxy hostnames,
  plus CORS preflight, gzip and `Cache-Control: no-store` on the dashboard.
- **Pre-push version-bump hooks stop the first push on purpose.** `git push` fails once after
  the hook commits the bump; push again to send the bump commit. Do not force-push or amend.
- **Dashboard health verdict must follow the latest call, not lifetime error rate.** Counters
  persisted across restarts (Redis) mean an endpoint that failed days ago and now returns 200
  still showed `error` with 88% lifetime 5xx. Verdict = last status code (`>=500` error,
  `>=400` warn) unless stale; keep the lifetime error rate as a displayed number only.
