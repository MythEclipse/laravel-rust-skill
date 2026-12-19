> Verified against the laravel-rust 0.4.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-19 — the recipes were compile-checked against 0.3.0 and re-checked against the 0.4.0 docs; re-verify before relying on signatures if the project pins a different 0.4.x.

# Worked combinations and gotchas

Compact recipes for the patterns that took a compile round-trip to get right. The per-area
guides (`references/models-db.md`, `references/routing-http.md`, ...) carry the full API; this
file is the assembly order.

## Children, many-to-many, and belongs_to writes

```rust
// has_many child from a loaded parent
create!(issue.comments() { body: &form.body, user: view.signed_in() }).await?;

// belongs_to_many: ids as Vec<u64> work for both attach and sync
issue.labels().attach(vec![label.id]).await?;
issue.labels().sync(ids).await?;          // replaces the whole set; empty Vec clears it
issue.assignees().sync(ids).await?;

// nullable belongs_to: create without it, then set the column
let mut issue = create!(Issue { repository: &repo, number, title: &form.title, .. }).await?;
update!(issue { milestone_id: form.milestone_id }).await?;   // Some(id) or None both fine
```

`create!` needs a mutable binding when it is followed by `update!`. Default join-table names come
from the two model names in alphabetical order (`issue_label`, `issue_user`) with
`<model>_id` keys — pass `table = .., foreign_join_key = .., related_join_key = ..` only to override.

## Relation filters, eager loads, counts

```rust
// filter by a belongs_to_many row
condition = condition & Issue::labels.exists_where(Label::id.eq(label_id));

// nested eager load + aggregate
Issue::query().filter(condition)
    .with(Issue::author)
    .with(Issue::comments.with(IssueComment::user))
    .with_count(Issue::comments)
    .order_by(Issue::number.desc())
    .limit((PER_PAGE + 1) as u64).offset(offset).get().await?;

let count = issue.comments.count();     // real count after with_count; bind it BEFORE moving fields
let loaded = issue.author.try_loaded().expect("eager loaded");   // &User from BelongsTo
```

`limit`/`offset` take `u64`; an `order_by(column.desc())` gives newest-first, which flips what
`issues.0` is in tests. `is_in(Vec<T>)` / `ne(v)` exist for IN and `<>`.

## Enum and date columns

```rust
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "lowercase")]
pub enum IssueState { Open, Closed }        // matches table.enumeration("state", ["open", "closed"])

#[laravel::query]                            // Option<IssueState> parses from ?state=closed
pub struct IssueFilters { pub state: Option<IssueState>, #[default = 1] pub page: u32 }

pub due_on: Option<laravel::time::civil::Date>,   // table.date("due_on").nullable()
```

Parse a date input with `value.parse::<laravel::time::civil::Date>()` and turn the failure into
`invalid!(due_on => "..")`; empty string means `None` (so take `Option<String>` from the form).

## Guest-or-user pages and shared access

One `Access` struct (`repository`, `owner`, `user: Option<User>`, `role: Option<RepositoryRole>`) with
`load(auth, ..)` for pages and `load_for(Some(user), ..)` for authenticated handlers keeps public
and signed-in routes on the same helper. Never call a panicking `signed_in()` accessor on a route
the guest middleware allows — compute `can_edit`/`can_delete` props with
`user.as_ref().is_some_and(|u| ..)`.

## Redirects between handler modules

`redirect!(super::issues::show, &owner.username, &repo.name, number)` works from another handler
module and resolves by handler identity, not URI. `Redirect::back()` depends on `Referer`, so in
tests add `.from(url)`; when the target page is known, redirect to it explicitly.

## Validation helpers

Helpers that can fail must return `laravel::Result<T>` and end with `Ok(value)` — `invalid!(field =>
"message")` is a `return Err(..)`, so it only compiles in a fn returning `Result` and must not sit
inside a closure (`unwrap_or_else`) because `return` would leave the closure with a `Result` type.

```rust
fn label_color(input: &str) -> laravel::Result<String> {
    let Some(color) = Label::normalize_color(input) else {
        invalid!(color => "Colours are six hex digits, like d73a4a.");
    };
    Ok(color)
}
```

## Route registration

Register `/issues/new` (static) before `/issues/{number}` and put login-required forms in the
`Authenticate` group; guest-readable list/show routes stay outside it. Verify with a test that
`GET /issues/new` as a guest redirects to `/login` and as a user returns the form page.

## Frontend and verification order

- `assert_inertia().component("Repositories/Issues")` fails until `resources/js/pages/Repositories/Issues.tsx`
exists — create the page before running the Rust tests that assert it.
- Browser checks need a fresh `npm run build` (page manifest), and `npm run check:fix` (vite-plus) also
formats `Cargo.toml`; `cargo add` leaves dependencies unsorted, so reorder them alphabetically after.
- `SubmitButton` from the app's `Form.tsx` renders `<button>` with no `type` attribute: in browser DOM
queries match `form button`, not `button[type=submit]`.
- App inputs rendered through `Input`/`Field` have no `name` attributes; select with
`form label:nth-of-type(n) input` or `aria-label` you set yourself.
- Issue/comment bodies are rendered server-side to HTML (`dangerouslySetInnerHTML`); raw HTML in the
Markdown is dropped, so `<script>` arrives as text.
