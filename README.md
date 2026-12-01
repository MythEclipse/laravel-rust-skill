# laravel-rust skill

[![skills.sh](https://skills.sh/b/rizalaslams/laravel-rust-skill)](https://skills.sh/rizalaslams/laravel-rust-skill)

An [Agent Skill](https://agentskills.io) that teaches coding agents (Claude Code, Codex,
Cursor, Gemini CLI, OpenCode, omp, and anything that reads `SKILL.md`) how to build
applications with the [`laravel-rust`](https://crates.io/crates/laravel-rust) crate —
"Laravel for Rust" by Taylor Otwell, a full-stack Rust web framework on Axum + Tokio + SQLx.

## Install

```bash
npx skills add rizalaslams/laravel-rust-skill
```

One command for every harness — the CLI picks the right location. To target one
explicitly, pass `-a`: `npx skills add rizalaslams/laravel-rust-skill -a codex` installs
to `.agents/skills/`, which Claude Code, Codex, Cursor, GitHub Copilot, Amp, Gemini CLI,
OpenCode, and omp all read.

Or copy the skill folder manually — the folder must be named `laravel-rust` (its
frontmatter `name`), e.g.:

```bash
cp -r skills/laravel-rust ~/.claude/skills/laravel-rust
```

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

| File | Covers (docs.rs modules) |
|---|---|
| `skills/laravel-rust/SKILL.md` | Router: mental model, version policy, golden path, pitfalls |
| `skills/laravel-rust/references/getting-started.md` | foundation, config, prelude, container, context |
| `skills/laravel-rust/references/routing-http.md` | routing, http, errors, rate_limit, url, cookie |
| `skills/laravel-rust/references/validation.md` | validation, `#[laravel::input]` |
| `skills/laravel-rust/references/models-db.md` | model, db, pagination, numeric |
| `skills/laravel-rust/references/auth-sessions.md` | auth, session, hash, crypt |
| `skills/laravel-rust/references/queues-workflows.md` | queue, workflow, schedule, event, broadcast, task, process |
| `skills/laravel-rust/references/mail-notifications.md` | mail, notification, sms, slack |
| `skills/laravel-rust/references/storage-cache-search.md` | storage, cache, redis, search, feature |
| `skills/laravel-rust/references/views-frontend.md` | view, inertia, head, embed |
| `skills/laravel-rust/references/console-scheduling.md` | console, lottery, str, time |
| `skills/laravel-rust/references/testing.md` | testing, stream |

## Version policy

Content verified against **docs.rs/laravel-rust/0.1.1 on 2026-12-01**. The crate is 0.1.x —
APIs may change between releases. Each reference file carries a verification header;
see [UPDATING.md](UPDATING.md) for the mechanical update procedure.

## Scope & disclaimers

- This skill targets the Rust crate `laravel-rust`. It is **not** for PHP Laravel.
- Not affiliated with laravel.com or Taylor Otwell.
- Not related to `larust.dev` or `portside-labs/laravel-rust` (unofficial projects).
- The framework's source repository (`github.com/laravel/rust-framework`) is private as of
  2026-12-01; all content here is sourced from the published crate's docs.rs pages.

## License

MIT — see [LICENSE](LICENSE).
