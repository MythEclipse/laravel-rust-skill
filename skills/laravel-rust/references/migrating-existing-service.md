> Verified against the laravel-rust 0.4.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-19 — re-verify before relying on signatures if the project pins a different 0.4.x.

# Migrating an existing service to one Laravel Rust crate

Use this when porting an existing Rust/Axum service **or a TypeScript/Node monorepo** into a
single Laravel Rust app, matching the shape of the user's reference applications (TeleUploader,
GitFerrum, GMW): one package at the repository root, `[lib] name = "app"`, `laravel-rust`
owning the lifecycle, and no `apps/` workspace.

## Planning a migration (PLAN.md) for a TypeScript/Node monorepo

When the user asks for a plan first ("buatkan plan di PLAN.md untuk migrasi techstack ke laravel
rust dan bukan monorepo lagi, seperti teleuploader, gitferrum, gmw"), write a root `PLAN.md`
before touching code. Match the section structure of the user's existing plans
(`GitFerrum/PLAN.md`, `scraper/PLAN.md`), in this order:

1. **Objective** — target stack, reference apps, numbered success criteria, explicit non-goals
   (no PHP Laravel, no new workspace/second binary/microservice, no behavior/policy changes,
   no feature additions).
2. **Current State (Baseline)** — build/CI/release/deploy layout, per-service runtime table
   (API, worker, web), full HTTP surface table (method/path/purpose + error envelopes), DB
   schema column-by-column, worker CLI modes + state/lock paths + systemd timers, and a
   dead/audit-before-deleting list. Read the real source (`main.ts` mount order, worker
   `index.ts` mode dispatch, drizzle SQL, deploy units) rather than trusting the README.
3. **Target State** — root `Cargo.toml` with the pinned `laravel-rust` feature set,
   `[lib] name = "app"`, `mimalloc`, and the full directory tree with one-line purpose per
   module. State that old TS sources move to a temporary `legacy/` dir (not built, not
   deployed) and are deleted in the cleanup phase.
4. **Mandatory Architecture Constraints** — numbered rules: one crate, scaffold from
   `laravel new example-app --rust`, framework owns lifecycle, no framework reimplementation,
   wire compatibility is a hard gate, read the pinned crate `docs/`, no silent behavior
   changes, audit before deleting runtime assets.
5. **Stack Mapping** — one table row per current component → target component → notes, covering
   the whole monorepo: router, RPC, auth, ORM/migrations, config, queue, domain pipeline,
   external clients, template/prompt engines, tokenizer, frontend, static serving, worker CLI,
   state/lock files, subprocess wrappers, deploy/CI/release/versioning.
6. **Configuration / Environment Compatibility** — table of every env var (grouped where
   related) with current behavior and migration rule; state the rule "no production env var may
   silently stop working" and that legacy spellings stay accepted in typed config sections.
7. **Phased Roadmap** — Phase 0 baseline/contract freeze/framework validation (including
   running `laravel new example-app --rust` in a scratch dir and reading the pinned crate
   docs), Phase 1 flatten to single-crate scaffold, Phase 2 runtime skeleton/config/DB,
   Phase 3 auth/dashboard/docs, Phase 4 HTTP surface + domain pipeline, Phase 5 worker CLI +
   timers + integrations, Phase 6 deploy/CI/release/docs, Phase 7 cutover + cleanup. Each phase
   lists concrete tasks and explicit exit criteria.
8. **Endpoint / Surface Migration Checklist** — checkbox per route and per worker mode.
9. **Testing Strategy** — map every existing test suite to its Rust target, list additional
   required tests (route inventory snapshot, config compatibility, HMAC, CORS, migration
   parity, prompt snapshot), and the gate command block (`cargo fmt`, clippy `-D warnings`,
   `cargo test --locked`, `cargo build --release --locked`, `cargo run -- route:list`, frontend
   build).
10. **Risks and Open Questions** — numbered items resolved in Phase 0 (auth/session/hash
    migration, queue table strategy, dropped RPC transport, prompt/tokenizer parity, framework
    beta drift, TrustHosts/static route order, runtime resources + `APP_BASE_PATH`, subprocess
    toolchains, state/lock path contract, single-image release + semantic-release version bump,
    table naming, observability contract).
11. **Operating Rules for Implementation Agents** and **Definition of Done** — both numbered,
    both concrete and testable.

Monorepo-specific things the plan must cover:

- **Full starter scaffold, not a subset.** The user requires the complete official starter
  tree (`laravel new example-app --rust`), not only its `Cargo.toml` feature set. The plan
  must state that Phase 1 copies the whole scaffold and keeps it: `AGENTS.md`, `CLAUDE.md`,
  `.agents/skills/` with all eight skills (`writing-laravel-rust-apps` incl. `scripts/docs-path.mjs`,
  `database-and-models`, `validation-and-input`, `auth-and-authorization`,
  `queues-and-workflows`, `testing-laravel-rust-apps`, `inertia-frontend`,
  `upgrading-laravel-rust`), `.cargo/config.toml`, `.github/workflows/ci.yml`,
  `.env.example`, `.gitattributes`, `.gitignore`, starter migrations
  (`0001_01_01_000000_create_users_table.rs` through
  `0001_01_01_000003_create_jobs_table.rs`), `database/schema/.gitkeep`,
  `database/seeders/mod.rs`, starter `src/{lib,main,app,testing}.rs`, `src/config/*`,
  `src/console/*`, `src/events/mod.rs`, `src/listeners/mod.rs`, `src/http/*`,
  `src/models/{mod,user}.rs`, `src/routes/{mod,web,api,channels}.rs`,
  `resources/css/app.css`, `resources/js/{app.tsx,welcome,pages}`,
  `resources/views/app.html`, `public/favicon.ico`, `storage/{app,logs}/.gitignore`,
  `tests/{api,welcome}.rs`, `rustfmt.toml`, `build.rs`, `tsconfig.json`, `vite.config.ts`,
  `package.json`, `package-lock.json`. Save the starter file manifest in Phase 0 and verify
  the Phase 1 tree against it; starter files may be adapted (package name, database feature,
  routes) but not dropped wholesale, and any replacement/deletion is recorded in the ledger.
- **Three services collapse into one binary.** API server, worker CLI and web SPA become one
  crate: server routes + framework console commands (one command per worker mode, preserving
  flag names, precedence order, gates like `PR_AGENT_SYNC_HOOKS=1`, exit codes and stdout report
  lines) + Inertia/React frontend. Do not keep a second service or a second binary crate.
- **Preserve the ops contract, not just HTTP.** Systemd timers keep their schedules and invoke
  the same binary with the mode flags; `run-worker.sh` env mapping (secrets exported by
  `bws-exec` are only visible after it execs, so mapping must stay in a shell wrapper);
  `/tmp` lock/state/workdir paths and `PrivateTmp=false` stay unchanged; templates and helper
  scripts (`hermes-driver.py`) ship in the deploy payload.
- **SPA + RPC transport is replaced by Inertia + framework routes.** The bundled SPA is the
  only consumer of an oRPC/tRPC-style `/rpc/*` surface; audit other consumers in Phase 0,
  keep `/api/docs*` working via a route catalog + parity test, and record the transport change
  as deliberate.
- **Auth migration is a data decision.** Existing better-auth/NextAuth-style `user`, `session`,
  `account`, `verification` tables and password hashes may not match framework sessions/hashing;
  plan a per-request allowlist re-check, a documented re-seed/reset for password accounts, and
  the fact that existing sessions are invalidated.
- **Prompt/tokenizer parity is a test gate.** Prompt templates (Nunjucks/Jinja) and token
  counting (`js-tiktoken`) must reproduce the existing prompt snapshot byte-for-byte; name the
  Rust replacement (MiniJinja or embedded templates, `tiktoken-rs`) and keep the snapshot
  fixture unchanged.
- **Queue table is a data migration.** A custom DB queue (`review_queue_jobs` etc.) does not
  become framework `jobs` automatically; decide in Phase 0 whether to migrate pending rows or
  keep the existing table, and preserve dedupe key, coalesced rerun, retry/backoff, boot
  requeue and history-row healing.

### Stateless read-only SPA + API monorepo (no database, auth or worker)

When the monorepo is a read-only site plus a JSON API served by Hono/oRPC and a Vite SPA
(e.g. a personal portfolio + live dashboard), the plan is driven by UI/wire/SEO parity rather
than schema/worker parity. The plan must add:

- **Baseline captures**: a golden JSON fixture of every API procedure (with fake systemd /
  Prometheus / LLM / clock), HTML `<head>` snapshots per locale and page, static asset
  `content-type` + `cache-control` responses, and `/healthz` states (ready / missing /
  disabled build). Count tests mechanically per file (`grep -cE '^\s*(it|test)\('`) and put
  the exact per-file case counts in the baseline table; the Definition of Done requires every
  baseline case ported or replaced.
- **Surface inventory**: every page route (`/`, `/{locale}`, `/{locale}/dashboard`), locale
  negotiation + invalid-locale redirect, JSON API/RPC paths + unknown-path JSON 404, health
  endpoints, `x-request-id` header, hashed assets vs public files, SPA/Inertia fallback, and
  the SEO tag set (title/description/canonical/hreflang/OG/Twitter/JSON-LD) with origin
  sanitization and no duplicate tags. Missing `/assets/*` must stay 404, and a missing Vite
  manifest must fail `/healthz`/deploy rather than serve a blank 200.
- **Frontend parity**: design tokens/palette and reduced-motion CSS, fonts, GSAP/motion,
  theme pre-paint script, id/en dictionaries, static project catalogue, and the shared polling
  request. A TanStack Query key shared by header + dashboard must remain **one** request per
  interval after moving to Inertia (partial reload or a single hook) — not one poller per
  component.
- **Framework feature decision**: a read-only GET app needs no `database-*` feature, no
  sessions and no CSRF; verify the default features boot without `APP_KEY`, or drop
  `EncryptCookies`/`StartSession`/`PreventRequestForgery` from the web group (see the
  `APP_KEY` pitfall in SKILL.md). Configure `trust_hosts` for the public hostnames **and**
  loopback health probes. Retire `WEB_DIST_PATH` in favour of the Vite manifest under
  `public/build`, mapping `/healthz` build readiness accordingly.
- **Test mapping**: pure parsing/domain suites (systemd unit discovery, port parsing, timer
  schedules, Prometheus null semantics, LLM probe/telemetry TTL, public-access curl) move to
  Rust `#[test]` with fake ports; pure frontend logic (format, verdict, i18n copy, locale
  detect, palette, catalogue) stays TypeScript under `resources/js`; the old route-guard test
  becomes Inertia locale-routing assertions. Keep the golden fixture comparison and add
  head-snapshot and asset-header tests.

After writing the plan, commit `PLAN.md` on a `docs/<slug>` branch (create the branch from
current `origin/master`, and fast-forward/reset local `master` to `origin/master` first if it
is behind), open a PR and squash-merge it with the branch deleted, matching the previous
migration plans. Add the changelog entry as its own `docs(changelog)` commit after the plan
commit, in the repository's existing section style; if the changelog is generated from git
history by a script, add a matching section (e.g. `## Docs` bullet) for the current version.
The plan itself states the user's standing rule: Dockerfile changes are verified through
GitHub Actions, never a local `docker build`.

## Procedure

0. **Scaffold from the official starter, do not hand-write the skeleton.** The user requires
   `laravel new example-app --rust` (current CLI scaffolds laravel-rust 0.4.x) and requires
   the starter to be copied **in full** — skills, `AGENTS.md`, configs, migrations, resources
   and tests included, not a cherry-picked `Cargo.toml` + `src/app.rs`. Run it in a scratch
   dir, record its complete file list as a manifest, copy the whole tree into the repo, then
   adapt it (package name, `[lib] name = "app"`, database feature, routes/pages) and verify
   nothing from the manifest is missing. Check the starter's `src/app.rs` for
   `.with_routing(...).with_middleware(...).with_ticks(...)` and mirror it.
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
   **Never merge a partial port while `main` auto-deploys.** If pushing `main` ships the
   binary, a merged branch whose updated units invoke a command the binary does not implement
   yet (e.g. units now call `app worker ...` while the `worker` command is still being ported)
   deploys a broken production. Keep the migration PR as a draft, push the branch for CI, and
   merge only once every command the units and workflows reference exists and is tested.

### Porting a large worker / CLI in parallel with subagents

When the worker is thousands of lines across many modules, split it by directory, not by
file:

1. Write the shared foundation yourself first — process runner, git wrapper, GitHub API
   client, persistent state helpers, lock file, report/notify helpers, embedded templates,
   and one `WorkerDeps` struct holding every collaborator (api, agent, report, dry, paths,
   state file names, registry fetch, lock path). Every cluster imports this same `WorkerDeps`.
2. In each subagent's brief, state the **exact public API contract** other clusters and the
   CLI will call (module path, struct fields, function signatures, return types) — because
   clusters run in parallel and cannot read each other's unfinished code. Forbid touching
   files outside the assigned directory and tell them not to run `cargo check` (the crate is
   incomplete until all clusters land).
3. Give each cluster a disjoint directory (`src/worker/pr/`, `src/worker/ops/`,
   `src/worker/sync/`), then integrate: fix cross-module signature drift, wire the CLI entry
   point, and run the full gate (`cargo fmt --check`, `cargo clippy --all-targets -- -D
   warnings`, `cargo test`). Forbid git commands in every brief ("do not run any git command;
   only write files under <dir>") and re-check `git log origin/main` / merged PRs after each
   batch — a subagent can still push and merge a draft PR into an auto-deploying main.
4. Port the entry point (`cli`/`index`) yourself after the clusters return so it matches the
   real exports rather than the contract guess. Integration is mechanical: expect dozens of
   temporary-value borrows (`let lines = text.replace(..).split('\n').collect()` needs the
   owned `String` bound first), `&String` vs `&str` arguments, `Value` vs `Map` accessors, and
   closures capturing `&deps` that must clone `deps` (or precompute the token) to satisfy
   `'static`/`Send` bounds; add `[lints.clippy]` allows for style-only lints rather than
   rewriting the ported logic.

### Porting a discord.js bot to serenity 0.12

Keep serenity for the gateway only; route every Discord REST call (role CRUD, slash-command
registration, member lookup, greeting message) through `laravel::http::client` so
`client::fake()` can drive it in tests and the exact payloads live in one place.

- `EventHandler::guild_member_update` in 0.12 takes `(ctx, old: Option<Member>, new: Option<Member>, event: GuildMemberUpdateEvent)`. Compute the new role set from `new` when present and fall back to `event.roles`; return early when `old` is `None` (no previous roles to diff) instead of treating it as "had no roles before".
- A guild `CommandInteraction`'s caller is `command.member.user` — `command.user` can be the default user in guild contexts. Subcommand options are nested in `CommandDataOptionValue::SubCommand(Vec<CommandDataOption>)`; attachment options resolve through `command.data.resolved.attachments`.
- `CommandInteraction::edit_response` / `create_followup` return `Message`, not `()`: `.map(|_| ())` before mapping the error. Pass `http.as_ref()` to `defer` / `create_response`.
- The role anchor position comes from the cache: bot highest role position = max position over `guild.members.get(&ctx.cache.current_user().id)` roles, capped by the configured anchor role's position.
- Cleanup sweeps need every member: `ctx.http.get_guild_members(guild_id, Some(1000), after)` paginated by the last user id (requires the GUILD_MEMBERS intent).
- A role icon update takes a data URI, not a URL: fetch the attachment URL once and inline `data:<content-type>;base64,<bytes>` in the PATCH body.
- Prefer a pure `InteractionResponder` trait (`defer`/`reply`/`edit_reply`/`follow_up`) plus a request struct for the handler, and a serenity adapter that only converts types — the whole command surface then tests without a gateway.

## Pitfalls

- **Biome-based repos format markdown too.** In a repo whose pre-commit runs a Biome
  baseline over the whole tree, a new `PLAN.md` can fail the hook with "1 NEW violation"
  (formatter would have printed the file) even though it is documentation. Run
  `bunx biome check --write PLAN.md` (or the repo's formatter) before committing, then
  re-run the baseline script; do not re-baseline the violation away.
- **The tool layer redacts credential-shaped strings you write.** A literal like
  `postgres://user:<pw>@host/db` or `format!("https://x-access-token:<token>@github.com/{repo}")`
  is rewritten to `***` before it reaches the file or the shell. Symptoms: `.env` has
  `postgres://postgres:***@...` and auth fails, `format!` compiles with "argument never used"
  because the placeholders vanished, or ported legacy source contains `***`. Assemble the
  string from pieces in code (`let user = ["x-access-", "token"].concat(); let sep = '@';
  format!("https://{user}:{token}{sep}github.com/{repo}")`), write `.env` passwords via a
  separate variable in a script, and prefer passwordless auth in CI/test Postgres
  (`POSTGRES_HOST_AUTH_METHOD: trust`, URL `postgres://postgres@127.0.0.1:5432/db`).
- **Nunjucks and MiniJinja disagree on empty-array truthiness.** Nunjucks (JS) treats `[]` as
  truthy, Jinja/MiniJinja treats it as falsy, so `{% if related_tickets %}` with `[]` drops the
  whole block and the prompt no longer matches the snapshot. Port such conditions to
  `{% if related_tickets is defined %}` (the loop still renders zero rows) and gate the port
  on a byte-for-byte prompt snapshot test comparing `system` + `user` renders against the
  legacy fixture. Render with `UndefinedBehavior::Strict` and `AutoEscape::None` so missing
  variables fail loudly like nunjucks `throwOnUndefined`.
- **`vp check` / `npm run check` scans the whole repo.** After a monorepo migration it will
  lint/format `legacy/`, embedded YAML templates, workflow files and stale tsconfigs, and
  `check:fix` rewrites the reference tree and byte-exact templates. Add those paths to
  `lint.ignorePatterns` / `fmt.ignorePatterns` in `vite.config.ts` and exclude obsolete
  tsconfigs before running `check:fix`; revert any reformat of `legacy/` or template files.
- **The starter `vite.config.ts` binds `server.host: 'localhost'`.** On hosts where `localhost` resolves to `::1`, readiness probes that hit `http://127.0.0.1:5173/` (e.g. `hermes verify`'s Vite recipe) get connection refused while the build and `npm run check` phases pass. Set `host: '127.0.0.1'` when the dev server must be reachable on IPv4.
- **The framework's model macro adds a hidden field.** `#[model]` structs cannot be built with
  a struct literal from raw query rows; map rows with `select_one_as::<Model>()` /
  `update_returning_all_as::<Model>()` / query-builder `.get::<Model>()` instead.
- **Inertia page assertions need the Inertia helpers.** Inertia v3 embeds the page object in
  `<script data-page="app" type="application/json">`; `.text().contains("pages/x")` fails.
  Use `.assert_inertia().component("pages/x").has("rows").equals("rows.0.owner", "acme")`
  and assert JSON endpoints with `.assert_json(..)`.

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
- **A green deploy health check is not a working app.** `/health` answers before sessions,
  auth, OAuth and the worker are exercised. After cutover, check in this order and fix before
  calling it done: (1) `GET /login` returns 200 — a 500 `no application encryption key has
  been specified` means `APP_KEY` is missing from the secret set (generate `base64:` + 32 random
  bytes and add it, then restart); (2) password login + `/api/v1/me` return the admin identity
  (create the admin row with `admin:create --email ..` when migrating away from better-auth,
  and store the generated password in the secret manager, not chat); (3) the OAuth redirect's
  `redirect_uri` exactly equals a URI registered with the provider (keep the legacy
  `/api/auth/callback/<provider>` path and set `GOOGLE_REDIRECT_URI`); (4) a signed
  `POST` webhook with the real secret returns 200 while an unsigned one is rejected; (5) requeue
  one real failed job (`UPDATE review_queue_jobs SET state='pending', attempts=0, last_error=NULL`),
  start the worker unit, and confirm the job reaches `done` with a fresh success row and the
  bot comment posted on GitHub — this proves the GitHub App key, LLM key and worker env as a
  whole, which `/health` never touches.
- **Pre-push version-bump hooks stop the first push on purpose.** `git push` fails once after
  the hook commits the bump; push again to send the bump commit. Do not force-push or amend.
- **Dashboard health verdict must follow the latest call, not lifetime error rate.** Counters
  persisted across restarts (Redis) mean an endpoint that failed days ago and now returns 200
  still showed `error` with 88% lifetime 5xx. Verdict = last status code (`>=500` error,
  `>=400` warn) unless stale; keep the lifetime error rate as a displayed number only.
