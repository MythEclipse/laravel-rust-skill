# laravel-rust skill

[![skills.sh](https://skills.sh/b/MythEclipse/laravel-rust-skill)](https://skills.sh/MythEclipse/laravel-rust-skill)

An [Agent Skill](https://agentskills.io) that teaches coding agents (Claude Code, Codex,
Cursor, Gemini CLI, OpenCode, omp, and anything that reads `SKILL.md`) how to build
applications with the [`laravel-rust`](https://crates.io/crates/laravel-rust) crate —
"Laravel for Rust" by Taylor Otwell, a full-stack Rust web framework on Axum + Tokio + SQLx.

This is a fork of [rizalaslams/laravel-rust-skill](https://github.com/rizalaslams/laravel-rust-skill)
retargeted at laravel-rust **0.5.0**; see [CHANGELOG.fork.md](CHANGELOG.fork.md) for what changed.

## Install

```bash
npx skills add MythEclipse/laravel-rust-skill
```

One command for every harness — the CLI picks the right location. To target one
explicitly, pass `-a`: `npx skills add MythEclipse/laravel-rust-skill -a codex` installs
to `.agents/skills/`, which Claude Code, Codex, Cursor, GitHub Copilot, Amp, Gemini CLI,
OpenCode, and omp all read.

Or copy the skill folder manually — the folder must be named `laravel-rust` (its
frontmatter `name`), e.g.:

```bash
cp -r skills/laravel-rust ~/.claude/skills/laravel-rust
```

To track this checkout instead of copying it, symlink the folder. Edits, pulls and
new reference files then show up in the harness with no reinstall:

```bash
# Hermes
ln -s "$PWD/skills/laravel-rust" ~/.hermes/skills/laravel-rust
# Claude Code / Codex / anything reading .agents
ln -s "$PWD/skills/laravel-rust" ~/.agents/skills/laravel-rust
```

Hermes resolves the link (its `skills list` shows it, `skill_view` reads through it,
and `references/` is enumerated from the target), so `git pull` in this repo is the
whole update. Keep the link target absolute or relative to the link's own directory —
a link that points at a moved checkout silently disappears from the skill list.

| Harness | Project scope | Global |
|---|---|---|
| Claude Code | `.claude/skills/` | `~/.claude/skills/` |
| Codex | `.agents/skills/` | `~/.agents/skills/` |
| Cursor | `.agents/skills/` | `~/.cursor/skills/` |
| Gemini CLI | `.agents/skills/` | `~/.gemini/skills/` |
| OpenCode | `.agents/skills/` | `~/.config/opencode/skills/` |
| GitHub Copilot | `.agents/skills/` | `~/.copilot/skills/` |
| Amp | `.agents/skills/` | `~/.config/agents/skills/` |
| Windsurf | `.windsurf/skills/` | `~/.codeium/windsurf/skills/` |
| Crush | `.crush/skills/` | `~/.config/crush/skills/` |
| omp | `.omp/skills/` | `~/.omp/agent/skills/` |

The skill uses portable frontmatter only (`name`, `description`, `license`,
`compatibility`, `metadata`) — no harness-specific fields — so it loads anywhere
`SKILL.md` is read.

## What's inside

Each reference file mirrors the official guides at <https://laravel.com/rust/docs>, grouped
by task rather than by module.

| File | Covers (official guides) |
|---|---|
| `skills/laravel-rust/SKILL.md` | Router: mental model, version policy, golden path, pitfalls |
| `skills/laravel-rust/references/getting-started.md` | installation, upgrading, development, configuration, structure, lifecycle, prelude, deployment |
| `skills/laravel-rust/references/architecture.md` | container, context |
| `skills/laravel-rust/references/routing-http.md` | routing, handlers, middleware, requests, responses, urls, errors, rate-limiting |
| `skills/laravel-rust/references/validation.md` | validation |
| `skills/laravel-rust/references/models-db.md` | database, queries, pagination, schema, migrations, seeding, models, model-relationships, factories |
| `skills/laravel-rust/references/auth-sessions.md` | authentication, authorization, session, cookies, csrf, hashing, passwords, verification, encryption, social-login |
| `skills/laravel-rust/references/queues-workflows.md` | queues, workflows, tasks, events, broadcasting, websockets, processes |
| `skills/laravel-rust/references/mail-notifications.md` | mail, notifications, slack, sms |
| `skills/laravel-rust/references/storage-cache-search.md` | filesystem, cache, redis, search, feature-flags, http-client |
| `skills/laravel-rust/references/views-frontend.md` | inertia, views, templates, head |
| `skills/laravel-rust/references/console-scheduling.md` | console, scheduling, strings, time, lottery |
| `skills/laravel-rust/references/logging-tracing.md` | logging, tracing |
| `skills/laravel-rust/references/packages.md` | packages |
| `skills/laravel-rust/references/ai-sdk.md` | ai |
| `skills/laravel-rust/references/localization.md` | localization |
| `skills/laravel-rust/references/testing.md` | testing |

## Version policy

Content verified against the **laravel-rust 0.5.0** crate documentation (the `docs/` folder
shipped inside the published crate, which is what laravel.com/rust/docs renders) on
**2026-12-25**. The crate is 0.x — APIs may change between minor releases, and the guides
list breaking changes per release. Each reference file carries a verification header; see
[UPDATING.md](UPDATING.md) for the mechanical update procedure.

Because the guides ship inside the crate, an application can read the version-matched
documentation offline at `~/.cargo/registry/src/*/laravel-rust-<version>/docs/` after
`cargo fetch`. That copy — not the `0.x` branch on GitHub — is the authority for the version
you actually depend on.

## Scope & disclaimers

- This skill targets the Rust crate `laravel-rust`. It is **not** for PHP Laravel.
- Not affiliated with laravel.com or Taylor Otwell.
- Not related to `larust.dev` or `portside-labs/laravel-rust` (unofficial projects).
- The framework's source repository (`github.com/laravel/rust-framework`) is public as of
  2026-12-14. Its `0.x` branch runs ahead of the published crate, so this skill follows the
  crate's bundled `docs/` instead; content here matches the published 0.5.0 release.

## License

MIT — see [LICENSE](LICENSE).
