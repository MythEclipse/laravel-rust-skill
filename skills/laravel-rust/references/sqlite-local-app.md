> Verified against the laravel-rust 0.5.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-25 — cross-cutting guide (no single official page); re-verify before relying on signatures if the project pins a different 0.5.x.

# SQLite for Local/Desktop Apps

## Default SQLite connection

Enable only `database-sqlite` in `Cargo.toml` and make `sqlite` the default in `src/config/database.rs`:

```rust
use laravel::config::database::{ConnectionConfig, Database};
use laravel::config::{self, Env};

#[config::section]
fn database(env: &Env) -> Database {
    let mut database = Database {
        default: env
            .get::<String>("DB_CONNECTION")
            .unwrap_or_else(|| "sqlite".to_string()),
        ..Database::default()
    };

    database
        .add_connection(
            "sqlite",
            ConnectionConfig::new(
                "sqlite://storage/app/app.sqlite?mode=rwc&journal_mode=wal&synchronous=normal&busy_timeout=5000",
            ),
        )
        .apply_env(env);

    database
}
```

- `Database::default()` starts with `default: "postgres"`; override `default` before `apply_env` or `DB_CONNECTION` unset points at a missing connection.
- Use `Database { default: ..., ..Database::default() }`; `let mut db = Database::default(); db.default = ...` trips clippy `field_reassign_with_default` under `-D warnings`.

## Zero-config standalone bootstrap

For a bundled/desktop binary, when neither `.env` nor the process sets `DATABASE_URL`, set `DB_CONNECTION=sqlite` and `DATABASE_URL=sqlite://<data-dir>/<app>.sqlite?mode=rwc&journal_mode=wal&synchronous=normal&busy_timeout=5000` before the app boots. The data dir is `$XDG_DATA_HOME/<app>` or `~/.local/share/<app>`. Keep the explicit `DATABASE_URL` override working so dev runs can point at another file.

Pin tests to in-memory SQLite in `src/testing.rs` via `.with_envs([("DB_CONNECTION", "sqlite"), ("DATABASE_URL", "sqlite::memory:")])` so `cargo test` never touches the dev database file and needs no server; `refresh_database()` migrates the in-memory DB per test.

## Migrating existing PostgreSQL data to SQLite

1. Create and migrate the SQLite file first (`cargo run -- migrate --force` with the new config).
2. Export each app table from Postgres as JSON lines: `psql -Atc 'select row_to_json(t) from (select * from "table") t;'`.
3. Insert rows into SQLite with Python `sqlite3` using `PRAGMA table_info("table")` for the column list, converting per value:
   - `bool` -> `0`/`1` (SQLite `BOOLEAN` columns are integers; storing text `true` makes model decoding fail).
   - `dict`/`list` (Postgres `jsonb`) -> compact JSON text via `json.dumps(value, separators=(",", ":"))`.
   - timestamps -> framework format `YYYY-MM-DDTHH:MM:SS.ffffff+00:00`; plain ISO is decodable too, but canonical text keeps ordering and round-trips consistent.
   - `null` -> `NULL`.
4. Skip ephemeral/framework tables (`migrations`, `sessions`, `cache`, `cache_locks`, `jobs`, `failed_jobs`, `job_batches`, `job_batch_jobs`).
5. Verify each table's row count against Postgres, then start the server and hit read endpoints (`/api/runs/{id}`, `/api/tasks`, ...) to prove JSON and timestamp decoding works. Leave the old database container intact until verified.
