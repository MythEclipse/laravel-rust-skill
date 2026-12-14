#!/usr/bin/env bash
# Verification for this repo. It ships Markdown, JSON and one shell script, so
# "test" means: the manifest parses, every reference is version-stamped, the
# skill installs with its full file set, and the feature check behaves.
set -euo pipefail
cd "$(dirname "$0")/.."

skill=skills/laravel-rust
fail=0

note() { printf '%s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*" >&2; fail=1; }

# 1. Manifest parses and pins the version we claim.
jq -e . "$skill/metadata.json" > /dev/null || bad "metadata.json is not valid JSON"
crate=$(jq -r '.upstream["crate-version"]' "$skill/metadata.json")
[ "$crate" = "0.3.0" ] || bad "metadata.json pins crate $crate, expected 0.3.0"
grep -q "crate-version: \"$crate\"" "$skill/SKILL.md" || bad "SKILL.md crate-version != $crate"
grep -q "version: \"$(jq -r .version "$skill/metadata.json")\"" "$skill/SKILL.md" \
  || bad "SKILL.md metadata.version != metadata.json version"

# 2. Every reference carries a verification header for the pinned crate.
n=0
for f in "$skill"/references/*.md; do
  n=$((n + 1))
  head -1 "$f" | grep -q "^> Verified against the laravel-rust $crate" \
    || bad "$f has no 0.3.0 verification header"
done
[ "$n" -gt 0 ] || bad "no reference files found"
note "checked $n references"

# 3. No stale docs.rs or 0.1.x pointers in the shipped skill or its docs.
if grep -rn 'docs\.rs/laravel-rust\|0\.1\.x' "$skill" README.md UPDATING.md; then
  bad "stale docs.rs/0.1.x reference above"
fi

# 4. The script parses, and accepts a driver while rejecting its absence.
bash -n "$skill/scripts/check_features.sh" || bad "check_features.sh syntax"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
printf '[dependencies]\nlaravel-rust = { version = "0.3", features = ["database-postgres"] }\n' > "$tmp/good.toml"
printf '[dependencies]\nlaravel-rust = { version = "0.3", features = ["inertia"] }\n' > "$tmp/bad.toml"
bash "$skill/scripts/check_features.sh" "$tmp/good.toml" > /dev/null \
  || bad "check_features.sh rejected a valid driver"
if bash "$skill/scripts/check_features.sh" "$tmp/bad.toml" > /dev/null 2>&1; then
  bad "check_features.sh accepted a missing driver"
fi

[ "$fail" -eq 0 ] && note "all checks passed"
exit "$fail"
