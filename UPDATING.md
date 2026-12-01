# Updating this skill for new laravel-rust releases

The crate is 0.1.x — minor releases may change APIs. Every reference file starts with a
`Verified against docs.rs/laravel-rust/X.Y.Z on DATE` header. When a new crate version
ships, run this procedure end to end:

1. **Detect the release**

   ```bash
   curl -H 'User-Agent: laravel-rust-skill' https://crates.io/api/v1/crates/laravel-rust
   ```

   Compare `max_version` with `metadata.upstream.crate-version`.

2. **Diff the API surface** — open the new docs.rs module index
   (`https://docs.rs/laravel-rust/<ver>/laravel/`) and compare against the module lists in
   each `skills/laravel-rust/references/*.md` header and the SKILL.md reference table. Watch for: renamed
   modules, new/removed items, changed signatures in quoted code.

3. **Update affected files** — re-read the module pages that changed and refresh the
   quoted signatures, examples, feature tables, and env vars. Keep code quotes verbatim
   from docs.rs; update the `Verified against` header and any docs.rs links to the new
   version.

4. **Update the pins** — in one pass:
   - `SKILL.md` frontmatter: `metadata.crate-version`, `metadata.content-verified`
   - `SKILL.md` "Version & Compatibility" section ("Latest checked: …")
   - `metadata.json`: `upstream.crate-version`, `upstream.content-verified`
   - `README.md` version-policy line

5. **Validate**

   ```bash
   npx skills add ~/code/laravel-rust-skill --list          # discovery dry-run
   skills-ref validate ~/code/laravel-rust-skill/skills/laravel-rust   # spec validation
   npx skills add rizalaslams/laravel-rust-skill -a claude-code   # live install test
   npx skills remove
   ```

   The skill folder name (`laravel-rust`) equals the frontmatter `name`, so
   `skills-ref validate` passes directly — no copy workaround needed.

6. **Release** — bump `metadata.version`, commit, tag `vX.Y.Z` matching
   `metadata.version` (consumers pin via `skills-lock.json`, so tags make upgrades explicit).

If `github.com/laravel/rust-framework` or `laravel.com/rust` goes public, its guides
become primary sources: relink each reference to the official guide it mirrors and note
the date.
