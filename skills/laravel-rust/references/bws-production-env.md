# Changing runtime env on BWS-backed production services

Use when a service starts via `/usr/local/bin/bws-exec <app> ...` (Bitwarden Secrets Manager env injection) and a runtime setting such as the LLM model must change without a code deploy.

## Procedure

1. Take the BWS project ID and app name from the wrapper `/usr/local/bin/bws-exec`. The systemd unit only holds non-secret defaults; the wrapper exports the BWS values over them at process start, so editing `.env` or the unit for a BWS-managed variable has no effect.
2. Authenticate the `bws` CLI using the token location the wrapper documents. List entries in that project with `bws secret list <PROJECT>` and identify the key `<app>_<UPPERCASED_VAR>`; the `<app>_` prefix is stripped on export. `<PROJECT>` is positional on `bws secret list` — check `bws secret edit --help` for the installed CLI's edit flags rather than assuming them.
3. Update only the target entry: `bws secret edit --value '<value>' -o none <SECRET_ID>`. Leave fallback and related entries unchanged unless asked.
4. Apply: restart long-running daemons (`systemctl restart <unit>.service`); oneshot timer services fetch BWS on every tick and need no restart. Confirm `systemctl is-active <unit>`.
5. Verify through the app's health endpoint on both loopback and the public HTTPS host. A daemon running as a dedicated service user does not expose its process environment to the SSH account, so use the wrapper's own env lookup when confirming effective values.

## Model changes through the 9router gateway

- Validate a new model ID live before applying: `GET <OPENAI_API_BASE>/models` confirms the alias exists, and a small `POST <OPENAI_API_BASE>/chat/completions` with the app's configured API key confirms an HTTP 200 response. Combo names are aliases — the response's `model` field echoes the upstream model actually served, so the configured name and served model can differ.
- Trace env precedence in the app before assuming several entries must change. In this app the worker resolves `PR_AGENT_HERMES_MODEL` → `PR_AGENT_AGENT_MODEL` → `PR_AGENT_MODEL`, so updating `PR_AGENT_MODEL` changes both server LLM calls and the worker agent model when the first two are unset; `PR_AGENT_MODEL_REVIEW`/`_DESCRIBE`/`_IMPROVE` also fall back to it, and `/health` reports the configured `PR_AGENT_MODEL`.
