# Changelog — fork

Changes made in this fork (`MythEclipse/laravel-rust-skill`) on top of upstream
(`rizalaslams/laravel-rust-skill`). Upstream has no changelog of its own, so this file covers
only what the fork changes.

## [0.4.0] — 2026-12-25

Retargeted the skill from laravel-rust 0.4.0 to laravel-rust **0.5.0**, verified against the
`docs/` bundled in the published 0.5.0 crate and its `docs/upgrade.md` / `CHANGELOG.md`.

### Added (0.5.0)

- `ai-sdk.md` — the AI SDK behind the `ai` feature: `ai::prompt`/`ai::agent`, named
  `#[ai::agent]` agents with instructions/tools/structured output, `#[ai::tool]` functions,
  dynamic and provider tools, sub-agent tools, approvals and resuming, streaming
  (`stream()`, Vercel, AG-UI), images, audio, transcriptions, embeddings and embedding cache,
  `ai::classify` (decide/choose/rate/multi-question, `ai::Choice`/`ai::Classify` derives),
  provider failover and runtime keys, fakes and assertions, pruning, events and tracing.
- `localization.md` — `lang::get!`/`lang::choice!`, `lang/` JSON files, `APP_LOCALE` /
  `APP_FALLBACK_LOCALE`, `request.preferred_locale()` middleware, `lang:publish`, validation
  messages and field labels, mail/notification recipient locales (`.locale("es")`,
  `Address::with_locale`, `preferred_locale()`), queued job locale, package translations.
- `getting-started.md` — v0.5.0 breaking changes by release (dispatch `Option<JobId>`,
  `retry_on_lost_connection` removal, `App` locale fields, IPv6 `/64` limits, `Auth::validate`
  without a session, `update!` explicit `updated_at`); `ai` row in the feature table.
- `queues-workflows.md` — dispatch return types; `models-db.md` — automatic lost-connection
  retry and its duplicate-write caveat, string embeddings in `db::vector`/`similar_to`,
  `updated_at` behaviour; `auth-sessions.md` — login throttling per `/64`, `LoggedIn.remember`
  meaning, `Auth::validate` on stateless routes; `routing-http.md` — `request.ip_network()` and
  `/64` guest limits; `mail-notifications.md` — recipient `.locale(..)`, translated subjects,
  `preferred_locale()`; `validation.md` — translated messages and labels; `views-frontend.md` —
  `__()` / `trans_choice`; `packages.md` — `app.translations(laravel::embed!("lang"))`;
  `storage-cache-search.md` — automatic embeddings when `ai` is enabled.

## [0.3.0] — 2026-12-19

Retargeted the skill from laravel-rust 0.3.0 to laravel-rust **0.4.0** (released 2026-12-16),
verified against the `docs/` bundled in the published 0.4.0 crate and its `docs/upgrade.md`.

### Added (0.4.0)

- `validation.md` — array choices (`one_of(["draft", "published"])`, enum variants directly),
  conditional rules matching any array value, whole-array compare with `json!([1, 2])`.
- `auth-sessions.md` — `auth.attempt(..).throttle(limit)`, `LoginThrottled`, `auth.via_remember()`,
  fallback guards / optional authentication, logout current/other devices, dynamic social-login
  `Credentials`.
- `models-db.md` — `with_where`/`with_required`/`with_required_where`/`with_count_where`/`load_where`,
  `attach_missing`, `first_or_fail`/`find_or_fail`, `eq_if_some`/`contains_if_some`/`db::any_present`,
  `without_limit`/`without_offset`, transaction observers, `db::in_transaction()`, short-lived
  password providers, `timestamp_tz`/`timestamps_tz`/`soft_deletes_tz`, lowercase `laravel::str::Ulid`,
  `chunk_by_id` on UUID/ULID/string keys, scoped-binding `500` rule, `load_where` name clash.
