> Verified against the laravel-rust 0.5.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-25 — cross-cutting guide (no single official page); re-verify before relying on signatures if the project pins a different 0.5.x.

# Live End-to-End Verification and Desktop Clients

## Live end-to-end verification

After unit/feature tests are green, prove the running system with real services, a real database and the real model endpoint:

1. Build the app binary and initialize the real database: `migrate:fresh --force`, seeders, any task import command, and `token:create <name> --user-id 1` (capture the token).
2. Start `serve`, `queue:work --queue=...` and `schedule:work` as separate background processes, each `exec`ing the built binary. Confirm `GET /api/health` reports the upstream model reachable and lists the expected models.
3. Create a run through the authenticated API with a deliberately tiny fan-out config (one fresh swarm, two agents per swarm, `novelty_strategy: "none"`, parameter tuning disabled, `max_rounds: 1`) so the real-model test stays bounded. Poll `GET /api/runs/{id}` until terminal state, then check rounds, programs, events, best and export endpoints all answer 200.
4. Exercise one real supervisor/agent turn that must call a tool, and run the recovery command; inspect that it succeeds without decode errors.
5. Stop the background server/worker/scheduler before running `cargo test --workspace`: the test database is shared and a live worker can consume jobs or contend with migrations. Then run `cargo fmt --all --check`, `cargo clippy --workspace --all-targets -- -D warnings`, workspace tests, Python tests and `hermes verify --json`.

If a desktop window cannot be opened in the current headless shell, say so explicitly: build the desktop crate and rely on its headless tests; do not claim the GUI window was exercised.

### Real-test pitfalls

- A live run can surface data-dependent failures that unit tests never see (for example extreme float scores in JSONB). Fix the root cause and add a regression unit test before declaring the suite green.
- Use the built binary directly (`target/debug/<bin>`) after one `cargo build`; calling `cargo run` for every CLI step rebuilds/contends and slows the sweep.
- Poll the run API with a bounded loop and a clear terminal-state break; do not leave workers running after verification.

## Desktop clients with a local control plane

When the product is a desktop app backed by a local Laravel for Rust control plane, ship it as a real desktop application, not an API plus instructions to open three terminals:

- The desktop client detects an unreachable local API and starts the backend itself: run migrations, then spawn the API server, queue worker and scheduler as child processes, and terminate those children when the desktop app exits. Provide an environment switch (e.g. `WAS_AUTO_BACKEND=0`) to disable auto-start and a single dev launcher script that builds and launches the GUI.
- Keep default backend URL/endpoint and model configuration in one shared constants location used by the control plane, runner, health probe and desktop defaults, so a fresh install works without manual setup.
- Authenticate the desktop client automatically against a local server; never require the user to paste a token for a local app, and never weaken API auth to make local work. On startup, if the saved token is empty or `GET /api/me` rejects it, and the server URL is loopback, run an idempotent console command (e.g. `desktop:token`) that creates or reuses a local user (a freshly migrated DB has no user), revokes earlier desktop tokens, mints a new token, and prints it. Parse the `was_...` line from stdout, save it to the settings file, and let the normal bearer-auth API handle every request. Respect an explicit `WAS_TOKEN` env var or `--token` flag instead of refreshing; leave remote servers on manual credentials. Test the fresh-settings path and the stale-token refresh path against a real server.
- Document the one-command launch path first; treat separate `serve` / `queue:work` / `schedule:work` commands as advanced/operator usage only.
