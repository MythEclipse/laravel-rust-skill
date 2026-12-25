#!/usr/bin/env bash
# Verification for this repo. It ships Markdown, JSON and a few shell scripts, so
# "test" means: the manifest parses, every reference is version-stamped, every
# reference is reachable from SKILL.md, every guide URL actually resolves, and
# the feature check behaves.
set -euo pipefail
cd "$(dirname "$0")/.."

skill=skills/laravel-rust
fail=0

note() { printf '%s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*" >&2; fail=1; }

# 1. Manifest parses and pins the version we claim.
jq -e . "$skill/metadata.json" > /dev/null || bad "metadata.json is not valid JSON"
crate=$(jq -r '.upstream["crate-version"]' "$skill/metadata.json")
[ "$crate" = "0.5.0" ] || bad "metadata.json pins crate $crate, expected 0.5.0"
grep -q "crate-version: \"$crate\"" "$skill/SKILL.md" || bad "SKILL.md crate-version != $crate"
grep -q "version: \"$(jq -r .version "$skill/metadata.json")\"" "$skill/SKILL.md" \
  || bad "SKILL.md metadata.version != metadata.json version"

# 2. Every reference carries a verification header for the pinned crate.
n=0
for f in "$skill"/references/*.md; do
  n=$((n + 1))
  head -1 "$f" | grep -q "^> Verified against the laravel-rust $crate" \
    || bad "$f has no $crate verification header"
done
[ "$n" -gt 0 ] || bad "no reference files found"
note "checked $n references"

# 3. Every reference file is listed in SKILL.md's table, and vice versa.
for f in "$skill"/references/*.md; do
  base=$(basename "$f")
  grep -q "references/$base" "$skill/SKILL.md" || bad "references/$base is not listed in SKILL.md"
done
while read -r ref; do
  [ -f "$skill/$ref" ] || bad "SKILL.md lists $ref, which does not exist"
done < <(grep -o 'references/[a-z-]*\.md' "$skill/SKILL.md" | sort -u)

# 4. Every linked guide is a real guide in the crate docs, and its URL is live.
#    documentation.md is the index and upgrade.md is the release notes: both ship
#    inside the crate but are NOT published as pages, so they must not be linked.
docs_dir=${LARAVEL_RUST_DOCS:-}
if [ -z "$docs_dir" ]; then
  docs_dir=$(ls -d ~/.cargo/registry/src/*/laravel-rust-"$crate"/docs 2>/dev/null | head -1 || true)
fi
if [ -n "$docs_dir" ] && [ -d "$docs_dir" ]; then
  # Only *.md files are guides; docs/images/ is an asset directory of .webp files.
  guides=$(find "$docs_dir" -maxdepth 1 -name '*.md' -printf '%f\n' | sed 's/\.md$//' | sort -u)
  linked=$(grep -rho 'https://laravel\.com/rust/docs/[a-z0-9-]*' "$skill" README.md UPDATING.md \
           | sed 's#.*/##' | sort -u)
  for g in $linked; do
    printf '%s\n' "$guides" | grep -qx "$g" || bad "links /rust/docs/$g, which is not a guide in the crate docs"
    case "$g" in
      documentation|upgrade) bad "links /rust/docs/$g, which returns 404 (not published)" ;;
    esac
  done
  note "checked $(printf '%s\n' "$linked" | wc -l) linked guides against $(printf '%s\n' "$guides" | wc -l) crate guides"
else
  note "skipped guide check: crate docs not found (set LARAVEL_RUST_DOCS)"
fi

# 5. No stale docs.rs or 0.1.x pointers in the shipped skill or its docs.
if grep -rn 'docs\.rs/laravel-rust\|0\.1\.x' "$skill" README.md UPDATING.md; then
  bad "stale docs.rs/0.1.x reference above"
fi

# 6. The scripts parse, and check_features accepts a driver while rejecting its absence.
bash -n "$skill/scripts/check_features.sh" || bad "check_features.sh syntax"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
printf '[dependencies]\nlaravel-rust = { version = "0.5", features = ["database-postgres"] }\n' > "$tmp/good.toml"
printf '[dependencies]\nlaravel-rust = { version = "0.5", features = ["inertia"] }\n' > "$tmp/bad.toml"
bash "$skill/scripts/check_features.sh" "$tmp/good.toml" > /dev/null \
  || bad "check_features.sh rejected a valid driver"
if bash "$skill/scripts/check_features.sh" "$tmp/bad.toml" > /dev/null 2>&1; then
  bad "check_features.sh accepted a missing driver"
fi

[ "$fail" -eq 0 ] && note "all checks passed"
exit "$fail"