- `queues-workflows.md` — unique jobs (`#[job(unique)]`, `unique_for`, `unique_id`), batch-job test
  assertions, `JobProcessed` error field, `workflow::runs()`/`workflow::retry()`, `event::has_listeners`,
  `laravel event:list`, Reverb middleware, `queue:clear` confirmation.
- `console-scheduling.md` — isolatable commands, `console.search` + `expects_search`,
  `confirm_to_proceed`.
- `packages.md` — `providers()` for nested service providers, custom registrar builders.
- `logging-tracing.md` — Sentry `SpanLayer`/`LogLayer` setup, `continue_incoming_traces(false)`.
- `storage-cache-search.md` — S3 `AWS_PREFIX`/`prefix`/`connect_timeout`/`timeout`, `storage::path`,
  temporary download URLs, `temporary_upload_url_with_type`, Typesense `TYPESENSE_EMBEDDING_API_KEY`,
  `try_join!` without `.send()`.
- `views-frontend.md` — `with_value` MiniJinja values, `INERTIA_DEVTOOLS_HOSTS`.
- `routing-http.md` — `request.bound()`, error backtraces/`frames()`, JSON error formatting with
  `errors::public_message`/`with_body`/`response.error()`, `rate_limit::attempt`/`clear`.
- `testing.md` — `assert_redirect_to_route`, `assert_see_text*`, `bytes()`, header-value substring.
- `architecture.md` — `context::on_finish` / `on_finish_for` finish callbacks.
- `mail-notifications.md` — `assert_sent_to`/`assert_queued_to`.
- `getting-started.md` — v0.4.0 breaking-changes summary, `SERVER_BODY_TIMEOUT`, `env.get::<String>`.
- Verification headers added to `recipes.md` and `migrating-existing-service.md`; `scripts/verify.sh`
  now checks the `0.4.0` pin and uses `$crate` in its header message.

### Changed

- Every reference file deepened against its source guide so that documented features are no
  longer missing. Line counts before → after: `models-db` 350 → 2337, `routing-http` 370 →
  1984, `auth-sessions` 331 → 1558, `queues-workflows` 272 → 1149, `mail-notifications` 240 →
  1121, `console-scheduling` 235 → 1001, `views-frontend` 224 → 956, `validation` 294 → 852,
  `testing` 215 → 755, `storage-cache-search` 231 → 687, `packages` 98 → 567,
  `getting-started` 246 → 548, `logging-tracing` 79 → 402. 14 files, 14,212 lines.
- All 68 published guides are now linked from a reference; `documentation` and `upgrade` remain
  unlinked because both return 404.

### Added

- `README.md` — how to symlink this checkout into a harness (`~/.hermes/skills/`,
  `~/.agents/skills/`) instead of copying it, so `git pull` is the whole update.

### Fixed

- Three claims carried over from the old files that the 0.3.0 guides contradict:
  - `in_tz` is not a scheduler method and there is no `timezone()` or `run_in_background()`.
    `scheduling.md` uses `in_tz` only as a predicate on `laravel::now()`; the documented
    answer is that schedules are UTC and local time belongs in a `when` predicate.
  - `Str` has `pad_start`/`pad_end`/`word_wrap`/`resembles`, not `pad_left`/`pad_right`/
    `wrap`/`is_match`/`contains_all`.
  - `Lottery::fix` takes an ordered result list, `fix([true, false])`.
- A sentence in `logging-tracing.md` claiming channels skip errors a console command already
  printed; it appears in none of `logging.md`, `console.md` or `errors.md`.
- `queues-workflows.md` now states that `queue:work` refuses the `sync` and `discard` drivers,
  which `laravel-rust-queue-0.3.0/src/queue.rs:490` enforces ("keeps no jobs to work"), and
  splits the restart/pause behaviour: `queue:restart` warns on the `memory` store and fails on
  `discard`.

## [0.2.0] — 2026-12-14

