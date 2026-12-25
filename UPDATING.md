# Updating this skill for new laravel-rust releases

The crate is 0.x — minor releases may change APIs. Every reference file starts with a
`Verified against the laravel-rust X.Y.Z crate docs …` header. When a new crate version
ships, run this procedure end to end.

**Primary source: the `docs/` folder shipped inside the published crate.** It is the same
Markdown that laravel.com/rust/docs renders, so it matches the version you actually depend on.
The `0.x` branch on GitHub runs ahead of the crate and describes unreleased APIs — do not copy
from it without checking that the API exists in the released crate.

1. **Detect the release**

   ```bash
   curl -H 'User-Agent: laravel-rust-skill' https://crates.io/api/v1/crates/laravel-rust
   ```

   Compare `max_version` with `metadata.upstream.crate-version`.

2. **Fetch the version-matched docs**

   ```bash
   cargo fetch            # in any project depending on the new version
   ls ~/.cargo/registry/src/*/laravel-rust-<ver>/docs/
   ```

   If no project pins it yet, `cargo add laravel-rust@<ver>` in a scratch crate, or read the
   same guide on the website.

3. **Diff the guides** — compare the new `docs/*.md` against the previous version's:

   ```bash
   diff -rq ~/.cargo/registry/src/*/laravel-rust-<old>/docs \
            ~/.cargo/registry/src/*/laravel-rust-<new>/docs
   ```

   `docs/documentation.md` is the table of contents: 70 guides in 12 sections. A new file
   there means a new reference section, and `upgrade.md` lists the breaking changes for the
   release — read it first, and mark anything under **Unreleased** as unreleased rather than
   describing it as current behaviour.

4. **Update affected files** — rewrite the sections whose guides changed, keeping each
   reference grouped by task and linking the official guide it mirrors. Quote code from the
   crate's `docs/`, not from memory. Prefer verifying non-trivial examples with
   `cargo build` against the pinned version (the auth/validation/login-throttling examples
   in this skill were compile-checked that way).

5. **Update the pins** — in one pass:
   - every `references/*.md` verification header (version + date)
   - `SKILL.md` frontmatter: `metadata.crate-version`, `metadata.content-verified`
   - `SKILL.md` "Version & Compatibility" section ("Latest checked: …") and the
     `compatibility` line
   - `metadata.json`: `upstream.crate-version`, `upstream.content-verified`, `date`
   - `README.md` version-policy section
   - `scripts/check_features.sh` — the `version = "0.5"` in its error template
   - `scripts/verify.sh` — the `crate` pin and the `version = "0.5"` manifests it writes

6. **Validate**

   ```bash
   npx skills add ~/Projects/laravel-rust-skill --list              # discovery dry-run
   skills-ref validate ~/Projects/laravel-rust-skill/skills/laravel-rust   # spec validation
   npx skills add MythEclipse/laravel-rust-skill -a claude-code    # live install test
   npx skills remove
   ```

   The skill folder name (`laravel-rust`) equals the frontmatter `name`, so
   `skills-ref validate` passes directly — no copy workaround needed.

7. **Release** — bump `metadata.version`, commit, tag `vX.Y.Z` matching `metadata.version`
   (consumers pin via `skills-lock.json`, so tags make upgrades explicit).
