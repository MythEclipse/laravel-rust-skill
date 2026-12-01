#!/usr/bin/env bash
# Assert that a laravel-rust app enables a database driver feature.
# Enabling `database` without one of sqlite/postgres/mysql is a compile error:
# https://docs.rs/laravel-rust/0.1.1/laravel/#features
#
# Usage: check_features.sh [path/to/Cargo.toml]
set -euo pipefail

manifest="${1:-Cargo.toml}"

if [[ ! -f "$manifest" ]]; then
  echo "error: $manifest not found" >&2
  exit 2
fi

if ! grep -qE '^\s*laravel-rust\b' "$manifest"; then
  echo "error: no laravel-rust dependency in $manifest" >&2
  exit 1
fi

if grep -qE 'database-(sqlite|postgres|mysql)' "$manifest"; then
  echo "ok: database driver feature enabled"
  exit 0
fi

cat >&2 <<'EOF'
error: laravel-rust dependency has no database driver feature.
Enable exactly one: database-sqlite | database-postgres | database-mysql
(enabling bare `database` is a compile error).

[dependencies]
laravel-rust = { version = "0.1", features = ["database-sqlite"] }
EOF
exit 1