Retargeted the skill from laravel-rust 0.1.1 (docs.rs module pages) to laravel-rust **0.3.0**
(the `docs/` folder shipped inside the published crate, which is what
<https://laravel.com/rust/docs> renders).

### Added

- `references/architecture.md` — the `container` and `context` guides, which had no reference
  file at all: registering services (`singleton`, `bind`, `instance`, `singleton_as`), trait
  contracts behind `Inject<dyn Trait>`, `#[singleton]`/`#[bind]` attributes, resolving,
  singletons and shared state, the context (`add`/`get`, hidden values), `once`/`once_for`
  memoization, and context across spawned tasks.
- `references/logging-tracing.md` — `tracing` macros, `LOG_*` channels, `opentelemetry` feature
  and `OTEL_*` export.
- `references/packages.md` — `ServiceProvider` lifecycle (`config`/`register`/`boot`), what
  `register` can add, `with_providers` registration order, and the `--no-default-features` rule
  for packages.
- Verification header on every reference file naming the crate version and date.
- `docs-bundled` and `source` keys in `metadata.json`.

### Changed

- Every reference file rewritten against 0.3.0, regrouped by task and linked to the official
  guide it mirrors instead of docs.rs module pages.
- `SKILL.md` — 0.3.x compatibility line, crate-version and content-verified pins, a
  "trust the crate's bundled `docs/`, not the `0.x` branch" rule, and a 14-row reference table.
- `README.md` — corrected the "source repository is private" claim (`github.com/laravel/rust-framework`
  is public as of 2026-12-14), replaced the docs.rs version policy with the crate-bundled
  `docs/` policy, and expanded the reference table to 14 files.
- `UPDATING.md` — update procedure now sources the crate's bundled `docs/` and diffs between
  registry versions, with a note that the `0.x` branch describes unreleased APIs.
- `scripts/check_features.sh` — bumped the version in its error template from `0.1` to `0.3`.
- `scripts/verify.sh` + `.hermes/environment.json` — a verification recipe for a repo with no
  compiler: manifest parses, every reference is version-stamped, every reference is reachable
  from `SKILL.md`'s table, every linked guide is a real crate guide, and the feature check
  accepts a driver while rejecting its absence.

### Fixed

- `views-frontend.md` claimed an `images` guide. `docs/images/` in the crate is an asset
  directory holding two `.webp` files used by the mail and slack guides, and
  `/rust/docs/images` returns 404 — the claim and its link are gone.
- `SKILL.md` and `README.md` listed `documentation` as a covered guide; `docs/documentation.md`
  is the index and `/rust/docs/documentation` returns 404. `docs/upgrade.md` is likewise not
  published, so both are now described as crate-only files rather than linked.
- `scripts/verify.sh` counted every entry in `docs/` as a guide, so the `images/` directory
  registered as guide number 71 and a dead link to it passed. The list is built from
  `find -maxdepth 1 -name '*.md'` (70 guides), and a planted dead link now fails the run.
- `metadata.json` — `upstream.docs` pointed at `docs.rs/laravel-rust/0.1.1`; now points at the
  official guides, with the bundled `docs/` recorded as the verified source.
- Dropped claims that do not exist in 0.3.0: the 1,000-field validation limit and the
  `flatten`/`deserialize_with` input attributes.
- Documented the 0.3.0 breaking changes: CSRF failure is `403` with `TokenMismatch` and
  `X-CSRF-Error: token-mismatch` (not `419 Page Expired`), and `Ulid::new()` is now
  `laravel::str::ulid()`.

### Notes

- Non-trivial examples (throttled login, model + `Authenticatable`, notification channels,
  queued job options, workflow steps, console command, schedule) were compile-checked against
  `laravel-rust 0.3` with `cargo build`.
- Compile-checking surfaced a constraint now stated explicitly in `references/mail-notifications.md`:
  a notifiable must implement `ReceivesSms` for any notification that has an `sms` method —
  otherwise the send does not compile.
